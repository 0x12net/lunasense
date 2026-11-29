use std::collections::BTreeMap;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use serde::Deserialize;
use toml::{Table, Value};

use crate::template::{Required, Template};

/// MQTT protocol version used to connect to the broker.
#[derive(Deserialize, Clone, Copy, Debug, Default, PartialEq)]
pub enum MqttVersion {
    /// MQTT 5, falling back to 3.1.1 if the broker does not support it.
    #[default]
    #[serde(rename = "auto")]
    Auto,
    #[serde(rename = "5")]
    V5,
    #[serde(rename = "3.1.1")]
    V311,
}

/// `[sensors.<name>]`: an enabled sensor and its parameters.
#[derive(Deserialize, Clone, Debug, Default, PartialEq)]
pub struct SensorConfig {
    /// Patterns of the ids to publish, all if empty. `*` matches any text.
    #[serde(default)]
    pub include: Vec<String>,
    /// Patterns of the ids not to publish.
    #[serde(default)]
    pub exclude: Vec<String>,
    /// The other keys: settings of the script, see `lunasense.setting`.
    #[serde(flatten)]
    pub settings: Table,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Configuration {
    /// The configuration file, None if it does not exist.
    #[serde(skip)]
    pub file: Option<PathBuf>,

    /// The enabled sensors, by name.
    #[serde(default)]
    pub sensors: BTreeMap<String, SensorConfig>,
    /// Directory of the sensor scripts, relative paths start from the
    /// directory of the configuration file.
    #[serde(rename = "sensors-path", default = "default_sensors_path")]
    pub sensors_path: PathBuf,

    #[serde(rename = "update-period", default = "default_update_period")]
    pub update_period: u64,

    /// Template of the topic of the values, see `topic_template`.
    #[serde(rename = "topic", default = "default_topic")]
    topic_text: String,
    /// Template of the Home Assistant discovery topics, no discovery if not
    /// set. See `homeassistant`.
    #[serde(rename = "homeassistant")]
    homeassistant_text: Option<String>,
    /// Name of this machine, the hostname if not set: see `host`.
    #[serde(rename = "host")]
    host_text: Option<String>,

    #[serde(rename = "mqtt-broker")]
    pub mqtt_broker: String,
    /// Defaults to 1883, or 8883 with TLS: see `broker_port()`.
    #[serde(rename = "mqtt-broker-port")]
    pub mqtt_broker_port: Option<u16>,
    #[serde(rename = "mqtt-version", default)]
    pub mqtt_version: MqttVersion,
    #[serde(rename = "mqtt-tls", default)]
    pub mqtt_tls: bool,
    /// PEM CA bundle, the system one if not set.
    #[serde(rename = "mqtt-ca")]
    pub mqtt_ca: Option<PathBuf>,
    /// PEM client certificate, requires `mqtt_client_key`.
    #[serde(rename = "mqtt-client-cert")]
    pub mqtt_client_cert: Option<PathBuf>,
    /// PEM client private key, requires `mqtt_client_cert`.
    #[serde(rename = "mqtt-client-key")]
    pub mqtt_client_key: Option<PathBuf>,
    #[serde(rename = "mqtt-user")]
    pub mqtt_user: Option<String>,
    #[serde(rename = "mqtt-password")]
    pub mqtt_password: Option<String>,

    #[serde(rename = "log-verbosity", default = "default_log_level")]
    pub log_verbosity: usize,

    /// Name of this machine: the short hostname. In the topics ({host}), the
    /// MQTT client id and the Home Assistant ids.
    #[serde(skip)]
    pub host: String,
    /// Topic of a value: {sensor}, {class} and {id} to replace.
    #[serde(skip)]
    pub topic: Template,
    /// Home Assistant discovery topic: {component}, {sensor}, {class} and
    /// {id} to replace. None: no discovery.
    #[serde(skip)]
    pub homeassistant: Option<Template>,
}

/// Placeholders of `topic`.
const TOPIC_PLACEHOLDERS: &[&str] = &["host", "sensor", "class", "id"];
/// Placeholders of `homeassistant`.
const DISCOVERY_PLACEHOLDERS: &[&str] = &["host", "component", "sensor", "class", "id"];

/// The topic of the ON/OFF state of the machine is `topic` with these values.
pub const STATE_SENSOR: &str = "lunasense";
pub const STATE_CLASS: &str = "connectivity";
pub const STATE_ID: &str = "state";

const fn default_update_period() -> u64 {
    10
}

const fn default_log_level() -> usize {
    2
}

fn default_topic() -> String {
    String::from("lunasense/{host}/{id}")
}

/// The short hostname (before the first '.'), empty if it cannot be read:
/// rejected by the validation.
fn hostname() -> String {
    std::fs::read_to_string("/proc/sys/kernel/hostname")
        .map(|hostname| {
            hostname
                .trim()
                .split('.')
                .next()
                .unwrap_or_default()
                .to_string()
        })
        .unwrap_or_default()
}

/// The hostname, sensor names, ids and classes are parts of topics and of
/// Home Assistant ids, which accept only these characters.
pub fn is_identifier(value: &str) -> bool {
    !value.is_empty()
        && value
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

fn default_sensors_path() -> PathBuf {
    PathBuf::from("sensors")
}

/// Environment variable with the path of the configuration file.
pub const CONFIG_PATH_ENV: &str = "LUNASENSE_CONFIG";

const ENV_PREFIX: &str = "LUNASENSE_";

/// How the value of an environment variable is converted.
#[derive(Clone, Copy)]
enum Kind {
    /// Taken as is, so "12345" stays a string.
    String,
    /// A non negative integer.
    Integer,
    /// true or false.
    Bool,
    /// Comma separated names of the enabled sensors: their tables in the
    /// file are kept, the other sensors are disabled.
    Sensors,
}

/// `LUNASENSE_SENSOR_<SENSOR>__<KEY>`: a parameter of a sensor.
const SENSOR_ENV_PREFIX: &str = "LUNASENSE_SENSOR_";

/// Every configuration key, each can be overridden by `LUNASENSE_<KEY>`.
const KEYS: &[(&str, Kind)] = &[
    ("sensors", Kind::Sensors),
    ("sensors-path", Kind::String),
    ("update-period", Kind::Integer),
    ("host", Kind::String),
    ("topic", Kind::String),
    ("homeassistant", Kind::String),
    ("mqtt-broker", Kind::String),
    ("mqtt-broker-port", Kind::Integer),
    ("mqtt-version", Kind::String),
    ("mqtt-tls", Kind::Bool),
    ("mqtt-ca", Kind::String),
    ("mqtt-client-cert", Kind::String),
    ("mqtt-client-key", Kind::String),
    ("mqtt-user", Kind::String),
    ("mqtt-password", Kind::String),
    ("log-verbosity", Kind::Integer),
];

/// `update-period` -> `LUNASENSE_UPDATE_PERIOD`
fn env_name(key: &str) -> String {
    format!("{ENV_PREFIX}{}", key.to_uppercase().replace('-', "_"))
}

fn env_value(name: &str, kind: Kind, value: &str) -> Result<Value, String> {
    match kind {
        Kind::String => Ok(Value::String(value.to_string())),
        Kind::Sensors => Ok(Value::Array(
            value
                .split(',')
                .map(str::trim)
                .filter(|item| !item.is_empty())
                .map(|item| Value::String(item.to_string()))
                .collect(),
        )),
        Kind::Integer => value
            .parse::<u32>()
            .map(|value| Value::Integer(value.into()))
            .map_err(|_| format!("{name}: expected a number, got '{value}'")),
        Kind::Bool => match value {
            "true" => Ok(Value::Boolean(true)),
            "false" => Ok(Value::Boolean(false)),
            _ => Err(format!("{name}: expected true or false, got '{value}'")),
        },
    }
}

/// Overrides the values of `config` with the `LUNASENSE_*` environment variables.
/// Empty variables are ignored, unknown ones are an error.
fn apply_env(
    config: &mut Table,
    vars: impl IntoIterator<Item = (String, String)>,
) -> Result<(), String> {
    let mut vars: Vec<(String, String)> = vars
        .into_iter()
        .filter(|(name, value)| {
            name.starts_with(ENV_PREFIX) && name != CONFIG_PATH_ENV && !value.is_empty()
        })
        .collect();
    // The parameters of the sensors apply to the list of LUNASENSE_SENSORS.
    vars.sort_by_key(|(name, _)| name.starts_with(SENSOR_ENV_PREFIX));

    for (name, value) in vars {
        if let Some(rest) = name.strip_prefix(SENSOR_ENV_PREFIX) {
            apply_sensor_env(config, &name, rest, &value)?;
            continue;
        }

        let (key, kind) = KEYS
            .iter()
            .find(|(key, _)| env_name(key) == name)
            .ok_or_else(|| format!("unknown environment variable {name}"))?;

        let value = env_value(&name, *kind, &value)?;
        if let Kind::Sensors = kind {
            set_sensors(config, &value);
        } else {
            config.insert(key.to_string(), value);
        }
    }

    Ok(())
}

/// LUNASENSE_SENSORS: the listed sensors, with their tables of the file.
fn set_sensors(config: &mut Table, names: &Value) {
    let mut file = match config.remove("sensors") {
        Some(Value::Table(sensors)) => sensors,
        _ => Table::new(),
    };
    let sensors = names
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .map(|name| {
            let table = file
                .remove(name)
                .unwrap_or_else(|| Value::Table(Table::new()));
            (name.to_string(), table)
        })
        .collect();
    config.insert(String::from("sensors"), Value::Table(sensors));
}

/// `LUNASENSE_SENSOR_<SENSOR>__<KEY>=<TOML value>`, `rest` without the
/// prefix. Enables the sensor. A value that is not TOML is a string.
fn apply_sensor_env(config: &mut Table, name: &str, rest: &str, value: &str) -> Result<(), String> {
    let Some((sensor, key)) = rest
        .split_once("__")
        .filter(|(s, k)| !s.is_empty() && !k.is_empty())
    else {
        return Err(format!(
            "{name}: expected {SENSOR_ENV_PREFIX}<SENSOR>__<PARAMETER>, with two '_' before the parameter"
        ));
    };

    let sensors = config
        .entry("sensors")
        .or_insert_with(|| Value::Table(Table::new()));
    let Value::Table(sensors) = sensors else {
        return Err(String::from("sensors must be a table of sensors"));
    };

    // Environment variables are upper case, '-' is written '_'.
    let same = |a: &str, b: &str| {
        a.replace('-', "_")
            .eq_ignore_ascii_case(&b.replace('-', "_"))
    };
    let sensor = sensors
        .keys()
        .find(|known| same(known, sensor))
        .cloned()
        .unwrap_or_else(|| sensor.to_lowercase());
    let Value::Table(parameters) = sensors
        .entry(sensor.clone())
        .or_insert_with(|| Value::Table(Table::new()))
    else {
        return Err(format!("sensors.{sensor} must be a table"));
    };

    let value = format!("value = {value}")
        .parse::<Table>()
        .ok()
        .and_then(|mut table| table.remove("value"))
        .unwrap_or_else(|| Value::String(value.to_string()));
    parameters.insert(key.to_lowercase(), value);
    Ok(())
}

/// The parameters of the sensors given by the `LUNASENSE_SENSOR_*`
/// environment variables, for `--try`.
pub fn sensors_from_env(
    vars: impl IntoIterator<Item = (String, String)>,
) -> Result<BTreeMap<String, SensorConfig>, String> {
    let mut config = Table::new();
    for (name, value) in vars {
        if let Some(rest) = name.strip_prefix(SENSOR_ENV_PREFIX) {
            if !value.is_empty() {
                apply_sensor_env(&mut config, &name, rest, &value)?;
            }
        }
    }
    match config.remove("sensors") {
        Some(sensors) => sensors
            .try_into()
            .map_err(|e: toml::de::Error| e.to_string()),
        None => Ok(BTreeMap::new()),
    }
}

/// Lua variable names: the settings of a script.
fn is_setting_name(name: &str) -> bool {
    name.chars()
        .next()
        .is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
}

impl Configuration {
    pub fn broker_port(&self) -> u16 {
        self.mqtt_broker_port
            .unwrap_or(if self.mqtt_tls { 8883 } else { 1883 })
    }

    /// Loads the configuration file and applies the environment overrides.
    /// A missing file is accepted only when `required` is false.
    pub fn load(path: &str, required: bool) -> Result<Configuration, String> {
        let (text, file) = match std::fs::read_to_string(path) {
            Ok(text) => (text, Some(PathBuf::from(path))),
            Err(error) if error.kind() == ErrorKind::NotFound && !required => (String::new(), None),
            Err(error) => {
                return Err(format!(
                    "Cannot read the configuration from {path}: {error}"
                ));
            }
        };

        let mut config = Self::parse(&text, std::env::vars())
            .map_err(|error| format!("Invalid configuration in {path}: {error}"))?;

        // Relative paths start from the directory of the configuration file.
        let config_dir = Path::new(path).parent().unwrap_or(Path::new("."));
        let resolve = |path: &mut PathBuf| {
            if path.is_relative() {
                *path = config_dir.join(&*path);
            }
        };

        resolve(&mut config.sensors_path);
        config
            .mqtt_ca
            .iter_mut()
            .chain(config.mqtt_client_cert.iter_mut())
            .chain(config.mqtt_client_key.iter_mut())
            .for_each(resolve);

        config.file = file;
        Ok(config)
    }

    fn parse(
        text: &str,
        env: impl IntoIterator<Item = (String, String)>,
    ) -> Result<Configuration, String> {
        Self::parse_with_host(text, env, hostname())
    }

    fn parse_with_host(
        text: &str,
        env: impl IntoIterator<Item = (String, String)>,
        host: String,
    ) -> Result<Configuration, String> {
        let mut values: Table = text.parse().map_err(|e: toml::de::Error| e.to_string())?;

        apply_env(&mut values, env)?;

        let mut config: Configuration = Value::Table(values)
            .try_into()
            .map_err(|e: toml::de::Error| e.to_string())?;

        if config.update_period == 0 {
            return Err(String::from("update-period must be greater than 0"));
        }
        config.set_templates(host)?;
        for (name, sensor) in &config.sensors {
            if !is_identifier(name) {
                return Err(format!(
                    "sensor name '{name}' must contain only letters, digits, '-' and '_'"
                ));
            }
            if let Some(pattern) = sensor
                .include
                .iter()
                .chain(&sensor.exclude)
                .find(|p| p.is_empty())
            {
                return Err(format!(
                    "sensors.{name}: empty pattern '{pattern}' in include or exclude"
                ));
            }
            if let Some(key) = sensor.settings.keys().find(|key| !is_setting_name(key)) {
                return Err(format!(
                    "sensors.{name}.{key}: a setting name contains only letters, digits and '_', and does not start with a digit"
                ));
            }
        }
        if config.mqtt_password.is_some() && config.mqtt_user.is_none() {
            return Err(String::from("mqtt-password requires mqtt-user"));
        }
        if config.mqtt_client_cert.is_some() != config.mqtt_client_key.is_some() {
            return Err(String::from(
                "mqtt-client-cert and mqtt-client-key must be set together",
            ));
        }
        // Never fall back silently to an unencrypted connection.
        if !config.mqtt_tls && (config.mqtt_ca.is_some() || config.mqtt_client_cert.is_some()) {
            return Err(String::from(
                "mqtt-ca, mqtt-client-cert and mqtt-client-key require mqtt-tls = true",
            ));
        }

        Ok(config)
    }

    fn set_templates(&mut self, hostname: String) -> Result<(), String> {
        let host = match &self.host_text {
            Some(host) if !is_identifier(host) => {
                return Err(format!(
                    "host '{host}' must contain only letters, digits, '-' and '_': it is used in topics and Home Assistant ids"
                ));
            }
            Some(host) => host.clone(),
            None if hostname.is_empty() => {
                return Err(String::from(
                    "the hostname cannot be read, set the option host",
                ));
            }
            None if !is_identifier(&hostname) => {
                return Err(format!(
                    "the hostname '{hostname}' must contain only letters, digits, '-' and '_': it is used in topics and Home Assistant ids, set the option host"
                ));
            }
            None => hostname,
        };

        self.topic = Template::parse(
            "topic",
            &self.topic_text,
            &host,
            TOPIC_PLACEHOLDERS,
            &[Required {
                name: "id",
                reason: "each value needs its own topic",
            }],
        )?;

        if let Some(text) = &self.homeassistant_text {
            let template = Template::parse(
                "homeassistant",
                text,
                &host,
                DISCOVERY_PLACEHOLDERS,
                &[
                    Required {
                        name: "component",
                        reason: "sensors and the binary sensor of the state need their own topics",
                    },
                    Required {
                        name: "id",
                        reason: "each value needs its own topic",
                    },
                ],
            )?;
            // <prefix>/<component>/[<node_id>/]<object_id>/config
            if !text.ends_with("/config") {
                return Err(format!(
                    "homeassistant '{text}' must end with '/config', like the Home Assistant discovery topics"
                ));
            }
            self.homeassistant = Some(template);
        }

        self.host = host;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(text: &str) -> Result<Configuration, String> {
        Configuration::parse_with_host(text, [], String::from("pc"))
    }

    fn parse_env(text: &str, env: &[(&str, &str)]) -> Result<Configuration, String> {
        Configuration::parse_with_host(
            text,
            env.iter().map(|(k, v)| (k.to_string(), v.to_string())),
            String::from("pc"),
        )
    }

    #[test]
    fn dashed_keys_are_read() {
        let config =
            parse("mqtt-broker = 'b'\nupdate-period = 5\nmqtt-user = 'u'\nmqtt-password = 'p'\n")
                .unwrap();

        assert_eq!(5, config.update_period);
        assert_eq!(Some("u".to_string()), config.mqtt_user);
        assert_eq!(1883, config.broker_port());
        assert_eq!(MqttVersion::Auto, config.mqtt_version);
        assert_eq!("lunasense/pc/{id}", config.topic.as_str());
        assert_eq!(None, config.homeassistant);
    }

    #[test]
    fn hostname_is_the_host() {
        let config = Configuration::parse("mqtt-broker = 'b'\n", []).unwrap();
        let hostname = std::fs::read_to_string("/proc/sys/kernel/hostname").unwrap();
        assert_eq!(hostname.trim().split('.').next().unwrap(), config.host);

        for invalid in ["", "my_pc!"] {
            let error =
                Configuration::parse_with_host("mqtt-broker = 'b'\n", [], invalid.to_string())
                    .err()
                    .unwrap();
            assert!(error.contains("hostname"), "{error}");
        }

        // The option host replaces the hostname, even a bad one.
        for hostname in ["pc", "", "my_pc!"] {
            let config = Configuration::parse_with_host(
                "mqtt-broker = 'b'\nhost = 'web-1'\n",
                [],
                hostname.to_string(),
            )
            .unwrap();
            assert_eq!("web-1", config.host);
            assert_eq!("lunasense/web-1/{id}", config.topic.as_str());
        }
        let config = parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_HOST", "env-pc")]).unwrap();
        assert_eq!("env-pc", config.host);
        let error = parse("mqtt-broker = 'b'\nhost = 'my.pc'\n").err().unwrap();
        assert!(error.contains("host 'my.pc'"), "{error}");
    }

    #[test]
    fn templates() {
        let config = parse(
            "mqtt-broker = 'b'\ntopic = 'home/{host}/{sensor}/{id}'\nhomeassistant = 'ha/{component}/{host}_{id}/config'\n",
        )
        .unwrap();
        assert_eq!("home/pc/{sensor}/{id}", config.topic.as_str());
        assert_eq!(
            "ha/{component}/pc_{id}/config",
            config.homeassistant.unwrap().as_str()
        );

        for (text, option) in [
            ("topic = 'lunasense/{host}'", "topic 'lunasense/{host}'"),
            (
                "topic = 'a/{component}/{id}'",
                "unknown placeholder {component}",
            ),
            ("topic = 'a/#/{id}'", "topic 'a/#/{id}'"),
            (
                "homeassistant = 'ha/sensor/{id}/config'",
                "must contain {component}",
            ),
            (
                "homeassistant = 'ha/{component}/{host}/config'",
                "must contain {id}",
            ),
            (
                "homeassistant = 'ha/{component}/{id}'",
                "must end with '/config'",
            ),
            ("homeassistant = true", "homeassistant"),
        ] {
            let error = parse(&format!("mqtt-broker = 'b'\n{text}\n"))
                .err()
                .unwrap_or_else(|| panic!("{text}"));
            assert!(error.contains(option), "{text}: {error}");
        }
    }

    #[test]
    fn identifiers() {
        for valid in ["pc", "my-pc_2", "PC"] {
            assert!(is_identifier(valid), "{valid}");
        }
        for invalid in ["", "my.pc", "my pc", "a/b", "a#", "a+", "../x", "ñ"] {
            assert!(!is_identifier(invalid), "{invalid}");
        }

        assert!(parse("mqtt-broker = 'b'\n[sensors.cpu_load]\n").is_ok());
        let error = parse("mqtt-broker = 'b'\n[sensors.'../../etc/x']\n")
            .err()
            .unwrap();
        assert!(error.contains("sensor name"), "{error}");
    }

    #[test]
    fn mqtt_versions() {
        let version = |value: &str| {
            parse(&format!("mqtt-broker = 'b'\nmqtt-version = '{value}'\n"))
                .map(|config| config.mqtt_version)
        };

        assert_eq!(Ok(MqttVersion::Auto), version("auto"));
        assert_eq!(Ok(MqttVersion::V5), version("5"));
        assert_eq!(Ok(MqttVersion::V311), version("3.1.1"));
        assert!(version("4").is_err());

        let config = parse_env(
            "mqtt-broker = 'b'\n",
            &[("LUNASENSE_MQTT_VERSION", "3.1.1")],
        )
        .unwrap();
        assert_eq!(MqttVersion::V311, config.mqtt_version);
    }

    #[test]
    fn sensors_path_is_relative_to_config() {
        let dir = std::env::temp_dir().join(format!("lunasense-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let load = |text: &str| {
            let path = dir.join("config.toml");
            std::fs::write(&path, text).unwrap();
            Configuration::load(path.to_str().unwrap(), true)
                .ok()
                .unwrap()
        };

        assert_eq!(
            dir.join("sensors"),
            load("mqtt-broker = 'b'\n").sensors_path
        );
        assert_eq!(
            dir.join("lua"),
            load("mqtt-broker = 'b'\nsensors-path = 'lua'\n").sensors_path
        );
        assert_eq!(
            PathBuf::from("/opt/sensors"),
            load("mqtt-broker = 'b'\nsensors-path = '/opt/sensors'\n").sensors_path
        );

        let config = load("mqtt-broker = 'b'\nmqtt-tls = true\nmqtt-ca = 'ca.pem'\n");
        assert_eq!(Some(dir.join("ca.pem")), config.mqtt_ca);

        let missing = dir.join("missing.toml");
        assert!(Configuration::load(missing.to_str().unwrap(), true).is_err());

        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn invalid_values_are_rejected() {
        assert!(parse("mqtt-broker = 'b'\nupdate-period = 0\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nupdate_period = 5\n").is_err());
        assert!(parse("update-period = 5\n").is_err());
        assert!(parse("mqtt-broker = 'b'\ntopic = ''\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nprefix = 'x'\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nclient-id = 'x'\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nupdate-period = '5'\n").is_err());
        assert!(parse("mqtt-broker: 'b'\n").is_err());
    }

    #[test]
    fn env_overrides_file() {
        let config = parse_env(
            "mqtt-broker = 'file'\nupdate-period = 5\n[sensors.a]\n[sensors.total_memory]\nlimit = 3\n",
            &[
                ("LUNASENSE_MQTT_BROKER", "env"),
                ("LUNASENSE_UPDATE_PERIOD", "30"),
                ("LUNASENSE_SENSORS", "cpu_load, total_memory,"),
                ("LUNASENSE_HOMEASSISTANT", "ha/{component}/{id}/config"),
                ("LUNASENSE_TOPIC", "x/{id}"),
                ("LUNASENSE_MQTT_USER", "u"),
                ("LUNASENSE_MQTT_PASSWORD", "12345"),
                ("LUNASENSE_SENSORS_PATH", "/opt/lua"),
                ("LUNASENSE_CONFIG", "/ignored.toml"),
                ("HOME", "/root"),
            ],
        )
        .unwrap();

        assert_eq!("env", config.mqtt_broker);
        assert_eq!(30, config.update_period);
        let names: Vec<&String> = config.sensors.keys().collect();
        assert_eq!(vec!["cpu_load", "total_memory"], names);
        // The parameters of the file are kept.
        assert_eq!(
            Some(&Value::Integer(3)),
            config.sensors["total_memory"].settings.get("limit")
        );
        assert_eq!(
            "ha/{component}/{id}/config",
            config.homeassistant.unwrap().as_str()
        );
        assert_eq!("x/{id}", config.topic.as_str());
        assert_eq!(Some("12345".to_string()), config.mqtt_password);
        assert_eq!(PathBuf::from("/opt/lua"), config.sensors_path);
    }

    #[test]
    fn env_without_file() {
        let config = parse_env("", &[("LUNASENSE_MQTT_BROKER", "b")]).unwrap();
        assert_eq!("b", config.mqtt_broker);

        let config = parse_env(
            "# only\n\n  # comments\n",
            &[("LUNASENSE_MQTT_BROKER", "b")],
        )
        .unwrap();
        assert_eq!("b", config.mqtt_broker);

        assert!(parse_env("", &[]).is_err());
    }

    #[test]
    fn empty_env_is_ignored() {
        let config = parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_MQTT_BROKER", "")]).unwrap();
        assert_eq!("b", config.mqtt_broker);
    }

    #[test]
    fn invalid_env_is_rejected() {
        let error = parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_MQTT_BROKR", "x")])
            .err()
            .unwrap();
        assert!(error.contains("LUNASENSE_MQTT_BROKR"), "{error}");

        let error = parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_UPDATE_PERIOD", "ten")])
            .err()
            .unwrap();
        assert!(error.contains("LUNASENSE_UPDATE_PERIOD"), "{error}");

        assert!(parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_HOMEASSISTANT", "yes")]).is_err());
        assert!(parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_CLIENT_ID", "pc")]).is_err());
        assert!(parse_env("mqtt-broker = 'b'\n", &[("LUNASENSE_UPDATE_PERIOD", "0")]).is_err());
        assert!(
            parse_env(
                "mqtt-broker = 'b'\n",
                &[("LUNASENSE_MQTT_BROKER_PORT", "70000")]
            )
            .is_err()
        );
    }

    #[test]
    fn tls_options() {
        let config = parse("mqtt-broker = 'b'\nmqtt-tls = true\n").unwrap();
        assert_eq!(8883, config.broker_port());

        let config =
            parse("mqtt-broker = 'b'\nmqtt-tls = true\nmqtt-broker-port = 1000\n").unwrap();
        assert_eq!(1000, config.broker_port());

        let config = parse_env(
            "mqtt-broker = 'b'\n",
            &[
                ("LUNASENSE_MQTT_TLS", "true"),
                ("LUNASENSE_MQTT_CA", "/ca.pem"),
                ("LUNASENSE_MQTT_CLIENT_CERT", "c.pem"),
                ("LUNASENSE_MQTT_CLIENT_KEY", "k.pem"),
            ],
        )
        .unwrap();
        assert_eq!(Some(PathBuf::from("/ca.pem")), config.mqtt_ca);

        // Certificates without TLS, or a certificate without its key.
        assert!(parse("mqtt-broker = 'b'\nmqtt-ca = 'ca.pem'\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nmqtt-tls = true\nmqtt-client-cert = 'c.pem'\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nmqtt-tls = true\nmqtt-client-key = 'k.pem'\n").is_err());
    }

    #[test]
    fn sensor_parameters() {
        let config = parse(
            r#"
                mqtt-broker = "b"
                [sensors.cpu]
                exclude = ["cpu_core*"]
                [sensors.netdev]
                include = ["netdev_eth0_*"]
                device_include = ["^eth0$"]
                max_values = 10
                [sensors.meminfo]
            "#,
        )
        .unwrap();

        let names: Vec<&String> = config.sensors.keys().collect();
        assert_eq!(vec!["cpu", "meminfo", "netdev"], names);
        assert_eq!(vec!["cpu_core*"], config.sensors["cpu"].exclude);
        let netdev = &config.sensors["netdev"];
        assert_eq!(vec!["netdev_eth0_*"], netdev.include);
        assert_eq!(Some(&Value::Integer(10)), netdev.settings.get("max_values"));
        assert!(!netdev.settings.contains_key("include"));
        assert_eq!(SensorConfig::default(), config.sensors["meminfo"]);

        for (text, error) in [
            ("[sensors.cpu]\ninclude = 'cpu_*'", "include"),
            ("[sensors.cpu]\nexclude = ['']", "empty pattern"),
            ("[sensors.cpu]\n'max-cores' = 1", "sensors.cpu.max-cores"),
            ("sensors = ['cpu']", "sensors"),
        ] {
            let message = parse(&format!("mqtt-broker = 'b'\n{text}\n"))
                .err()
                .unwrap_or_else(|| panic!("{text}"));
            assert!(message.contains(error), "{text}: {message}");
        }
    }

    #[test]
    fn sensor_parameters_from_env() {
        let config = parse_env(
            "mqtt-broker = 'b'\n[sensors.thermal_zone]\nmax_values = 5\n[sensors.cpu]\n",
            &[
                ("LUNASENSE_SENSOR_THERMAL_ZONE__MAX_VALUES", "20"),
                ("LUNASENSE_SENSOR_NETDEV__DEVICE_INCLUDE", r#"["^eth0$"]"#),
                ("LUNASENSE_SENSOR_NETDEV__EXCLUDE", r#"["*_drop"]"#),
                // Not TOML: a string.
                ("LUNASENSE_SENSOR_NTP__CHRONYC", "chronyc -n tracking"),
                // Applied after LUNASENSE_SENSORS, which drops cpu.
                ("LUNASENSE_SENSORS", "thermal_zone"),
            ],
        )
        .unwrap();

        let names: Vec<&String> = config.sensors.keys().collect();
        assert_eq!(vec!["netdev", "ntp", "thermal_zone"], names);
        assert_eq!(
            Some(&Value::Integer(20)),
            config.sensors["thermal_zone"].settings.get("max_values")
        );
        let netdev = &config.sensors["netdev"];
        assert_eq!(vec!["*_drop"], netdev.exclude);
        assert_eq!(
            Some(&Value::Array(vec![Value::String("^eth0$".into())])),
            netdev.settings.get("device_include")
        );
        assert_eq!(
            Some(&Value::String("chronyc -n tracking".into())),
            config.sensors["ntp"].settings.get("chronyc")
        );

        for name in [
            "LUNASENSE_SENSOR_NETDEV_MAX_VALUES",
            "LUNASENSE_SENSOR___X",
            "LUNASENSE_SENSOR_A__",
        ] {
            let error = parse_env("mqtt-broker = 'b'\n", &[(name, "1")])
                .err()
                .unwrap();
            assert!(error.contains(name), "{error}");
        }
    }

    #[test]
    fn sensors_for_try() {
        let sensors = sensors_from_env([
            (
                "LUNASENSE_SENSOR_CPU__MAX_CORES".to_string(),
                "4".to_string(),
            ),
            ("LUNASENSE_MQTT_BROKER".to_string(), "ignored".to_string()),
        ])
        .unwrap();
        assert_eq!(
            Some(&Value::Integer(4)),
            sensors["cpu"].settings.get("max_cores")
        );
    }

    /// Every field of Configuration must have an environment variable.
    #[test]
    fn keys_match_configuration_fields() {
        // serde lists all the known fields when an unknown one is found.
        let error = parse("not-a-key = 1\n").err().unwrap();
        let mut fields: Vec<&str> = error
            .split("expected one of ")
            .nth(1)
            .unwrap_or_else(|| panic!("{error}"))
            .split(", ")
            .map(|field| field.trim().trim_matches('`'))
            .map(|field| field.split('`').next().unwrap())
            .collect();
        let mut keys: Vec<&str> = KEYS.iter().map(|(key, _)| *key).collect();

        fields.sort();
        keys.sort();
        assert_eq!(fields, keys);
    }
}
