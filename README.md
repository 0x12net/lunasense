# Lunasense

Lunasense is a daemon that periodically reads system sensors and publishes their values on an MQTT broker. Sensors are plain Lua scripts, so adding a new one does not require rebuilding the daemon. Optionally, the machine and its sensors are registered on Home Assistant via MQTT discovery.

## Building

```console
cargo build --release
```

The executable is `target/release/lunasense`. Example configuration and sensors are in [default](default):

```console
target/release/lunasense --config default/config.toml
```

The daemon stops on `SIGINT` or `SIGTERM`. It does not need root.

### Startup checks

- A sensor script is refused if the script or its directory is writable by every user, since anyone could run code as the daemon user.
- A warning is logged when the daemon runs as root, when the configuration file with the password or the TLS client key is readable by every user, when a sensor is writable by its group and when the password is sent without TLS to a non local broker.

## Configuration

The configuration file is read from `/etc/lunasense/config.toml`, another path can be given with the `-c` / `--config` flag or the `LUNASENSE_CONFIG` environment variable (the flag wins):

```console
lunasense --config /path/to/config.toml
```

`lunasense --help` lists the command line options. The file is [TOML](https://toml.io), a commented example is in [default/config.toml](default/config.toml):

```toml
mqtt-broker = "192.168.1.10"
mqtt-user = "lunasense"
mqtt-password = "secret"
sensors = ["cpu_load", "total_memory"]
homeassistant = true
```

| Option | Environment variable | Default | Description |
|---|---|---|---|
| `mqtt-broker` | `LUNASENSE_MQTT_BROKER` | required | MQTT broker address |
| `mqtt-broker-port` | `LUNASENSE_MQTT_BROKER_PORT` | `1883`, `8883` with TLS | MQTT broker port |
| `mqtt-version` | `LUNASENSE_MQTT_VERSION` | `auto` | `auto`, `5` or `3.1.1`, see [MQTT](#mqtt) |
| `mqtt-user` | `LUNASENSE_MQTT_USER` | | MQTT user name |
| `mqtt-password` | `LUNASENSE_MQTT_PASSWORD` | | MQTT password, requires `mqtt-user` |
| `mqtt-tls` | `LUNASENSE_MQTT_TLS` | `false` | Encrypt the connection, see [TLS](#tls) |
| `mqtt-ca` | `LUNASENSE_MQTT_CA` | system CA bundle | PEM CA bundle that verifies the broker |
| `mqtt-client-cert` | `LUNASENSE_MQTT_CLIENT_CERT` | | PEM client certificate |
| `mqtt-client-key` | `LUNASENSE_MQTT_CLIENT_KEY` | | PEM client private key |
| `client-id` | `LUNASENSE_CLIENT_ID` | short hostname | Identifier of this machine, used in topics |
| `prefix` | `LUNASENSE_PREFIX` | `lunasense` | Prefix of the published topics |
| `update-period` | `LUNASENSE_UPDATE_PERIOD` | `10` | Seconds between two updates, a sensor can run less often with `sensor.period` |
| `sensors` | `LUNASENSE_SENSORS` | `[]` | Enabled sensors, see [Sensors](#sensors) |
| `sensors-path` | `LUNASENSE_SENSORS_PATH` | `sensors` | Directory of the sensor scripts |
| `homeassistant` | `LUNASENSE_HOMEASSISTANT` | `false` | Register the sensors on Home Assistant |
| `homeassistant-prefix` | `LUNASENSE_HOMEASSISTANT_PREFIX` | `homeassistant` | Home Assistant discovery prefix |
| `log-verbosity` | `LUNASENSE_LOG_VERBOSITY` | `2` | 0 error, 1 warn, 2 info, 3 debug, 4 trace |

- Unknown options are rejected, so a typo is reported at startup.
- `client-id` and the names in `sensors` may contain only letters, digits, `-` and `_`: they are used in topics and Home Assistant ids. The default `client-id` is the hostname up to its first `.`.
- `prefix` and `homeassistant-prefix` are topics: they cannot be empty, start with `$` or `/`, contain `//` or the wildcards `#` and `+`.
- Relative paths (`sensors-path`, `mqtt-ca`, `mqtt-client-cert`, `mqtt-client-key`) start from the directory of the configuration file: by default the sensors are in the `sensors` directory next to it.

### Environment variables

Environment variables override the values of the configuration file. Their name is `LUNASENSE_` followed by the option name in upper case, with `-` replaced by `_`.

- `LUNASENSE_SENSORS` is a comma separated list: `LUNASENSE_SENSORS=cpu_load,total_memory`.
- Numeric options accept only numbers, `LUNASENSE_HOMEASSISTANT` only `true` or `false`.
- Empty variables are ignored, unknown `LUNASENSE_*` variables are rejected at startup.

If no configuration path is given and `/etc/lunasense/config.toml` does not exist, the daemon runs with the environment variables only:

```console
LUNASENSE_MQTT_BROKER=192.168.1.10 LUNASENSE_SENSORS_PATH=/opt/lunasense/sensors LUNASENSE_SENSORS=cpu_load lunasense
```

### TLS

With `mqtt-tls = true` the connection to the broker is encrypted and the broker certificate is verified, the default port becomes `8883`:

```toml
mqtt-broker = "broker.example.com"
mqtt-tls = true
# CA of the broker, if it is not signed by a public CA
mqtt-ca = "ca.pem"
# only for brokers that require client certificates
mqtt-client-cert = "client.pem"
mqtt-client-key = "client.key"
```

- Without `mqtt-ca` the system CA bundle is used (`SSL_CERT_FILE`, or the usual location of the distribution).
- Certificates and keys are PEM files, keys can be PKCS#8, PKCS#1 (RSA) or SEC1 (EC).
- `mqtt-ca` and the client certificate are rejected without `mqtt-tls = true`, so the connection never falls back to plain text.
- The broker name in `mqtt-broker` must match its certificate.

## Sensors

A sensor is enabled by adding its name to `sensors`: `cpu_load` runs the script `cpu_load.lua` from `sensors-path`. The default sensors are in [default/sensors](default/sensors):

| Sensor | Value | Unit |
|---|---|---|
| `cpu_load` | CPU load since the previous update | % |
| `cpu_temperature` | CPU temperature (`coretemp`, `k10temp`, `zenpower` or `cpu_thermal`) | °C |
| `cpu_cores` | Online CPU cores | |
| `total_memory` | Total memory | GB |
| `available_memory` | Available memory | GB |
| `occupied_memory` | Used memory | GB |
| `memory_usage` | Used memory | % |
| `root_fs_usage` | Used space of `/` | % |
| `net_rx_usage` | Received data of the default route interface since boot | GiB |
| `net_tx_usage` | Sent data of the default route interface since boot | GiB |
| `linux_kernel` | Kernel release | |

### Writing a sensor

A sensor script fills the global `sensor` table:

```lua
sensor.value = "42"          -- published value
sensor.name = "Sensor name"  -- human readable name
sensor.id = "sensor_id"      -- used in topics: letters, digits, '-' and '_'
sensor.unit = "%"            -- optional unit
sensor.class = "None"        -- Home Assistant device class, "None" if there is none (same characters)
sensor.period = 300          -- optional, seconds between two runs, update-period by default
```

For `sensor.class` see the Home Assistant [sensor device classes](https://www.home-assistant.io/integrations/sensor/#device-class); it is also part of the value topic.

- The script runs on every update. The `sensor` table is reset before each run, other global variables are kept, so a script can remember values between runs (see [cpu_load.lua](default/sensors/cpu_load.lua)).
- If the script raises an error, nothing is published for that sensor until it works again. The error is logged once.
- Each sensor runs in its own thread and is given 5 seconds, or the update period if shorter. Lua code running longer is stopped. A script waiting longer in a blocking call (`io.popen`, a file on an unreachable network mount, ...) cannot be stopped: it is skipped until the call returns, the other sensors are not delayed.
- The memory of a sensor is limited to 32 MiB.
- `sensor.period` is for values that change slowly or are expensive to read. It applies from the second run, as it is known only once the script ran. Sensors run on the updates, so the period is rounded to the nearest multiple of `update-period`, and a period shorter than `update-period` is `update-period`. The value is published only when the sensor runs, and its Home Assistant `expire_after` becomes three periods. After a Home Assistant restart, such a sensor is unknown until its next run.

## MQTT

Lunasense supports MQTT 5 and MQTT 3.1.1. With `mqtt-version = "auto"` (the default) it connects with MQTT 5 and switches to 3.1.1 if the broker refuses it.

| Topic | Payload |
|---|---|
| `<prefix>/<client-id>/<sensor.class>/<sensor.id>` | Sensor value |
| `<prefix>/<client-id>/state` | `ON` while the daemon runs, `OFF` after it stops (retained) |

- Messages are published with QoS 1, the keep alive is 30 seconds. A broker that does not read what is sent for 10 seconds is considered gone and the daemon reconnects.
- At most 100 messages wait for their acknowledgement (or the Receive Maximum of the broker if lower): when the broker does not acknowledge them, the next messages are dropped and a warning is logged once.
- `OFF` is published on shutdown. If the daemon dies or loses the connection, the broker publishes `OFF` itself (MQTT last will).
- When the broker is unreachable, the daemon retries every 5 seconds and publishes again as soon as it reconnects.

With MQTT 5:

- The broker waits 10 seconds before publishing the `OFF` last will: a short network interruption does not make the machine unavailable.
- Sensor values expire after the Home Assistant `expire_after` delay, so a late subscriber does not receive stale values.
- Errors of the broker are reported with their reason, for example `Not authorized` when the user cannot publish on a topic.
- The limits announced by the broker (maximum QoS, retained messages, packet size, keep alive) are respected.

## Home Assistant

With `homeassistant = true` the machine is registered as a Home Assistant device. Discovery messages are published on start, on every reconnection and then once a minute:

| Topic | Entity |
|---|---|
| `<homeassistant-prefix>/sensor/<client-id>_<sensor.id>/config` | One sensor per enabled sensor |
| `<homeassistant-prefix>/binary_sensor/<client-id>_state/config` | Connectivity state of the machine |

`homeassistant-prefix` must match the discovery prefix of the Home Assistant MQTT integration. An example of a sensor discovery message:

```json
{
    "name": "my-pc CPU Load",
    "unit_of_measurement": "%",
    "device": {
        "name": "my-pc",
        "model": "my-pc",
        "identifiers": "my-pc"
    },
    "expire_after": 60,
    "state_topic": "lunasense/my-pc/None/cpu_load",
    "unique_id": "my-pc_cpu_load"
}
```

- `device_class` is set only when `sensor.class` is not `None`, `unit_of_measurement` only when the sensor has a unit.
- `expire_after` is 60 seconds, or three periods of the sensor if longer: the sensors become unavailable when the machine stops updating them.

## Testing

```console
cargo test          # unit tests
test/run.sh         # lunasense against a test broker, requires python3 and openssl
test/mosquitto.sh   # lunasense against Mosquitto 2 in Docker, requires docker and python3
```

The scripts print, for every scenario, what is expected, the log of lunasense and what the broker received. Temporary files go to `test/.work`.

## License

Lunasense is distributed under the MIT License, see [LICENSE.md](LICENSE.md).

## Credits

Lunasense is a rewrite of [mqtt-system-monitor](https://github.com/cmargiotta/mqtt-system-monitor) by Carmine Margiotta, Copyright (c) 2023 Carmine Margiotta, distributed under the MIT License.
