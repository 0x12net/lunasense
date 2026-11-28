//! Lua sensors. Each sensor runs in its own thread, so that a script stuck
//! in a blocking call (a `df` on an unreachable NFS mount, ...) delays
//! neither the other sensors nor the MQTT connection.

use std::sync::mpsc;
use std::time::Duration;

use log::*;
use mlua::{HookTriggers, Lua, Table, VmState};
use tokio::sync::oneshot;
use tokio::sync::oneshot::error::TryRecvError;
use tokio::time::{Instant, timeout_at};

use crate::configuration::is_identifier;
use crate::message::Message;

/// Memory available to the Lua state of a sensor.
const MEMORY_LIMIT: usize = 32 * 1024 * 1024;
/// The time limit is checked every this many Lua instructions.
const HOOK_INSTRUCTIONS: u32 = 10_000;

/// Values filled by the Lua script in the `sensor` table.
#[derive(Default, Clone, Debug)]
pub struct SensorData {
    pub name: String,
    pub id: String,
    pub class: String,
    pub unit: Option<String>,
    /// Seconds between two runs, the update period if not set.
    pub period: Option<u64>,

    pub value: String,
}

/// Result of an update for a sensor.
#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// The sensor ran, its value is new.
    Updated,
    /// The sensor failed: nothing to publish.
    Failed,
    /// Not run, its period is not elapsed: the last data is kept.
    NotDue,
}

type Reply = oneshot::Sender<Result<SensorData, String>>;

/// The Lua state, owned by the thread of the sensor.
struct Script {
    lua: Lua,
    name: String,
    code: String,
    timeout: Duration,
}

impl Script {
    fn new(name: String, code: String, timeout: Duration) -> mlua::Result<Script> {
        let lua = Lua::new();
        lua.set_memory_limit(MEMORY_LIMIT)?;
        Ok(Script {
            lua,
            name,
            code,
            timeout,
        })
    }

    fn run(&self) -> mlua::Result<SensorData> {
        // Stops a script running Lua code for too long. A script waiting in
        // a C function is not stopped: the caller stops waiting for it.
        let deadline = std::time::Instant::now() + self.timeout;
        let timeout = self.timeout;
        self.lua.set_hook(
            HookTriggers::new().every_nth_instruction(HOOK_INSTRUCTIONS),
            move |_, _| {
                if std::time::Instant::now() > deadline {
                    Err(mlua::Error::RuntimeError(format!(
                        "stopped after {timeout:?}"
                    )))
                } else {
                    Ok(VmState::Continue)
                }
            },
        )?;

        // A fresh table on each run, so values from a previous run never leak.
        self.lua.globals().set("sensor", self.lua.create_table()?)?;
        self.lua.load(&self.code).set_name(&self.name).exec()?;

        let sensor: Table = self.lua.globals().get("sensor")?;
        let unit: Option<String> = sensor.get("unit")?;
        let period: Option<mlua::Value> = sensor.get("period")?;

        let data = SensorData {
            name: sensor.get("name")?,
            id: sensor.get("id")?,
            class: sensor.get("class")?,
            unit: unit.filter(|unit| !unit.is_empty()),
            period: period.map(parse_period).transpose()?,
            value: sensor.get("value")?,
        };

        // Both are topic levels and parts of Home Assistant ids.
        for (field, value) in [("id", &data.id), ("class", &data.class)] {
            if !is_identifier(value) {
                return Err(mlua::Error::RuntimeError(format!(
                    "invalid sensor.{field} '{value}': only letters, digits, '-' and '_' are allowed"
                )));
            }
        }

        Ok(data)
    }
}

/// `sensor.period`: a whole number of seconds, at least 1.
fn parse_period(value: mlua::Value) -> mlua::Result<u64> {
    let seconds = match value {
        mlua::Value::Integer(seconds) => Some(seconds),
        mlua::Value::Number(seconds) if seconds.fract() == 0.0 => Some(seconds as i64),
        _ => None,
    };

    match seconds.and_then(|seconds| u64::try_from(seconds).ok()) {
        Some(seconds) if seconds >= 1 => Ok(seconds),
        _ => Err(mlua::Error::RuntimeError(format!(
            "invalid sensor.period {value:?}: a whole number of seconds, at least 1, is expected"
        ))),
    }
}

