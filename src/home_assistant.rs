//! Home Assistant MQTT discovery messages.
//! See https://www.home-assistant.io/integrations/mqtt/#mqtt-discovery

use std::time::Duration;

use serde::Serialize;

use crate::configuration::Configuration;
use crate::message::Message;
use crate::sensor::Reading;

/// Minimum time after which Home Assistant marks values as unavailable.
pub const DEFAULT_EXPIRE_AFTER: u64 = 60;

#[derive(Serialize)]
struct DeviceDescriptor<'a> {
    name: &'a str,
    model: &'a str,
    identifiers: &'a str,
}

#[derive(Serialize)]
struct Descriptor<'a> {
    name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    device_class: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    unit_of_measurement: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    state_class: Option<&'a str>,
    device: DeviceDescriptor<'a>,
    expire_after: u64,
    state_topic: &'a str,
    unique_id: String,
}

/// Builds the discovery messages that register this machine on Home Assistant.
pub struct Discovery {
    prefix: String,
    client_id: String,
    expire_after: u64,
}

/// Classes that are only used to build the topic and are not
/// valid Home Assistant device classes.
fn device_class(class: &str) -> Option<&str> {
    match class {
        "" | "None" | "none" => None,
        class => Some(class),
    }
}

impl Discovery {
    pub fn new(config: &Configuration) -> Discovery {
        Discovery {
            prefix: config.homeassistant_prefix.clone(),
            client_id: config.client_id.clone(),
            // Values expire if at least a couple of updates are missed.
            expire_after: DEFAULT_EXPIRE_AFTER.max(config.update_period.saturating_mul(3)),
        }
    }

    /// Seconds after which Home Assistant marks a value as unavailable:
    /// at least three periods of the sensor.
    pub fn expire_after(&self, period: Duration) -> u64 {
        self.expire_after.max(period.as_secs().saturating_mul(3))
    }

    fn device(&self) -> DeviceDescriptor<'_> {
        DeviceDescriptor {
            name: &self.client_id,
            model: &self.client_id,
            identifiers: &self.client_id,
        }
    }

    fn message(&self, component: &str, object_id: &str, descriptor: &Descriptor) -> Message {
        Message {
            topic: format!("{}/{component}/{object_id}/config", self.prefix),
            value: serde_json::to_string(descriptor)
                .expect("Home Assistant descriptor is always serializable"),
            retain: false,
            expiry: None,
        }
    }

    /// Registers a sensor whose values are published on `state_topic`
    /// every `period`.
    pub fn sensor(&self, reading: &Reading, state_topic: &str, period: Duration) -> Message {
        let unique_id = format!("{}_{}", self.client_id, reading.id);

        let descriptor = Descriptor {
            name: format!("{} {}", self.client_id, reading.name),
            device_class: device_class(&reading.class),
            unit_of_measurement: reading.unit.as_deref(),
            state_class: reading.state_class.as_deref(),
            device: self.device(),
            expire_after: self.expire_after(period),
            state_topic,
            unique_id: unique_id.clone(),
        };

        self.message("sensor", &unique_id, &descriptor)
    }

    /// Registers the ON/OFF connectivity state of this machine.
    pub fn connectivity(&self, state_topic: &str) -> Message {
        let descriptor = Descriptor {
            name: format!("{} State", self.client_id),
            device_class: Some("connectivity"),
            unit_of_measurement: None,
            state_class: None,
            device: self.device(),
            expire_after: self.expire_after,
            state_topic,
            unique_id: self.client_id.clone(),
        };

        self.message(
            "binary_sensor",
            &format!("{}_state", self.client_id),
            &descriptor,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn discovery(prefix: &str) -> Discovery {
        Discovery {
            prefix: prefix.to_string(),
            client_id: "pc".to_string(),
            expire_after: 60,
        }
    }

    fn data(class: &str, unit: Option<&str>) -> Reading {
        Reading {
            name: "Total memory".to_string(),
            id: "total_mem".to_string(),
            class: class.to_string(),
            unit: unit.map(str::to_string),
            state_class: Some("measurement".to_string()),
            value: "1".to_string(),
        }
    }

    const TEN_SECONDS: Duration = Duration::from_secs(10);

    #[test]
    fn sensor_descriptor() {
        let message = discovery("homeassistant").sensor(
            &data("None", Some("GB")),
            "lunasense/pc/None/total_mem",
            TEN_SECONDS,
        );
        let json: serde_json::Value = serde_json::from_str(&message.value).unwrap();

        assert_eq!("homeassistant/sensor/pc_total_mem/config", message.topic);
        assert_eq!("pc Total memory", json["name"]);
        assert_eq!("GB", json["unit_of_measurement"]);
        assert_eq!("lunasense/pc/None/total_mem", json["state_topic"]);
        assert_eq!("pc_total_mem", json["unique_id"]);
        assert_eq!("pc", json["device"]["identifiers"]);
        assert!(json.get("device_class").is_none());
        assert_eq!(60, json["expire_after"]);
        assert_eq!("measurement", json["state_class"]);
    }

    #[test]
    fn expiration_follows_the_period() {
        let discovery = discovery("homeassistant");
        let expire_after = |seconds| {
            let message = discovery.sensor(&data("None", None), "t", Duration::from_secs(seconds));
            serde_json::from_str::<serde_json::Value>(&message.value).unwrap()["expire_after"]
                .clone()
        };

        assert_eq!(60, expire_after(10));
        assert_eq!(60, expire_after(20));
        assert_eq!(900, expire_after(300));
    }

    #[test]
    fn device_class_and_unit_are_optional() {
        let message =
            discovery("homeassistant").sensor(&data("temperature", None), "t", TEN_SECONDS);
        let json: serde_json::Value = serde_json::from_str(&message.value).unwrap();

        assert_eq!("temperature", json["device_class"]);
        assert!(json.get("unit_of_measurement").is_none());
    }

    #[test]
    fn custom_prefix() {
        let discovery = discovery("ha");

        assert_eq!(
            "ha/sensor/pc_total_mem/config",
            discovery
                .sensor(&data("None", None), "t", TEN_SECONDS)
                .topic
        );
        assert_eq!(
            "ha/binary_sensor/pc_state/config",
            discovery.connectivity("t").topic
        );
    }
}
