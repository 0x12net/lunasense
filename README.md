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
sensors = ["cpu", "meminfo", "filesystem"]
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

- `LUNASENSE_SENSORS` is a comma separated list: `LUNASENSE_SENSORS=cpu,meminfo,filesystem`.
- Numeric options accept only numbers, `LUNASENSE_HOMEASSISTANT` only `true` or `false`.
- Empty variables are ignored, unknown `LUNASENSE_*` variables are rejected at startup.

If no configuration path is given and `/etc/lunasense/config.toml` does not exist, the daemon runs with the environment variables only:

```console
LUNASENSE_MQTT_BROKER=192.168.1.10 LUNASENSE_SENSORS_PATH=/opt/lunasense/sensors LUNASENSE_SENSORS=cpu lunasense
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

A sensor is enabled by adding its name to `sensors`: `cpu` runs the script `cpu.lua` from `sensors-path`.

The sensors in [default/sensors](default/sensors) port the Linux collectors of [Prometheus node_exporter](https://github.com/prometheus/node_exporter), with the same names. The differences come from Home Assistant:

- Counters are published as rates, per second or as a percentage of time: `diskstats_sda_read` is in B/s, `cpu_user` in %. Rates have a value from the second run of the sensor.
- Values are aggregated instead of being published per CPU and item: interrupts per IRQ, not per IRQ and CPU.
- Collectors with hundreds of fields (`netstat`, `vmstat`) publish the fields of the node_exporter default filters.
- Filters and paths are settings at the top of each script, with the node_exporter defaults.
- A few collectors need a syscall, netlink or D-Bus, out of reach of Lua: they use the command shown in the table, and publish nothing when it is not installed. `perf` also needs `kernel.perf_event_paranoid` at 0 or less, `ntp` and `timex` read the local time daemon (chrony or systemd-timesyncd) instead of querying a server.

A sensor finds what the machine has: without the hardware or the subsystem (ZFS, InfiniBand, a battery, ...) it publishes nothing. Files readable only by root (`slabinfo`, `rapl` on most systems) give no values either.

| Sensor | Values | Example config | Command used |
|---|---|---|---|
| `arp` | Number of ARP (IPv4 neighbour) entries per network device |  |  |
| `bcache` | Cache set usage, hit and miss rates, bypassed and dirty data, writeback rate, cache device writes and errors |  |  |
| `bonding` | Number of slaves and of active (MII up) slaves per bonding interface |  |  |
| `btrfs` | Space allocation per block group type, commits, device sizes and device errors per Btrfs filesystem |  |  |
| `buddyinfo` | Free memory blocks per NUMA node, zone and block size (order) |  |  |
| `cgroups` | Number of control groups and enabled state of each cgroup controller |  |  |
| `conntrack` | Netfilter connection tracking entries, limit and event rates |  |  |
| `cpu` | CPU time per mode in %, total and per core usage, from the kernel counters | yes |  |
| `cpu_vulnerabilities` | State of the mitigation of each known CPU vulnerability |  |  |
| `cpufreq` | Current CPU frequency per core (minimum, average, maximum on many CPUs), frequency limits and governor | yes |  |
| `diskstats` | Read and write throughput, operations per second and busy time per block device | yes |  |
| `dmi` | Firmware, board, chassis and product information of the machine (DMI/SMBIOS) |  |  |
| `dmmultipath` | State, size and number of active and failed paths per device-mapper multipath device |  |  |
| `drbd` | Connection state, roles, disk states, network and disk throughput, pending requests and out of sync data per DRBD device |  |  |
| `drm` | GPU usage and memory (VRAM, GTT) of the AMD graphics cards |  |  |
| `edac` | Correctable and uncorrectable memory errors per memory controller, csrow and channel |  |  |
| `entropy` | Entropy available in the kernel random pool and pool size, in bits |  |  |
| `ethtool` | Error, drop and miss counters per second of the network interface drivers (ethtool -S) |  | ethtool |
| `fibrechannel` | Port state and speed, frame and data rates, error counts per Fibre Channel host |  |  |
| `filefd` | Number of allocated file handles and the maximum |  |  |
| `filesystem` | Size, free and available space, used %, inodes and read-only state per mount point | yes | df |
| `hwmon` | Temperatures, fans, voltages, currents, power and energy of the hardware monitoring chips | yes |  |
| `infiniband` | State, rate, traffic and error rates of the InfiniBand (and RoCE/iWARP) ports |  |  |
| `interrupts` | Hardware interrupts per second per IRQ, summed over the CPUs, MSI queues summed per device |  |  |
| `ipvs` | IPVS (Linux virtual server) connection, packet and byte rates, services, backends and their connections |  |  |
| `kernel_hung` | Number of hung tasks detected by the kernel since the boot |  |  |
| `ksmd` | Kernel samepage merging state, shared pages and full scan rate |  |  |
| `lnstat` | Linux network cache statistics (neighbour tables, conntrack, route cache), summed over the CPUs |  |  |
| `loadavg` | Load averages over 1, 5 and 15 minutes | yes |  |
| `logind` | Number of login sessions, per type, class and remote or local |  | loginctl |
| `mdadm` | State, disks (active, failed, spare, required, degraded), size and sync progress per software RAID device |  |  |
| `meminfo` | Every field of the kernel memory statistics in bytes, and the memory used in % | yes |  |
| `meminfo_numa` | Memory statistics per NUMA node in bytes, and NUMA allocation rates |  |  |
| `mountstats` | Per NFS mount point: throughput, operations per second, READ and WRITE rates and round trip times, timeouts |  |  |
| `netclass` | Operational state, carrier, link speed and MTU of each network interface |  |  |
| `netdev` | Bytes, packets, errors and drops per second received and transmitted by each network interface | yes |  |
| `netstat` | IP, ICMP, TCP and UDP protocol counters per second (node_exporter default field selection) |  |  |
| `network_route` | Number of IPv4 and IPv6 unicast routes, interface and gateway of the default routes |  |  |
| `nfs` | NFS client RPC rates (calls, retransmissions) and rates of the main operations, all NFS versions summed |  |  |
| `nfsd` | NFS server throughput, threads, RPC and reply cache rates, rates of the main operations, all NFS versions summed |  |  |
| `ntp` | State of the NTP synchronization: server, stratum, leap status, root delay and dispersion, offset, sanity |  | chronyc or timedatectl |
| `nvme` | Model, serial, firmware and state per NVMe controller, size and used space per namespace |  |  |
| `nvmesubsystem` | NVMe-oF / multipath subsystems: I/O policy, number of controller paths and live paths, state per path |  |  |
| `os` | Operating system name, version and support end from os-release | yes |  |
| `pcidevice` | Identification, power state and PCIe link speed and width of the PCI devices |  |  |
| `perf` | System wide rates of CPU hardware and software events (cycles, instructions, cache misses, faults...) |  | perf |
| `powersupplyclass` | State, charge, voltage, current and power of the batteries and power supplies | yes |  |
| `pressure` | Pressure stall information, share of time tasks are stalled on CPU, IO, memory and IRQ in % | yes |  |
| `processes` | Number of processes and threads, per state, and their limits |  |  |
| `qdisc` | Traffic of the root queueing discipline of each network interface: bytes, packets, drops per second, queue length |  | tc |
| `rapl` | Power drawn by the RAPL zones (CPU packages, cores, uncore, DRAM, platform) |  |  |
| `resctrl` | Memory bandwidth and last level cache occupancy per L3 domain (Intel RDT, AMD QoS) |  |  |
| `runit` | State of the runit services and time since their last change |  |  |
| `schedstat` | Scheduler time running and waiting for a CPU in %, and timeslices per second, over all CPUs |  |  |
| `selinux` | Whether SELinux is enabled, its current and configured enforcement modes |  |  |
| `slabinfo` | Objects and object size of the largest kernel slab caches (readable by root only) |  |  |
| `sockstat` | Sockets in use per protocol (IPv4 and IPv6), orphaned and TIME_WAIT TCP sockets, socket memory |  |  |
| `softirqs` | Software interrupts per second per type, summed over the CPUs |  |  |
| `softnet` | Network packets processed, dropped and squeezed per second in the softirq backlog, summed over the CPUs |  |  |
| `stat` | Context switch, fork, interrupt and softirq rates, running and blocked processes, boot time |  |  |
| `supervisord` | State and uptime of the processes managed by supervisord |  | supervisorctl |
| `swap` | Size, used space and priority of each swap device or file | yes |  |
| `sysctl` | Values of chosen kernel parameters (sysctl), none by default |  |  |
| `systemd` | Number of units per state, failed units, system state, systemd version and virtualization | yes | systemctl |
| `tainted` | Kernel taint mask, its flags and whether the kernel is tainted |  |  |
| `tapestats` | Read and write throughput, operations per second, busy time and outstanding I/O per SCSI tape drive |  |  |
| `tcpstat` | Number of TCP connections per state (IPv4 and IPv6) and bytes waiting in their queues |  |  |
| `textfile` | Samples of the Prometheus text format files written by other programs (cron jobs...) |  |  |
| `thermal_zone` | Temperature of the thermal zones and state of the cooling devices per type | yes |  |
| `time` | System time, time zone and its offset, current and available clock sources |  |  |
| `timex` | Kernel clock discipline: synchronization, frequency adjustment and offset |  | timedatectl or chronyc |
| `udp_queues` | Memory allocated in the kernel for UDP datagrams in the send and receive queues, IPv4 and IPv6 |  |  |
| `uname` | Kernel name, release, version, machine architecture, host and domain names | yes |  |
| `vmstat` | Virtual memory event rates (page faults, paging, swapping, OOM kills) |  |  |
| `watchdog` | State, timeouts and time left of the hardware and software watchdogs |  |  |
| `wifi` | Wireless link quality, signal, connection, frequency, bitrates and station traffic of the WiFi interfaces |  | iw (optional) |
| `xfrm` | IPsec (XFRM) error counters per second |  |  |
| `xfs` | Main XFS operation rates per device (extents, block mapping, directory, inode, log, read/write calls) |  |  |
| `zfs` | ARC size and hit rates, pool states, pool and dataset throughput |  |  |
| `zoneinfo` | Memory pages per NUMA node and zone (free, watermarks, sizes, LRU lists) and NUMA allocation rates |  |  |

### Writing a sensor

A sensor is a Lua 5.4 script run on every update. It adds its values to `sensor.values`:

```lua
local load = lunasense.read("/proc/loadavg")
lunasense.add{ id = "load1", name = "Load 1m", value = tonumber(load:match("^(%S+)")) }

