use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use serde::Deserialize;
use toml::{Table, Value};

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

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Configuration {
    /// The configuration file, None if it does not exist.
    #[serde(skip)]
    pub file: Option<PathBuf>,

    #[serde(default)]
    pub sensors: Vec<String>,
    /// Directory of the sensor scripts, relative paths start from the
    /// directory of the configuration file.
    #[serde(rename = "sensors-path", default = "default_sensors_path")]
    pub sensors_path: PathBuf,

    #[serde(rename = "update-period", default = "default_update_period")]
    pub update_period: u64,
    #[serde(default)]
    pub homeassistant: bool,
    #[serde(
        rename = "homeassistant-prefix",
        default = "default_homeassistant_prefix"
    )]
    pub homeassistant_prefix: String,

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
    #[serde(rename = "client-id", default = "default_client_id")]
    pub client_id: String,
    #[serde(default = "default_prefix")]
    pub prefix: String,

    #[serde(rename = "log-verbosity", default = "default_log_level")]
    pub log_verbosity: usize,
}

const fn default_update_period() -> u64 {
    10
}

const fn default_log_level() -> usize {
    2
}

/// The short hostname (before the first '.'), empty if it cannot be read:
/// rejected by the validation.
fn default_client_id() -> String {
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

/// Client id, sensor names, ids and classes are topic levels and Home
/// Assistant ids, which accept only these characters.
pub fn is_identifier(value: &str) -> bool {
    !value.is_empty()
        && value
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
}

/// A topic prefix: one or more levels separated by '/'.
fn check_topic_prefix(key: &str, value: &str) -> Result<(), String> {
    let error = |reason: &str| Err(format!("{key} '{value}' {reason}"));

    if value.is_empty() {
        return error("must not be empty");
    }
    if value.starts_with('$') {
        return error("must not start with '$', reserved for the broker topics");
    }
    if value.contains(['#', '+', '\0']) {
        return error("must not contain the wildcards '#' and '+'");
    }
    if value.split('/').any(str::is_empty) {
        return error("must not start with '/' or contain '//'");
    }
    Ok(())
}

fn default_homeassistant_prefix() -> String {
    String::from("homeassistant")
}

fn default_sensors_path() -> PathBuf {
    PathBuf::from("sensors")
}

fn default_prefix() -> String {
    String::from("lunasense")
}

/// Environment variable with the path of the configuration file.
pub const CONFIG_PATH_ENV: &str = "LUNASENSE_CONFIG";

const ENV_PREFIX: &str = "LUNASENSE_";

/// How the value of an environment variable is converted.
#[derive(Clone, Copy)]
enum Kind {
    /// Taken as is, so "12345" stays a string.
    String,
    /// Comma separated list.
    List,
    /// A non negative integer.
    Integer,
    /// true or false.
    Bool,
}

/// Every configuration key, each can be overridden by `LUNASENSE_<KEY>`.
const KEYS: &[(&str, Kind)] = &[
    ("sensors", Kind::List),
    ("sensors-path", Kind::String),
    ("update-period", Kind::Integer),
    ("homeassistant", Kind::Bool),
    ("homeassistant-prefix", Kind::String),
    ("mqtt-broker", Kind::String),
    ("mqtt-broker-port", Kind::Integer),
    ("mqtt-version", Kind::String),
    ("mqtt-tls", Kind::Bool),
    ("mqtt-ca", Kind::String),
    ("mqtt-client-cert", Kind::String),
    ("mqtt-client-key", Kind::String),
    ("mqtt-user", Kind::String),
    ("mqtt-password", Kind::String),
    ("client-id", Kind::String),
    ("prefix", Kind::String),
    ("log-verbosity", Kind::Integer),
];

/// `update-period` -> `LUNASENSE_UPDATE_PERIOD`
fn env_name(key: &str) -> String {
    format!("{ENV_PREFIX}{}", key.to_uppercase().replace('-', "_"))
}

fn env_value(name: &str, kind: Kind, value: &str) -> Result<Value, String> {
    match kind {
        Kind::String => Ok(Value::String(value.to_string())),
        Kind::List => Ok(Value::Array(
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
    for (name, value) in vars {
        if !name.starts_with(ENV_PREFIX) || name == CONFIG_PATH_ENV || value.is_empty() {
            continue;
        }

        let (key, kind) = KEYS
            .iter()
            .find(|(key, _)| env_name(key) == name)
            .ok_or_else(|| format!("unknown environment variable {name}"))?;

        config.insert(key.to_string(), env_value(&name, *kind, &value)?);
    }

    Ok(())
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
        let mut values: Table = text.parse().map_err(|e: toml::de::Error| e.to_string())?;

        apply_env(&mut values, env)?;

        let mut config: Configuration = Value::Table(values)
            .try_into()
            .map_err(|e: toml::de::Error| e.to_string())?;

        for prefix in [&mut config.prefix, &mut config.homeassistant_prefix] {
            *prefix = prefix.trim_end_matches('/').to_string();
        }

        if config.update_period == 0 {
            return Err(String::from("update-period must be greater than 0"));
        }
        if config.client_id.is_empty() {
            return Err(String::from(
                "client-id must not be empty (the hostname cannot be read)",
            ));
        }
        if !is_identifier(&config.client_id) {
            return Err(format!(
                "client-id '{}' must contain only letters, digits, '-' and '_': it is used in topics and Home Assistant ids",
                config.client_id
            ));
        }
        if let Some(name) = config.sensors.iter().find(|name| !is_identifier(name)) {
            return Err(format!(
                "sensor name '{name}' must contain only letters, digits, '-' and '_'"
            ));
        }
        check_topic_prefix("prefix", &config.prefix)?;
        check_topic_prefix("homeassistant-prefix", &config.homeassistant_prefix)?;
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
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(text: &str) -> Result<Configuration, String> {
        Configuration::parse(text, [])
    }

    fn parse_env(text: &str, env: &[(&str, &str)]) -> Result<Configuration, String> {
        Configuration::parse(
            text,
            env.iter().map(|(k, v)| (k.to_string(), v.to_string())),
        )
    }

    #[test]
    fn dashed_keys_are_read() {
        let config = parse(
            "mqtt-broker = 'b'\nupdate-period = 5\nclient-id = 'pc'\nmqtt-user = 'u'\nmqtt-password = 'p'\n",
        )
        .unwrap();

        assert_eq!(5, config.update_period);
        assert_eq!("pc", config.client_id);
        assert_eq!(Some("u".to_string()), config.mqtt_user);
        assert_eq!(1883, config.broker_port());
        assert_eq!("homeassistant", config.homeassistant_prefix);
        assert_eq!(MqttVersion::Auto, config.mqtt_version);

        let config = parse("mqtt-broker = 'b'\nhomeassistant-prefix = 'ha/'\n").unwrap();
        assert_eq!("ha", config.homeassistant_prefix);
    }

    #[test]
    fn hostname_is_the_default_client_id() {
        let config = parse("mqtt-broker = 'b'\n").unwrap();
        let hostname = std::fs::read_to_string("/proc/sys/kernel/hostname").unwrap();
        assert_eq!(hostname.trim().split('.').next().unwrap(), config.client_id);
    }

    #[test]
    fn identifiers() {
        for valid in ["pc", "my-pc_2", "PC"] {
            assert!(is_identifier(valid), "{valid}");
        }
        for invalid in ["", "my.pc", "my pc", "a/b", "a#", "a+", "../x", "ñ"] {
            assert!(!is_identifier(invalid), "{invalid}");
        }

        assert!(parse("mqtt-broker = 'b'\nclient-id = 'my-pc'\n").is_ok());
        let error = parse("mqtt-broker = 'b'\nclient-id = 'my.pc'\n")
            .err()
            .unwrap();
        assert!(error.contains("client-id 'my.pc'"), "{error}");

        assert!(parse("mqtt-broker = 'b'\nsensors = ['cpu_load']\n").is_ok());
        let error = parse("mqtt-broker = 'b'\nsensors = ['../../etc/x']\n")
            .err()
            .unwrap();
        assert!(error.contains("sensor name"), "{error}");
    }

    #[test]
    fn topic_prefixes() {
        let prefix = |value: &str| {
            parse(&format!("mqtt-broker = 'b'\nprefix = '{value}'\n")).map(|config| config.prefix)
        };

        assert_eq!(Ok("lunasense".to_string()), prefix("lunasense"));
        assert_eq!(Ok("home/lunasense".to_string()), prefix("home/lunasense/"));
        assert_eq!(Ok("my prefix".to_string()), prefix("my prefix"));
        for invalid in ["", "/lunasense", "a//b", "a/#", "a/+/b", "$SYS"] {
            assert!(prefix(invalid).is_err(), "{invalid}");
        }

        let error = parse("mqtt-broker = 'b'\nhomeassistant-prefix = '$x'\n")
            .err()
            .unwrap();
        assert!(error.contains("homeassistant-prefix"), "{error}");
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
        assert!(parse("mqtt-broker = 'b'\nhomeassistant-prefix = ''\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nprefix = 'a/#'\n").is_err());
        assert!(parse("mqtt-broker = 'b'\nupdate-period = '5'\n").is_err());
        assert!(parse("mqtt-broker: 'b'\n").is_err());
    }

    #[test]
    fn env_overrides_file() {
        let config = parse_env(
            "mqtt-broker = 'file'\nupdate-period = 5\nsensors = ['a']\n",
            &[
                ("LUNASENSE_MQTT_BROKER", "env"),
                ("LUNASENSE_UPDATE_PERIOD", "30"),
                ("LUNASENSE_SENSORS", "cpu_load, total_memory,"),
                ("LUNASENSE_HOMEASSISTANT", "true"),
                ("LUNASENSE_MQTT_USER", "u"),
                ("LUNASENSE_MQTT_PASSWORD", "12345"),
                ("LUNASENSE_CLIENT_ID", "007"),
                ("LUNASENSE_SENSORS_PATH", "/opt/lua"),
                ("LUNASENSE_CONFIG", "/ignored.toml"),
                ("HOME", "/root"),
            ],
        )
        .unwrap();

        assert_eq!("env", config.mqtt_broker);
        assert_eq!(30, config.update_period);
        assert_eq!(vec!["cpu_load", "total_memory"], config.sensors);
        assert!(config.homeassistant);
        assert_eq!(Some("12345".to_string()), config.mqtt_password);
        assert_eq!("007", config.client_id);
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
