#!/usr/bin/env bash
# Runs lunasense against the test broker (test/broker.py) and prints, for every
# scenario, what is expected, the log of lunasense and what the broker received.
#
# Requires python3 and openssl. Usage: test/run.sh
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$ROOT/test
W=$T/.work
PORT=18831
TLS_PORT=18843

cargo build --quiet --manifest-path "$ROOT/Cargo.toml" || exit 1
LUNASENSE=$ROOT/target/debug/lunasense

rm -rf "$W"
mkdir -p "$W/sensors"
cp "$T/sensors/cpu_load.lua" "$T/sensors/total_memory.lua" "$W/sensors/"
chmod 755 "$W/sensors"
chmod 644 "$W"/sensors/*.lua
bash "$T/certs.sh" "$W/certs" || exit 1

BROKER_PID=
LUNASENSE_PID=
cleanup() {
    [ -n "$BROKER_PID" ] && kill "$BROKER_PID" 2>/dev/null
    [ -n "$LUNASENSE_PID" ] && kill "$LUNASENSE_PID" 2>/dev/null
    wait 2>/dev/null
}
trap cleanup EXIT

scenario() {
    echo
    echo "=== $1"
    echo "expected: $2"
}

broker() {
    python3 "$T/broker.py" "$@" > "$W/broker.log" 2>&1 &
    BROKER_PID=$!
    sleep 0.4
}

stop_broker() {
    [ -n "$BROKER_PID" ] && kill "$BROKER_PID" 2>/dev/null
    wait "$BROKER_PID" 2>/dev/null
    BROKER_PID=
}

show_broker() {
    stop_broker
    cut -c1-140 "$W/broker.log" | sed 's/^/  broker: /'
}

# Writes the configuration, one argument per line.
config() {
    printf '%s\n' "$@" > "$W/config.toml"
    chmod 600 "$W/config.toml"
}

show_msm() {
    grep -v "Loading sensor" | sed 's/^/  lunasense: /'
}

# Runs lunasense for the given seconds, then stops it with SIGINT.
lunasense() {
    timeout -s INT "$1" "$LUNASENSE" -c "$W/config.toml" 2>&1 | show_msm
}

plain=(
    "mqtt-broker = '127.0.0.1'"
    "mqtt-broker-port = $PORT"
    "client-id = 'pc'"
    "sensors = ['cpu_load', 'total_memory']"
)

# MQTT versions

scenario "MQTT 5 with Home Assistant and credentials" \
    "v=5 with session_expiry=10 and will delay=10, discovery messages, sensor values with expiry=60, OFF then DISCONNECT"
broker $PORT
config "${plain[@]}" "homeassistant = true" "mqtt-user = 'u'" "mqtt-password = 'p'"
lunasense 2
show_broker

scenario "MQTT 3.1.1" "v=4, no expiry"
broker $PORT
config "${plain[@]}" "mqtt-version = '3.1.1'"
lunasense 2
show_broker

scenario "auto with a 3.1.1 only broker" "MQTT 5 refused, then connected with 3.1.1"
broker $PORT --v3-only
config "${plain[@]}"
lunasense 2
show_broker

scenario "MQTT 5 forced with a 3.1.1 only broker" "connection refused, no fallback"
broker $PORT --v3-only
config "${plain[@]}" "mqtt-version = '5'"
lunasense 1.5
show_broker

# Connection

scenario "broker restart" "connection lost, reconnected after 5s with clean=False (session resumed), values published again"
broker $PORT
config "${plain[@]}" "update-period = 1"
"$LUNASENSE" -c "$W/config.toml" > "$W/lunasense.log" 2>&1 &
LUNASENSE_PID=$!
sleep 1.5
stop_broker
sleep 1
broker $PORT
sleep 6
kill -INT "$LUNASENSE_PID"
wait "$LUNASENSE_PID" 2>/dev/null
LUNASENSE_PID=
show_msm < "$W/lunasense.log"
show_broker

scenario "message refused, retain not available" \
    "warnings for retain and for the refused cpu_load (Not authorized), state published without retain"
broker $PORT --deny lunasense/pc/None/cpu_load --no-retain
config "${plain[@]}"
lunasense 1.5
show_broker

scenario "keep alive set by the broker, no ping answer" "PINGREQ after 2s instead of 30s, then connection lost"
broker $PORT --server-keepalive 2 --no-pingresp
config "${plain[@]}"
lunasense 5.5
show_broker

scenario "broker not reading anymore" \
    "one 'queue is full' warning, connection lost about 10s after the buffers are full, reconnected; on shutdown OFF cannot be sent: 'did not stop in time'"
cat > "$W/sensors/big.lua" << 'EOF'
sensor.value = string.rep("x", 1000000)
sensor.name = "Big"
sensor.id = "big"
sensor.class = "None"
EOF
chmod 644 "$W/sensors/big.lua"
broker $PORT --stop-reading
config "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = $PORT" "client-id = 'pc'" "sensors = ['big']" "update-period = 1"
lunasense 20
show_broker

names=()
for i in $(seq -w 1 30); do
    printf "sensor.value = '1'\nsensor.name = 's%s'\nsensor.id = 's%s'\nsensor.class = 'None'\n" "$i" "$i" > "$W/sensors/s$i.lua"
    chmod 644 "$W/sensors/s$i.lua"
    names+=("'s$i'")
done
for version in 3.1.1 5; do
    case $version in
        5) limit="20, the Receive Maximum of the broker" ;;
        *) limit="100, the limit of lunasense" ;;
    esac
    scenario "broker never acknowledging, MQTT $version" \
        "$limit PUBLISH received, then nothing; one 'queue is full' warning; on shutdown OFF left to the last will"
    broker $PORT --no-puback
    config "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = $PORT" "client-id = 'pc'" \
        "sensors = [$(IFS=,; echo "${names[*]}")]" "update-period = 1" "mqtt-version = '$version'"
    lunasense 8
    stop_broker
    echo "  broker: $(grep -c PUBLISH "$W/broker.log") PUBLISH received"
done

# TLS

tls=(
    "mqtt-broker = 'localhost'"
    "mqtt-broker-port = $TLS_PORT"
    "mqtt-tls = true"
    "client-id = 'pc'"
    "sensors = ['cpu_load']"
)

scenario "TLS with the test CA" "TLSv1.3, values published"
broker $TLS_PORT --tls "$W/certs"
config "${tls[@]}" "mqtt-ca = 'certs/ca.pem'"
lunasense 2
show_broker

scenario "TLS with a wrong CA" "UnknownIssuer"
broker $TLS_PORT --tls "$W/certs"
config "${tls[@]}" "mqtt-ca = 'certs/other-ca.pem'"
lunasense 1.5
show_broker

scenario "TLS with the system CA" "UnknownIssuer: the test CA is not trusted by the system"
broker $TLS_PORT --tls "$W/certs"
config "${tls[@]}"
lunasense 1.5
show_broker

scenario "client certificate required, none given" "CertificateRequired"
broker $TLS_PORT --tls "$W/certs" --mtls
config "${tls[@]}" "mqtt-ca = 'certs/ca.pem'"
lunasense 1.5
show_broker

scenario "client certificate" "client cert CN lunasense-client, values published"
broker $TLS_PORT --tls "$W/certs" --mtls
config "${tls[@]}" "mqtt-ca = 'certs/ca.pem'" "mqtt-client-cert = 'certs/client.pem'" "mqtt-client-key = 'certs/client.key'"
lunasense 2
show_broker

scenario "client key not matching the certificate" "KeyMismatch at startup"
config "${tls[@]}" "mqtt-ca = 'certs/ca.pem'" "mqtt-client-cert = 'certs/client.pem'" "mqtt-client-key = 'certs/server.key'"
lunasense 1

scenario "CA file not PEM" "no PEM certificate, at startup"
config "${tls[@]}" "mqtt-ca = 'sensors/cpu_load.lua'"
lunasense 1

# Startup checks

scenario "password readable by everyone, sent without TLS" "two warnings"
config "mqtt-broker = '192.0.2.1'" "mqtt-user = 'u'" "mqtt-password = 'p'"
chmod 644 "$W/config.toml"
lunasense 1

scenario "sensor writable by everyone" "refused, exit"
chmod 666 "$W/sensors/cpu_load.lua"
config "${plain[@]}"
lunasense 1
chmod 644 "$W/sensors/cpu_load.lua"

scenario "sensor writable by its group" "warning"
chmod 664 "$W/sensors/cpu_load.lua"
config "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = 1" "sensors = ['cpu_load']"
lunasense 1
chmod 644 "$W/sensors/cpu_load.lua"

scenario "client key readable by everyone" "warning"
chmod 644 "$W/certs/client.key"
config "${tls[@]}" "mqtt-ca = 'certs/ca.pem'" "mqtt-client-cert = 'certs/client.pem'" "mqtt-client-key = 'certs/client.key'"
lunasense 1
chmod 600 "$W/certs/client.key"

# Sensor limits

sensor_script() {
    {
        echo "$2"
        echo "sensor.value = '1'"
        echo "sensor.name = '$1'"
        echo "sensor.id = '$1'"
        echo "sensor.class = '${3:-None}'"
    } > "$W/sensors/$1.lua"
    chmod 644 "$W/sensors/$1.lua"
}
sensor_script endless "while true do end"
sensor_script blocked "local p = io.popen('sleep 12') p:read('a') p:close()"
sensor_script greedy "local big = string.rep('x', 64 * 1024 * 1024)"
sensor_script bad_class "" "a/b"

scenario "endless loop, blocked call, too much memory, invalid class" \
    "4 errors logged once each (timeouts of 2s, the update period), cpu_load published every 2s anyway"
broker $PORT
config "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = $PORT" "client-id = 'pc'" \
    "sensors = ['endless', 'blocked', 'greedy', 'bad_class', 'cpu_load']" "update-period = 2"
lunasense 9
show_broker

scenario "sensor.period" \
    "update-period 2s: every_update published every 2s without retain, slow (period 30) once with retain (R), expire_after and expiry 90 for slow, 60 for the other"
sensor_script every_update ""
sensor_script slow "sensor.period = 30"
broker $PORT
config "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = $PORT" "client-id = 'pc'" \
    "sensors = ['every_update', 'slow']" "update-period = 2" "homeassistant = true"
lunasense 9
show_broker
grep -o '"name":"pc [A-Za-z_]*"\|"expire_after":[0-9]*' "$W/broker.log" | paste - - | sed 's/^/  discovery: /'

scenario "too many values, same id twice" \
    "one warning 'has 1200 values, only the first 1000 are published', 1000 values of many published each run, the second 'same' as same_2"
cat > "$W/sensors/many.lua" << 'EOF'
for i = 1, 1200 do lunasense.add{ id = "v" .. i, value = i } end
EOF
cat > "$W/sensors/twice.lua" << 'EOF'
lunasense.add{ id = "same", value = 1 }
lunasense.add{ id = "same", value = 2 }
EOF
chmod 644 "$W/sensors/many.lua" "$W/sensors/twice.lua"
broker $PORT
config "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = $PORT" "client-id = 'pc'" \
    "sensors = ['many', 'twice']" "update-period = 2"
lunasense 5
stop_broker
echo "  broker: $(grep -c 'PUBLISH.*lunasense/pc/None/v[0-9]' "$W/broker.log") values of many, $(grep -o 'lunasense/pc/None/same[_0-9]* ' "$W/broker.log" | sort | uniq -c | tr -s ' ' | paste -sd,)"

# Default sensors

scenario "every default sensor with --try" "no ERROR, the number of values of each collector on this machine"
"$LUNASENSE" --try "$ROOT"/default/sensors/*.lua > "$W/try.log" 2>&1
echo "  exit code $?, $(grep -c '^== ' "$W/try.log") sensors, $(grep -vc '^== ' "$W/try.log") values"
grep "ERROR" "$W/try.log" | sed 's/^/  /'
grep '^== ' "$W/try.log" | sed -E 's/== (.*) \(([0-9]+) values\)/\1 \2/' | paste -sd' ' | fold -s -w 120 | sed 's/^/  /'

scenario "every default sensor in the daemon, with Home Assistant" \
    "no warning; each value registered once, rates too, without waiting for the next periodic registration"
mkdir -p "$W/all"
cp -r "$ROOT/default/sensors" "$W/all/"
chmod 755 "$W/all/sensors"
chmod 644 "$W"/all/sensors/*.lua
all_sensors=$(cd "$ROOT/default/sensors" && ls ./*.lua | sed "s|^\./||;s|\.lua$||;s|.*|'&'|" | paste -sd,)
printf '%s\n' "mqtt-broker = '127.0.0.1'" "mqtt-broker-port = $PORT" "client-id = 'pc'" "homeassistant = true" \
    "update-period = 2" "sensors = [$all_sensors]" > "$W/all/config.toml"
chmod 600 "$W/all/config.toml"
broker $PORT
timeout -s INT 7 "$LUNASENSE" -c "$W/all/config.toml" 2>&1 | grep -v "Loading sensor" | show_msm
stop_broker
awk '$1 == "PUBLISH" { print $4 }' "$W/broker.log" > "$W/topics.log"
echo "  registered: $(grep -c '^homeassistant/sensor/' "$W/topics.log") ($(grep '^homeassistant/sensor/' "$W/topics.log" | sort -u | wc -l) distinct)," \
    "value topics: $(grep '^lunasense/pc/' "$W/topics.log" | grep -vc '/state$' | xargs) messages, $(grep '^lunasense/pc/' "$W/topics.log" | grep -v '/state$' | sort -u | wc -l) distinct"

# Configuration errors

scenario "client-id with a dot" "error naming client-id"
config "mqtt-broker = 'b'" "client-id = 'my.pc'"
lunasense 1

scenario "sensor name outside the sensors directory" "error naming the sensor"
config "mqtt-broker = 'b'" "sensors = ['../../etc/x']"
lunasense 1

scenario "prefix with a wildcard" "error naming prefix"
config "mqtt-broker = 'b'" "prefix = 'home/#'"
lunasense 1

scenario "unknown option" "error naming the option"
config "mqtt-broker = 'b'" "update_period = 5"
lunasense 1

scenario "invalid environment variable" "error naming the variable"
config "mqtt-broker = 'b'"
LUNASENSE_UPDATE_PERIOD=ten lunasense 1

scenario "configuration from the environment only" "error for the missing LUNASENSE_CONFIG file, then starts as env-pc without a file"
LUNASENSE_CONFIG=/nonexistent/config.toml timeout -s INT 1 "$LUNASENSE" 2>&1 | show_msm
LUNASENSE_MQTT_BROKER=127.0.0.1 LUNASENSE_MQTT_BROKER_PORT=1 LUNASENSE_CLIENT_ID=env-pc \
    timeout -s INT 1 "$LUNASENSE" 2>&1 | show_msm