for line in lunasense.lines("/proc/net/dev") do
	local interface, received = line:match("^%s*([^:]+):%s*(%d+)")
	if interface then
		lunasense.add{
			id = lunasense.id("netdev", interface, "receive"),
			name = "Network " .. interface .. " receive",
			value = lunasense.rate("receive " .. interface, tonumber(received)),
			unit = "B/s",
			class = "data_rate",
		}
	end
end
```

Each value is a table:

| Field | Required | Description |
|---|---|---|
| `id` | yes | Used in topics and Home Assistant ids: letters, digits, `-` and `_`, unique among all the sensors |
| `value` | yes | A number, a string, or a boolean published as `ON` / `OFF`. A `nil` value is skipped: rates have no value on the first run |
| `name` | no | Human readable name, the id by default |
| `unit` | no | Unit of the value, `%`, `°C`, `B/s`, ... |
| `class` | no | Home Assistant [device class](https://www.home-assistant.io/integrations/sensor/#device-class), `None` (the default) if there is none, same characters as `id`; it is also part of the topic |
| `state_class` | no | Home Assistant [state class](https://developers.home-assistant.io/docs/core/entity/sensor/#available-state-classes): `measurement` (the default for numbers), `total`, `total_increasing`, or `none` |

And for the whole script:

```lua
sensor.period = 300   -- optional, seconds between two runs, update-period by default
```

A script with a single value can also set it directly: `sensor.value`, `sensor.id`, `sensor.name`, ... with the same fields.

The `lunasense` table gives the scripts a few helpers:

| Helper | Description |
|---|---|
| `lunasense.add(value)` | Adds a value to `sensor.values`. An id already added in the run gets a suffix: `_2`, `_3`, ... |
| `lunasense.read(path)` | Content of a file without its trailing newlines, `nil` if it cannot be read |
| `lunasense.number(path)` | Content of a file as a number, `nil` otherwise |
| `lunasense.lines(path)` | Iterator on the lines of a file, empty if it cannot be read |
| `lunasense.list(dir)` | Sorted names of the entries of a directory, empty if it cannot be read |
| `lunasense.run(command)` | Output of a shell command, `nil` if it fails |
| `lunasense.id(...)` | An identifier from its parts: `lunasense.id("Disk", "sda1", "read")` is `disk_sda1_read` |
| `lunasense.rate(key, counter)` | Per second rate of a counter since the previous run, `nil` on the first run or after a reset |
| `lunasense.delta(key, counter)` | Change of a counter since the previous run, and the elapsed seconds |
| `lunasense.ratio(key, part, total)` | Percentage of the change of `part` in the change of `total`, the CPU time of a mode for example |
| `lunasense.round(value, digits)` | `value` rounded to `digits` decimals |
| `lunasense.time()` | Monotonic clock in seconds |

`lunasense --try script.lua...` runs scripts twice, one second apart, and prints the values of the second run: a quick way to check a sensor without a broker.

- A script that finds nothing to publish (missing hardware) adds no value: that is not an error.
- The `sensor` table is reset before each run, global variables are kept, so a script can remember values between runs. The `lunasense` rates keep their state too: the counter of a key not used during 3 runs is forgotten (device gone), the next rate of that key is `nil`. A key used twice in one run is two counters, in the order of the calls.
- If the script raises an error, nothing is published for that sensor until it works again. The error is logged once.
- A script publishes at most 1000 values: the next ones are dropped, with a warning. An id published by two sensors belongs to the first one, the other one is skipped with a warning.
- Each sensor runs in its own thread and is given 5 seconds, or the update period if shorter. Lua code running longer is stopped. A script waiting longer in a blocking call (`io.popen`, a file on an unreachable network mount, ...) cannot be stopped: it is skipped until the call returns, the other sensors are not delayed.
- The memory of a sensor is limited to 32 MiB.
- `sensor.period` is for values that change slowly or are expensive to read. It applies from the second run, as it is known only once the script ran. Sensors run on the updates, so the period is rounded to the nearest multiple of `update-period`, and a period shorter than `update-period` is `update-period`. The values are published only when the sensor runs, and their Home Assistant `expire_after` becomes three periods. They are retained, so that Home Assistant gets them right after a restart instead of waiting for the next run: with MQTT 5 the broker drops them once expired, with MQTT 3.1.1 the last value stays on the broker.

## MQTT

Lunasense supports MQTT 5 and MQTT 3.1.1. With `mqtt-version = "auto"` (the default) it connects with MQTT 5 and switches to 3.1.1 if the broker refuses it.

| Topic | Payload |
|---|---|
| `<prefix>/<client-id>/<sensor.class>/<sensor.id>` | Sensor value, retained for the sensors with a `sensor.period` longer than `update-period` |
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
    "name": "my-pc CPU usage",
    "unit_of_measurement": "%",
    "state_class": "measurement",
    "device": {
        "name": "my-pc",
        "model": "my-pc",
        "identifiers": "my-pc"
    },
    "expire_after": 60,
    "state_topic": "lunasense/my-pc/None/cpu_usage",
    "unique_id": "my-pc_cpu_usage"
}
```

