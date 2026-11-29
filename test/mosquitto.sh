#!/usr/bin/env bash
# Runs lunasense against a real Mosquitto 2 broker in Docker. A subscriber shows,
# with their time, the messages received from lunasense. The container is removed
# on exit.
#
# Requires docker and python3. Usage: test/mosquitto.sh
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$ROOT/test
W=$T/.work/mosquitto
PORT=18850
PROXY_PORT=18851
IMAGE=eclipse-mosquitto:2
CONTAINER=lunasense-test-mosquitto
TOPIC=lunasense/pc/state

cargo build --quiet --manifest-path "$ROOT/Cargo.toml" || exit 1
LUNASENSE=$ROOT/target/debug/lunasense

LUNASENSE_PID=
PROXY_PID=
cleanup() {
    [ -n "$LUNASENSE_PID" ] && kill "$LUNASENSE_PID" 2>/dev/null
    [ -n "$PROXY_PID" ] && kill "$PROXY_PID" 2>/dev/null
    docker rm -f "$CONTAINER" > /dev/null 2>&1
    wait 2>/dev/null
}
trap cleanup EXIT

rm -rf "$W"
mkdir -p "$W/broker" "$W/sensors"
cp "$T/sensors/cpu_load.lua" "$T/sensors/total_memory.lua" "$W/sensors/"
chmod 755 "$W/sensors"
chmod 644 "$W"/sensors/*.lua

# Broker with two users: lunasense publishes, watcher subscribes.
cat > "$W/broker/mosquitto.conf" << EOF
listener 1883
allow_anonymous false
password_file /mosquitto/config/passwd
EOF
docker run --rm -v "$W/broker:/mosquitto/config" "$IMAGE" sh -c "
    touch /mosquitto/config/passwd &&
    chmod 0700 /mosquitto/config/passwd &&
    mosquitto_passwd -b /mosquitto/config/passwd lunasense secret &&
    mosquitto_passwd -b /mosquitto/config/passwd watcher secret &&
    chown mosquitto:mosquitto /mosquitto/config/passwd" > /dev/null || exit 1
docker run -d --name "$CONTAINER" -p "127.0.0.1:$PORT:1883" -v "$W/broker:/mosquitto/config" "$IMAGE" > /dev/null || exit 1
sleep 1
docker logs "$CONTAINER" 2>&1 | grep "running"

scenario() {
    echo
    echo "=== $1"
    echo "expected: $2"
}

# Writes the configuration, one argument per line. "sensors = ['a', 'b']"
# becomes the tables [sensors.a] and [sensors.b]: they go after the other
# lines, with the arguments that start with '['.
config() {
    local line name tables=()
    : > "$W/config.toml"
    for line in "$@"; do
        if [[ $line =~ ^sensors\ =\ \[(.*)\]$ ]]; then
            for name in $(echo "${BASH_REMATCH[1]}" | tr -d "' " | tr , ' '); do
                tables+=("[sensors.$name]")
            done
        elif [[ $line == \[* ]]; then
            tables+=("$line")
        else
            printf '%s\n' "$line" >> "$W/config.toml"
        fi
    done
    [ ${#tables[@]} -eq 0 ] || printf '%s\n' "${tables[@]}" >> "$W/config.toml"
    chmod 600 "$W/config.toml"
}

show_msm() {
    grep -v "Loading sensor" | sed 's/^/  lunasense: /'
}

# Starts a subscriber on the given topic, logging "time payload".
subscribe() {
    docker exec "$CONTAINER" sh -c "pkill mosquitto_sub; true"
    docker exec -d "$CONTAINER" sh -c \
        "mosquitto_sub -h localhost -u watcher -P secret -V mqttv5 -t '$1' -F '%U %t %p' > /tmp/sub.log 2>&1"
    sleep 0.5
}

# Prints the received messages, with their time relative to $1.
received() {
    docker exec "$CONTAINER" cat /tmp/sub.log |
        awk -v start="$1" '{ t = $1; $1 = ""; printf "  received at %+5.1fs:%s\n", t - start, substr($0, 1, 100) }'
}

now() {
    date +%s.%N
}

base=(
    "mqtt-broker = '127.0.0.1'"
    "mqtt-broker-port = $PORT"
    "topic = 'lunasense/pc/{id}'"
    "mqtt-user = 'lunasense'"
    "mqtt-password = 'secret'"
)

for version in 5 3.1.1; do
    case $version in
        5) level=p5 ;;
        *) level=p4 ;;
    esac
    scenario "MQTT $version with Home Assistant" "connected as $level in the Mosquitto log, all the messages received, OFF at the end"
    subscribe '#'
    config "${base[@]}" "mqtt-version = '$version'" "sensors = ['cpu_load', 'total_memory']" "homeassistant = 'homeassistant/{component}/pc_{id}/config'"
    start=$(now)
    timeout -s INT 2.5 "$LUNASENSE" -c "$W/config.toml" 2>&1 | show_msm
    docker logs "$CONTAINER" 2>&1 | grep "as lunasense-" | tail -1 | sed 's/^[0-9]*: /  mosquitto: /'
    received "$start"
done

for version in 5 3.1.1; do
    scenario "wrong password, MQTT $version" "Not authorized"
    config "${base[@]/secret/wrong}" "mqtt-version = '$version'"
    timeout -s INT 1 "$LUNASENSE" -c "$W/config.toml" 2>&1 | show_msm
done

for version in 5 3.1.1; do
    case $version in
        5) expected="OFF about 10s after the kill (will delay)" ;;
        *) expected="OFF right after the kill" ;;
    esac
    scenario "lunasense killed with SIGKILL at 0s, MQTT $version" "ON, then $expected"
    subscribe "$TOPIC"
    config "${base[@]}" "mqtt-version = '$version'" "log-verbosity = 1"
    "$LUNASENSE" -c "$W/config.toml" &
    LUNASENSE_PID=$!
    sleep 1.5
    killed=$(now)
    kill -KILL "$LUNASENSE_PID"
    wait "$LUNASENSE_PID" 2> /dev/null
    LUNASENSE_PID=
    sleep 12
    received "$killed"
done

for version in 5 3.1.1; do
    case $version in
        5) expected="no OFF after the cut: lunasense reconnects within the will delay; OFF at +15s on shutdown" ;;
        *) expected="OFF right after the cut, ON after the reconnection; OFF at +15s on shutdown" ;;
    esac
    scenario "connection cut for 5s at 0s through a proxy, MQTT $version" "$expected"
    subscribe "$TOPIC"
    python3 "$T/proxy.py" $PROXY_PORT $PORT &
    PROXY_PID=$!
    sleep 0.5
    config "${base[@]/$PORT/$PROXY_PORT}" "mqtt-version = '$version'" "update-period = 30"
    "$LUNASENSE" -c "$W/config.toml" > "$W/lunasense.log" 2>&1 &
    LUNASENSE_PID=$!
    sleep 1.5
    cut=$(now)
    kill "$PROXY_PID"
    wait "$PROXY_PID" 2> /dev/null
    sleep 1
    python3 "$T/proxy.py" $PROXY_PORT $PORT &
    PROXY_PID=$!
    sleep 14
    kill -INT "$LUNASENSE_PID"
    wait "$LUNASENSE_PID" 2> /dev/null
    LUNASENSE_PID=
    kill "$PROXY_PID"
    wait "$PROXY_PID" 2> /dev/null
    PROXY_PID=
    show_msm < "$W/lunasense.log"
    received "$cut"
done
