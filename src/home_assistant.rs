//! Home Assistant MQTT discovery messages.
//! See https://www.home-assistant.io/integrations/mqtt/#mqtt-discovery

use std::time::Duration;

use serde::Serialize;

use crate::configuration::{Configuration, STATE_CLASS, STATE_ID, STATE_SENSOR};
use crate::message::Message;
use crate::sensor::Reading;
use crate::template::Template;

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

/// Seconds after which Home Assistant marks a value as unavailable: at least
/// three periods of the sensor, and a couple of missed updates.
pub fn expire_after(update_period: u64, period: Duration) -> u64 {
    DEFAULT_EXPIRE_AFTER
        .max(update_period.saturating_mul(3))
        .max(period.as_secs().saturating_mul(3))
}

/// Builds the discovery messages that register this machine on Home Assistant.
pub struct Discovery {
    /// Discovery topic: {component}, {sensor}, {class} and {id} to replace.
    topic: Template,
    /// Name of this machine.
    host: String,
    expire_after: u64,
}

/// "none" is only used in the topics, it is not a Home Assistant device
/// class.
fn device_class(class: &str) -> Option<&str> {
    match class {
        "none" => None,
        class => Some(class),
    }
}

impl Discovery {
    /// None if Home Assistant is not enabled.
    pub fn new(config: &Configuration) -> Option<Discovery> {
        Some(Discovery {
            topic: config.homeassistant.clone()?,
            host: config.host.clone(),
            // Values expire if at least a couple of updates are missed.
            expire_after: expire_after(config.update_period, Duration::ZERO),
        })
    }

    pub fn expire_after(&self, period: Duration) -> u64 {
        self.expire_after.max(period.as_secs().saturating_mul(3))
    }

    fn device(&self) -> DeviceDescriptor<'_> {
        DeviceDescriptor {
            name: &self.host,
            model: &self.host,
            identifiers: &self.host,
        }
    }

    fn message(
        &self,
        component: &str,
        sensor: &str,
        class: &str,
        id: &str,
        descriptor: &Descriptor,
    ) -> Message {
        Message {
            topic: self.topic.render(&[
                ("component", component),
                ("sensor", sensor),
                ("class", class),
                ("id", id),
            ]),
            value: serde_json::to_string(descriptor)
                .expect("Home Assistant descriptor is always serializable"),
            retain: false,
            expiry: None,
        }
    }

    /// Registers a value of `sensor` published on `state_topic` every
    /// `period`.
    pub fn sensor(
        &self,
        sensor: &str,
        reading: &Reading,
        state_topic: &str,
        period: Duration,
    ) -> Message {
        let descriptor = Descriptor {
            // Home Assistant puts the device name, the host, in front of it.
            name: reading.name.clone(),
            device_class: device_class(&reading.class),
            unit_of_measurement: reading.unit.as_deref(),
            state_class: reading.state_class.as_deref(),
            device: self.device(),
            expire_after: self.expire_after(period),
            state_topic,
            unique_id: format!("{}_{}", self.host, reading.id),
        };

        self.message("sensor", sensor, &reading.class, &reading.id, &descriptor)
    }

    /// Registers the ON/OFF connectivity state of this machine.
    pub fn connectivity(&self, state_topic: &str) -> Message {
        let descriptor = Descriptor {
            name: String::from("State"),
            device_class: Some("connectivity"),
            unit_of_measurement: None,
            state_class: None,
            device: self.device(),
            expire_after: self.expire_after,
            state_topic,
            unique_id: self.host.clone(),
        };

        self.message(
            "binary_sensor",
            STATE_SENSOR,
            STATE_CLASS,
            STATE_ID,
            &descriptor,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn discovery(template: &str) -> Discovery {
        Discovery {
            topic: Template::parse(
                "homeassistant",
                template,
                "pc",
                &["host", "component", "sensor", "class", "id"],
                &[],
            )
            .unwrap(),
            host: "pc".to_string(),
            expire_after: 60,
        }
    }

    const DEFAULT: &str = "homeassistant/{component}/{host}_{id}/config";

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
        let message = discovery(DEFAULT).sensor(
            "meminfo",
            &data("none", Some("GB")),
            "lunasense/pc/total_mem",
            TEN_SECONDS,
        );
        let json: serde_json::Value = serde_json::from_str(&message.value).unwrap();

        assert_eq!("homeassistant/sensor/pc_total_mem/config", message.topic);
        // Without the host: Home Assistant adds the device name.
        assert_eq!("Total memory", json["name"]);
        assert_eq!("pc", json["device"]["name"]);
        assert_eq!("GB", json["unit_of_measurement"]);
        assert_eq!("lunasense/pc/total_mem", json["state_topic"]);
        assert_eq!("pc_total_mem", json["unique_id"]);
        assert_eq!("pc", json["device"]["identifiers"]);
        assert!(json.get("device_class").is_none());
        assert_eq!(60, json["expire_after"]);
        assert_eq!("measurement", json["state_class"]);
    }

    #[test]
    fn expiration_follows_the_period() {
        let discovery = discovery(DEFAULT);
        let expire_after = |seconds| {
            let message =
                discovery.sensor("s", &data("none", None), "t", Duration::from_secs(seconds));
            serde_json::from_str::<serde_json::Value>(&message.value).unwrap()["expire_after"]
                .clone()
        };

        assert_eq!(60, expire_after(10));
        assert_eq!(60, expire_after(20));
        assert_eq!(900, expire_after(300));
    }

    #[test]
    fn device_class_and_unit_are_optional() {
        let message = discovery(DEFAULT).sensor("s", &data("temperature", None), "t", TEN_SECONDS);
        let json: serde_json::Value = serde_json::from_str(&message.value).unwrap();

        assert_eq!("temperature", json["device_class"]);
        assert!(json.get("unit_of_measurement").is_none());
    }

    #[test]
    fn topic_template() {
        assert_eq!(
            "homeassistant/binary_sensor/pc_state/config",
            discovery(DEFAULT).connectivity("t").topic
        );

        let discovery = discovery("ha/{component}/{host}/{sensor}-{class}-{id}/config");
        assert_eq!(
            "ha/sensor/pc/meminfo-none-total_mem/config",
            discovery
                .sensor("meminfo", &data("none", None), "t", TEN_SECONDS)
                .topic
        );
        assert_eq!(
            "ha/binary_sensor/pc/lunasense-connectivity-state/config",
            discovery.connectivity("t").topic
        );
    }
}
