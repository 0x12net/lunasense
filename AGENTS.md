# Rules for agents

Lunasense is a Linux daemon publishing system sensors to MQTT 5 / 3.1.1, with Home Assistant discovery. Sensors are Lua scripts.

## Workflow

- Commit and push only when the maintainer explicitly asks for it, for that change. A permission given once does not cover the next changes: after editing, report and leave the changes uncommitted.
- Code, comments, commit messages and documentation are in English.

## Dependencies

- As few third-party crates as possible, and only from very large maintainers (rust-lang, tokio-rs, rustls, dtolnay, toml-rs, ...). `mlua` is the accepted exception: there is no alternative for Lua.
- Ask before adding a dependency, even a dev-dependency. Prefer a few lines of own code (see `logger.rs`, `mqtt.rs`, the random generator in the `mqtt_packet.rs` tests).
- `cargo audit` must stay clean.

## Code

- Flat layout: every module is a file directly in `src/`, no module directories.
- `cargo fmt`, and `cargo clippy --all-targets` without warnings.
- No `unsafe`. No panic on external input (broker, configuration, environment, sensor scripts).
- The daemon runs as an unprivileged user: never assume root.

## Configuration

- TOML, option names in kebab-case.
- Every option must have its `LUNASENSE_<OPTION>` environment variable: add it to `KEYS` in `configuration.rs` (a test checks it).
- Unknown options and variables are errors. Validate values at startup, with a message naming the option.

## Sensors

- The default sensors in `default/sensors/` port the Linux collectors of Prometheus node_exporter: one script per collector, with its name. Own sensors without a collector (`openrc`) follow the same rules.
- Publish rates (per second, or % of time) for counters, with the `lunasense` helpers (`src/prelude.lua`); gauges as they are.
- Sizes in bytes (`unit = "B"`, `class = "data_size"`), data rates in bytes per second (`"B/s"`, `"data_rate"`): `lunasense.add` converts them to GB and MB/s. Network sensors set `lunasense.size_unit = "MB"` in their settings.
- Missing hardware or subsystem: no values, not an error. Stay well below 1000 values per script: aggregate instead of one value per CPU x item.
- Settings (filters, limits, paths) are local variables in the `-- Settings` section at the top of the script, read with `lunasense.setting("<name>", <node_exporter default>)`: the name is the variable name, so `[sensors.<name>]` in the configuration can override it. `include` and `exclude` are reserved for the daemon filter.
- First line `-- <name>: <description>`, second line `-- Source: <files or commands>`.
- Prefer `/proc` and `/sys`; external commands only when there is no file interface, a missing command gives no values.
- Check a script with `lunasense --try default/sensors/<name>.lua`.

## Documentation

- `README.md` describes the program: building, configuration, sensors, MQTT, Home Assistant, testing.
- No installation instructions: no system directories, users, `sudo`, service files or packages.
- Keep `README.md` and `default/config.toml` in sync with the options.

## Testing

- `cargo test` for the units.
- `test/run.sh` runs the binary against the test broker (`test/broker.py`). Add a scenario for every new behavior, with its expected result.
- `test/mosquitto.sh` runs against a real Mosquitto in Docker: run it after changes to the MQTT client.
- The scripts print the results, check them by reading the output.
- The CI (`.github/workflows/ci.yml`) runs `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test`, `lunasense --try default/sensors/*.lua` and `cargo audit`: run them before reporting a change as done.
