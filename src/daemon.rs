use std::collections::{HashMap, HashSet};
use std::sync::atomic::Ordering;
use std::time::Duration;

use log::*;
use tokio::signal::unix::{SignalKind, signal};
use tokio::time::{MissedTickBehavior, interval};

use crate::configuration::{Configuration, STATE_CLASS, STATE_ID, STATE_SENSOR};
use crate::home_assistant::{self, DEFAULT_EXPIRE_AFTER, Discovery};
use crate::message::Message;
use crate::mqtt;
use crate::permissions;
use crate::sensor::{MAX_READINGS, Outcome, Sensor};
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
    /// None without Home Assistant.
    discovery: Option<Discovery>,
    /// Topic of the ON/OFF state of the machine.
    state_topic: String,
    /// Messages are dropped because the MQTT queue is full.
    dropping: bool,
    /// The sensor publishing each id.
    owners: HashMap<String, String>,
    /// (sensor, id) of the duplicate ids already warned.
    warned_duplicates: HashSet<(String, String)>,
    /// Ids registered on Home Assistant.
    registered: HashSet<String>,
}

impl Daemon {
    pub fn new(config: Configuration) -> Result<Daemon, String> {
        info!("Daemon for {} starting", config.host);

        let tls = if config.mqtt_tls {
            Some(tls::client_config(&config)?)
        } else {
            None
        };

        let mqtt_options = mqtt::Options {
            host: config.mqtt_broker.clone(),
            port: config.broker_port(),
            // Unique on the broker as long as the hostnames are.
            client_id: format!("lunasense-{}", config.host),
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

        for (name, sensor_config) in &config.sensors {
            let path = config.sensors_path.join(format!("{name}.lua"));
            info!("Loading sensor {name} from {}", path.display());
            permissions::check_script(&path)?;

            let script = std::fs::read_to_string(&path)
                .map_err(|error| format!("Cannot load sensor {}: {error}", path.display()))?;

            sensors.push(Sensor::new(
                name.clone(),
                script,
                sensor_config,
                &config.topic,
                Duration::from_secs(config.update_period),
                sensor_timeout(&config),
            )?);
        }

        Ok(Daemon {
            discovery: Discovery::new(&config),
            state_topic: state_topic(&config),
            config,
            mqtt_options: Some(mqtt_options),
            sensors,
            dropping: false,
            owners: HashMap::new(),
            warned_duplicates: HashSet::new(),
            registered: HashSet::new(),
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

        // Room for whole cycles of messages: a sensor can have up to
        // MAX_READINGS values, each with its Home Assistant registration.
        // The queue only allocates what it holds.
        let capacity = (self.sensors.len() * 2 * MAX_READINGS).clamp(1024, 100_000);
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

            let register = self.discovery.is_some() && cycles_counter == 0;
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

        if let (true, Some(discovery)) = (register, &self.discovery) {
            messages.push(discovery.connectivity(&self.state_topic));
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

            // Two sensors publishing the same id would overwrite each other:
            // an id belongs to the first sensor publishing it.
            let mut owned = Vec::new();
            for reading in sensor.readings() {
                // With a topic template without {sensor} and {class}.
                if sensor.topic(reading) == self.state_topic {
                    if self
                        .warned_duplicates
                        .insert((sensor.name().to_string(), reading.id.clone()))
                    {
                        warn!(
                            "Sensor {} publishes the id '{}' on the topic of the state of the machine, this value is skipped",
                            sensor.name(),
                            reading.id
                        );
                    }
                    continue;
                }
                let owner = self
                    .owners
                    .entry(reading.id.clone())
                    .or_insert_with(|| sensor.name().to_string());
                if owner == sensor.name() {
                    owned.push(reading);
                } else if self
                    .warned_duplicates
                    .insert((sensor.name().to_string(), reading.id.clone()))
                {
                    warn!(
                        "Sensor {} publishes the id '{}' of sensor {owner}, this value is skipped",
                        sensor.name(),
                        reading.id
                    );
                }
            }
            let readings = owned.into_iter();

            // All the values are registered again periodically, a sensor not
            // due this time with its last values. A new value (a rate after
            // its first run, a new device) is registered right away.
            if let Some(discovery) = &self.discovery {
                for reading in readings.clone() {
                    if register || !self.registered.contains(&reading.id) {
                        let topic = sensor.topic(reading);
                        messages.push(discovery.sensor(
                            sensor.name(),
                            reading,
                            &topic,
                            sensor.period(),
                        ));
                        self.registered.insert(reading.id.clone());
                    }
                }
            }

            // Only new values: an old one would look fresh.
            if outcome == Outcome::Updated {
                // Values older than their Home Assistant expiration are useless.
                let expiry = u32::try_from(home_assistant::expire_after(
                    self.config.update_period,
                    sensor.period(),
                ))
                .ok();
                // A sensor running less often than the updates is retained:
                // a restarted subscriber gets its value without waiting for
                // the next run. With MQTT 5 the broker drops it once expired.
                let retain = sensor.period() > Duration::from_secs(self.config.update_period);
                for reading in readings {
                    messages.push(Message {
                        topic: sensor.topic(reading),
                        value: reading.value.clone(),
                        retain,
                        expiry,
                    });
                }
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
            topic: self.state_topic.clone(),
            value: String::from(if state { "ON" } else { "OFF" }),
            retain: true,
            expiry: None,
        }
    }
}

/// The topic of a value of the sensor "lunasense", class "connectivity",
/// id "state".
fn state_topic(config: &Configuration) -> String {
    config.topic.render(&[
        ("sensor", STATE_SENSOR),
        ("class", STATE_CLASS),
        ("id", STATE_ID),
    ])
}