pub struct Sensor {
    name: String,
    requests: mpsc::Sender<Reply>,
    /// Result of the run in progress.
    pending: Option<oneshot::Receiver<Result<SensorData, String>>>,
    /// A run was started by the last `start()`.
    started: bool,
    /// The previous run is still running.
    busy: bool,
    /// The thread of the sensor is gone.
    stopped: bool,
    /// Start of the run in progress or of the last one.
    run_start: Option<Instant>,
    /// Time of the next run, given by the period of the last successful one.
    next_run: Option<Instant>,
    /// Period of the last successful run.
    period: Duration,
    update_period: Duration,
    timeout: Duration,
    data: Option<SensorData>,
    failing: bool,
    prefix: String,
    client_id: String,
}

impl Sensor {
    /// Starts the thread of the sensor, `timeout` is the time given to each run.
    pub fn new(
        name: String,
        code: String,
        prefix: &str,
        client_id: &str,
        update_period: Duration,
        timeout: Duration,
    ) -> Result<Sensor, String> {
        let (requests, receiver) = mpsc::channel::<Reply>();
        let (ready, started) = mpsc::sync_channel(1);

        let script_name = name.clone();
        std::thread::Builder::new()
            .name(format!("sensor {name}"))
            .spawn(move || {
                let script = match Script::new(script_name, code, timeout) {
                    Ok(script) => script,
                    Err(error) => {
                        let _ = ready.send(Err(error.to_string()));
                        return;
                    }
                };
                let _ = ready.send(Ok(()));

                // Stops when the Sensor is dropped.
                for reply in receiver {
                    let _ = reply.send(script.run().map_err(|error| error.to_string()));
                }
            })
            .map_err(|error| format!("Cannot start sensor {name}: {error}"))?;

        started
            .recv()
            .map_err(|_| format!("Cannot start sensor {name}"))?
            .map_err(|error| format!("Cannot start sensor {name}: {error}"))?;

        Ok(Sensor {
            name,
            requests,
            pending: None,
            started: false,
            busy: false,
            stopped: false,
            run_start: None,
            next_run: None,
            period: update_period,
            update_period,
            timeout,
            data: None,
            failing: false,
            prefix: prefix.to_string(),
            client_id: client_id.to_string(),
        })
    }

    /// Starts a run at the update of time `now`, unless the period of the
    /// sensor is not elapsed or the previous run is still running.
    pub fn start(&mut self, now: Instant) {
        self.started = false;
        self.busy = false;

        // Half an update period of tolerance: the updates are not exactly
        // on time, a sensor must not wait one more update for some ms.
        if self
            .next_run
            .is_some_and(|next_run| now + self.update_period / 2 < next_run)
        {
            return;
        }

        if let Some(pending) = &mut self.pending {
            match pending.try_recv() {
                Err(TryRecvError::Empty) => {
                    self.busy = true;
                    return;
                }
                // A late result is stale: start a new run.
                _ => self.pending = None,
            }
        }

        let (reply, result) = oneshot::channel();
        if self.requests.send(reply).is_ok() {
            self.pending = Some(result);
            self.started = true;
            self.run_start = Some(now);
        } else {
            self.stopped = true;
        }
    }

    /// Period of the sensor, at least the update period.
    pub fn period(&self) -> Duration {
        self.period
    }

    /// Waits until `deadline` for the run started by `start()`. On failure
    /// the previous data is discarded, so nothing is published for this
    /// sensor until it works again.
    pub async fn finish(&mut self, deadline: Instant) -> Outcome {
        if self.stopped {
            return self.update(Err(String::from("the sensor thread stopped")));
        }
        if !self.started && !self.busy {
            return Outcome::NotDue;
        }

        let result = match (&mut self.pending, self.started) {
            (Some(pending), true) => match timeout_at(deadline, pending).await {
                Ok(Ok(result)) => {
                    self.pending = None;
                    result
                }
                Ok(Err(_)) => {
                    self.pending = None;
                    Err(String::from("the sensor thread stopped"))
                }
                Err(_) => Err(format!("no result after {:?}", self.timeout)),
            },
            (Some(_), false) => Err(String::from("still running since a previous update")),
            (None, _) => Err(String::from("the sensor thread stopped")),
        };

        let outcome = self.update(result);

        // A failed run is retried after the period of the last successful one.
        if let Some(run_start) = self.run_start {
            self.next_run = Some(run_start + self.period);
        }
        outcome
    }

