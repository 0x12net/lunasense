use std::sync::atomic::Ordering;
use std::time::Duration;

use log::*;
use tokio::signal::unix::{SignalKind, signal};
use tokio::time::{MissedTickBehavior, interval};

use crate::configuration::Configuration;
use crate::home_assistant::{DEFAULT_EXPIRE_AFTER, Discovery};
use crate::message::Message;
use crate::mqtt;
use crate::permissions;
use crate::sensor::{Outcome, Sensor};
use crate::tls;

const SHUTDOWN_TIMEOUT: Duration = Duration::from_secs(3);
/// Time given to the sensors on each update, at most the update period so
/// that a broken sensor does not delay the others.
const SENSOR_TIMEOUT: Duration = Duration::from_secs(5);

fn sensor_timeout(config: &Configuration) -> Duration {
    SENSOR_TIMEOUT.min(Duration::from_secs(config.update_period))
}
/// Seconds without packets before the broker considers the connection lost.
const KEEP_ALIVE: u16 = 30;
/// MQTT 5: seconds the broker waits for a reconnection before publishing OFF.
const WILL_DELAY: u32 = 10;

pub struct Daemon {
    config: Configuration,
    mqtt_options: Option<mqtt::Options>,
    sensors: Vec<Sensor>,
    discovery: Discovery,
    /// Messages are dropped because the MQTT queue is full.
    dropping: bool,
}

impl Daemon {
    pub fn new(config: Configuration) -> Result<Daemon, String> {
        info!("Daemon for {} starting", config.client_id);

        let tls = if config.mqtt_tls {
            Some(tls::client_config(&config)?)
        } else {
            None
        };

        let mqtt_options = mqtt::Options {
            host: config.mqtt_broker.clone(),
            port: config.broker_port(),
            client_id: config.client_id.clone(),
            username: config.mqtt_user.clone(),
            password: config.mqtt_password.clone(),
            // The broker publishes OFF by itself if the connection is lost.
            will: Message {
                topic: state_topic(&config),
                value: String::from("OFF"),
                retain: true,
                expiry: None,
            },
            will_delay: WILL_DELAY,
            version: config.mqtt_version,
            tls,
            keep_alive: KEEP_ALIVE,
        };

        let mut sensors = Vec::with_capacity(config.sensors.len());

        for name in &config.sensors {
            let path = config.sensors_path.join(format!("{name}.lua"));
            info!("Loading sensor {name} from {}", path.display());
            permissions::check_script(&path)?;

            let script = std::fs::read_to_string(&path)
                .map_err(|error| format!("Cannot load sensor {}: {error}", path.display()))?;

            sensors.push(Sensor::new(
                name.clone(),
                script,
                &config.prefix,
                &config.client_id,
                Duration::from_secs(config.update_period),
                sensor_timeout(&config),
            )?);
        }

        Ok(Daemon {
            discovery: Discovery::new(&config),
            config,
            mqtt_options: Some(mqtt_options),
            sensors,
            dropping: false,
        })
    }

    /// Sensors are registered on Home Assistant every `register_every` cycles.
    fn register_every(&self) -> u64 {
        (DEFAULT_EXPIRE_AFTER / self.config.update_period).max(1)
    }

    pub async fn run(&mut self) -> Result<(), String> {
        let mut sigterm = signal(SignalKind::terminate()).map_err(|e| e.to_string())?;
        let mut sigint = signal(SignalKind::interrupt()).map_err(|e| e.to_string())?;

        info!(
            "Connecting to MQTT broker {}:{}",
            self.config.mqtt_broker,
            self.config.broker_port()
        );

        // Room for a whole cycle of messages.
        let capacity = (self.sensors.len() * 2 + 4).max(10);
        let options = self
            .mqtt_options
            .take()
            .ok_or_else(|| String::from("The daemon can run only once"))?;
        let (client, connection) = mqtt::start(options, capacity);
        let state = client.state.clone();

        let register_every = self.register_every();
        let mut cycles_counter: u64 = 0;

        let mut ticker = interval(Duration::from_secs(self.config.update_period));
        ticker.set_missed_tick_behavior(MissedTickBehavior::Delay);

        loop {
            tokio::select! {
                _ = ticker.tick() => {}
                // Publish right away on (re)connection instead of waiting a whole period.
                _ = state.connected_notify.notified() => ticker.reset(),
                _ = sigterm.recv() => break,
                _ = sigint.recv() => break,
            }

            // Do not queue stale data while the broker is unreachable.
            if !state.online.load(Ordering::Relaxed) {
                continue;
            }

            // Register again as soon as the connection is (re)established.
            if state.connected.swap(false, Ordering::Relaxed) {
                cycles_counter = 0;
            }

            let register = self.config.homeassistant && cycles_counter == 0;
            self.publish_cycle(&client, register).await;

            cycles_counter = (cycles_counter + 1) % register_every;
        }

        info!("Shutting down");

        if !state.online.load(Ordering::Relaxed) {
            // Nothing can be delivered, the broker publishes OFF via last will.
            connection.abort();
            return Ok(());
        }

        if !client.try_publish(self.state_message(false)) {
            // A normal disconnection would discard the will: the connection
            // is dropped instead, so that the broker publishes OFF.
            warn!("The MQTT queue is full, the broker publishes OFF as last will");
            connection.abort();
            return Ok(());
        }
        client.disconnect();
        mqtt::stop(connection, SHUTDOWN_TIMEOUT).await;

        Ok(())
    }

    async fn publish_cycle(&mut self, client: &mqtt::Client, register: bool) {
        let mut messages = vec![self.state_message(true)];

        if register {
            messages.push(self.discovery.connectivity(&state_topic(&self.config)));
        }

        // The sensors whose period is elapsed run in parallel, each in its
        // own thread.
        let now = tokio::time::Instant::now();
        for sensor in &mut self.sensors {
            sensor.start(now);
        }
        let deadline = now + sensor_timeout(&self.config);

        for sensor in &mut self.sensors {
            let outcome = sensor.finish(deadline).await;
            if outcome == Outcome::Failed {
                continue;
            }

            // A sensor not due this time is registered with its last data.
            if register {
                if let (Some(data), Some(topic)) = (sensor.data(), sensor.topic()) {
                    messages.push(self.discovery.sensor(data, &topic, sensor.period()));
                }
            }

            // Only new values: an old one would look fresh.
            if outcome == Outcome::Updated {
                let expire_after = self.discovery.expire_after(sensor.period());
                // Values older than their Home Assistant expiration are useless.
                messages.extend(sensor.get_message().map(|message| Message {
                    expiry: u32::try_from(expire_after).ok(),
                    ..message
                }));
            }
        }

        let total = messages.len();
        let dropped = messages
            .into_iter()
            .map(|message| client.try_publish(message))
            .filter(|published| !published)
            .count();

        // Logged once per episode: a stuck broker would flood the log.
        match (dropped > 0, self.dropping) {
            (true, false) => warn!(
                "The MQTT queue is full, the broker does not accept the messages: they are dropped until it does ({dropped} of {total})"
            ),
            (true, true) => debug!("{dropped} of {total} MQTT messages dropped"),
            (false, true) => info!("The MQTT queue accepts the messages again"),
            (false, false) => {}
        }
        self.dropping = dropped > 0;
    }

    fn state_message(&self, state: bool) -> Message {
        Message {
            topic: state_topic(&self.config),
            value: String::from(if state { "ON" } else { "OFF" }),
            retain: true,
            expiry: None,
        }
    }
}

fn state_topic(config: &Configuration) -> String {
    format!("{}/{}/state", config.prefix, config.client_id)
}