- `device_class` is set only when the class is not `None`, `unit_of_measurement` only when the value has a unit, `state_class` only when it has one.
- `expire_after` is 60 seconds, or three periods of the sensor if longer: the sensors become unavailable when the machine stops updating them.

## Testing

```console
cargo test          # unit tests
test/run.sh         # lunasense against a test broker, requires python3 and openssl
test/mosquitto.sh   # lunasense against Mosquitto 2 in Docker, requires docker and python3
```

The scripts print, for every scenario, what is expected, the log of lunasense and what the broker received. Temporary files go to `test/.work`.

The [CI](.github/workflows/ci.yml) checks the formatting, runs clippy and the unit tests, runs every default sensor with `--try`, and audits the dependencies for security advisories, also once a week.

## License

Lunasense is distributed under the MIT License, see [LICENSE.md](LICENSE.md).

## Credits

Lunasense is a rewrite of [mqtt-system-monitor](https://github.com/cmargiotta/mqtt-system-monitor) by Carmine Margiotta, Copyright (c) 2023 Carmine Margiotta, distributed under the MIT License.

The default sensors are modelled on the Linux collectors of [Prometheus node_exporter](https://github.com/prometheus/node_exporter), distributed under the Apache License 2.0: they follow its collectors, names and default filters, reimplemented as Lua scripts.