    /// Errors are logged only when the sensor starts failing.
    fn update(&mut self, result: Result<SensorData, String>) -> Outcome {
        match result {
            Ok(data) => {
                if self.failing {
                    info!("Sensor {} works again", self.name);
                    self.failing = false;
                }
                self.period = data
                    .period
                    .map(Duration::from_secs)
                    .unwrap_or(self.update_period)
                    .max(self.update_period);
                self.data = Some(data);
                Outcome::Updated
            }
            Err(error) => {
                if self.failing {
                    debug!("Error in sensor {}: {error}", self.name);
                } else {
                    error!("Error in sensor {}: {error}", self.name);
                    self.failing = true;
                }
                self.data = None;
                Outcome::Failed
            }
        }
    }

    /// Data of the last successful run, None if the last run failed.
    pub fn data(&self) -> Option<&SensorData> {
        self.data.as_ref()
    }

    /// Topic where the sensor value is published.
    pub fn topic(&self) -> Option<String> {
        let data = self.data.as_ref()?;
        Some(format!(
            "{}/{}/{}/{}",
            self.prefix, self.client_id, data.class, data.id
        ))
    }

    pub fn get_message(&self) -> Option<Message> {
        Some(Message {
            topic: self.topic()?,
            value: self.data.as_ref()?.value.clone(),
            retain: false,
            expiry: None,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const VALID: &str = r#"
        sensor.value = "1"
        sensor.name = "n"
        sensor.id = "i"
        sensor.class = "None"
    "#;

    const UPDATE_PERIOD: Duration = Duration::from_secs(10);

    fn sensor(code: &str, timeout: Duration) -> Sensor {
        Sensor::new(
            "test".into(),
            code.into(),
            "prefix",
            "id",
            UPDATE_PERIOD,
            timeout,
        )
        .unwrap()
    }

    /// An update time at which the sensor is due.
    fn due(sensor: &Sensor) -> Instant {
        sensor.next_run.unwrap_or_else(Instant::now)
    }

    async fn run(sensor: &mut Sensor) -> Outcome {
        sensor.start(due(sensor));
        sensor.finish(Instant::now() + sensor.timeout).await
    }

    #[tokio::test]
    async fn lua_sensor() {
        let mut sensor = sensor(
            r#"
                sensor.value = "test"
                sensor.name = "Total memory"
                sensor.id = "total_mem"
                sensor.unit = "GB"
                sensor.class = "None"
            "#,
            Duration::from_secs(5),
        );

        assert_eq!(Outcome::Updated, run(&mut sensor).await);

        let message = sensor.get_message().unwrap();
        assert_eq!("prefix/id/None/total_mem", message.topic);
        assert_eq!("test", message.value);
        assert_eq!(Some("GB"), sensor.data().unwrap().unit.as_deref());
    }

    #[tokio::test]
    async fn failing_sensor_publishes_nothing() {
        let code = format!("runs = (runs or 0) + 1\nif runs > 1 then error('boom') end\n{VALID}");
        let mut sensor = sensor(&code, Duration::from_secs(5));

        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert!(sensor.get_message().is_some());

        assert_eq!(Outcome::Failed, run(&mut sensor).await);
        assert!(sensor.get_message().is_none());
        assert!(sensor.data().is_none());
    }

    #[tokio::test]
    async fn invalid_id_and_class_are_rejected() {
        for (field, value) in [
            ("id", "a/b"),
            ("id", "a b"),
            ("class", "a/b"),
            ("class", "#"),
        ] {
            let code = format!("{VALID}\nsensor.{field} = '{value}'");
            let mut sensor = sensor(&code, Duration::from_secs(5));
            assert_eq!(Outcome::Failed, run(&mut sensor).await, "{field} = {value}");
        }
    }

    #[tokio::test]
    async fn endless_lua_code_is_stopped() {
        let code = format!("{VALID}\nwhile true do end");
        let mut sensor = sensor(&code, Duration::from_millis(200));

        let start = Instant::now();
        assert_eq!(Outcome::Failed, run(&mut sensor).await);
        assert!(start.elapsed() < Duration::from_secs(2));

        // The thread is free again: the next run is started.
        sensor.start(due(&sensor));
        assert!(sensor.started);
    }

    #[tokio::test]
    async fn memory_is_limited() {
        let code = format!(
            "{VALID}\nruns = (runs or 0) + 1\nif runs == 1 then local big = string.rep('x', 64 * 1024 * 1024) end"
        );
        let mut sensor = sensor(&code, Duration::from_secs(5));
        assert_eq!(Outcome::Failed, run(&mut sensor).await);

        // The Lua state still works after the memory error.
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
    }

    #[tokio::test]
    async fn blocked_sensor_is_skipped_until_it_returns() {
        // A C call is not interrupted by the time limit.
        let code = format!("{VALID}\nlocal p = io.popen('sleep 1') p:read('a') p:close()");
        let mut sensor = sensor(&code, Duration::from_millis(200));

        let start = Instant::now();
        assert_eq!(Outcome::Failed, run(&mut sensor).await);
        assert!(start.elapsed() < Duration::from_millis(800));

        // Still running: no new run.
        sensor.start(due(&sensor));
        assert!(!sensor.started);
        assert_eq!(Outcome::Failed, sensor.finish(Instant::now()).await);

        // Once the call returned, the sensor runs again.
        tokio::time::sleep(Duration::from_millis(1200)).await;
        sensor.start(due(&sensor));
        assert!(sensor.started);
    }

    async fn period(value: &str) -> (Outcome, Duration) {
        let mut sensor = sensor(
            &format!("{VALID}\nsensor.period = {value}"),
            Duration::from_secs(5),
        );
        (run(&mut sensor).await, sensor.period())
    }

    #[tokio::test]
    async fn periods() {
        assert_eq!(
            (Outcome::Updated, Duration::from_secs(30)),
            period("30").await
        );
        assert_eq!(
            (Outcome::Updated, Duration::from_secs(30)),
            period("30.0").await
        );
        // Less than the update period: the update period.
        assert_eq!((Outcome::Updated, UPDATE_PERIOD), period("1").await);
        for invalid in ["0", "-5", "2.5", "'10'", "true"] {
            assert_eq!(Outcome::Failed, period(invalid).await.0, "{invalid}");
        }

        // Without period: the update period.
        let mut sensor = sensor(VALID, Duration::from_secs(5));
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(UPDATE_PERIOD, sensor.period());
    }

    #[tokio::test]
    async fn sensor_runs_at_its_period() {
        let code = format!(
            "{VALID}\nruns = (runs or 0) + 1\nsensor.value = tostring(runs)\nsensor.period = 30"
        );
        let mut sensor = sensor(&code, Duration::from_secs(5));
        let deadline = || Instant::now() + Duration::from_secs(5);
        let t0 = Instant::now();

        sensor.start(t0);
        assert_eq!(Outcome::Updated, sensor.finish(deadline()).await);
        assert_eq!("1", sensor.get_message().unwrap().value);

        // Updates every 10s: not due before 30s, the data is kept.
        for elapsed in [10, 20] {
            sensor.start(t0 + Duration::from_secs(elapsed));
            assert_eq!(
                Outcome::NotDue,
                sensor.finish(deadline()).await,
                "{elapsed}s"
            );
            assert_eq!("1", sensor.get_message().unwrap().value);
        }

        // An update slightly early still runs it.
        sensor.start(t0 + Duration::from_millis(29_900));
        assert_eq!(Outcome::Updated, sensor.finish(deadline()).await);
        assert_eq!("2", sensor.get_message().unwrap().value);
    }
}
