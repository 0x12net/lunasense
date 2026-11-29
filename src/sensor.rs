//! Lua sensors. Each sensor runs in its own thread, so that a script stuck
//! in a blocking call (a `df` on an unreachable NFS mount, ...) delays
//! neither the other sensors nor the MQTT connection.

use std::sync::mpsc;
use std::time::Duration;

use log::*;
use mlua::{Function, HookTriggers, Lua, Table, Value, VmState};
use tokio::sync::oneshot;
use tokio::sync::oneshot::error::TryRecvError;
use tokio::time::{Instant, timeout_at};

use crate::configuration::{SensorConfig, is_identifier};
use crate::template::Template;

/// Memory available to the Lua state of a sensor.
const MEMORY_LIMIT: usize = 32 * 1024 * 1024;
/// The time limit is checked every this many Lua instructions.
const HOOK_INSTRUCTIONS: u32 = 10_000;
/// Values a script may return in `sensor.values`.
pub const MAX_READINGS: usize = 1000;

/// Helpers given to every script as the `lunasense` table, see the README.
const PRELUDE: &str = include_str!("prelude.lua");

/// One value of a sensor: a topic and a Home Assistant entity.
#[derive(Default, Clone, Debug, PartialEq)]
pub struct Reading {
    pub name: String,
    pub id: String,
    pub class: String,
    pub unit: Option<String>,
    /// Home Assistant state class: measurement, total or total_increasing.
    pub state_class: Option<String>,

    pub value: String,
}

/// What a run of a script returns.
#[derive(Default, Clone, Debug)]
pub struct Output {
    pub readings: Vec<Reading>,
    /// Seconds between two runs, the update period if not set.
    pub period: Option<u64>,
    /// Values over MAX_READINGS, not published.
    pub dropped: usize,
}

/// Result of an update for a sensor.
#[derive(Debug, PartialEq)]
pub enum Outcome {
    /// The sensor ran, its values are new.
    Updated,
    /// The sensor failed: nothing to publish.
    Failed,
    /// Not run, its period is not elapsed: the last values are kept.
    NotDue,
}

type Reply = oneshot::Sender<Result<Output, String>>;

fn error(message: String) -> mlua::Error {
    mlua::Error::RuntimeError(message)
}

/// The Lua state, owned by the thread of the sensor.
struct Script {
    lua: Lua,
    name: String,
    code: String,
    timeout: Duration,
    /// Run after each run of the script: forgets the counters of the
    /// devices that are gone, reports the unknown settings.
    end_run: Function,
    /// Patterns of the ids published (all if empty) and not published.
    include: Vec<String>,
    exclude: Vec<String>,
}

impl Script {
    fn new(
        name: String,
        code: String,
        timeout: Duration,
        config: SensorConfig,
    ) -> mlua::Result<Script> {
        let lua = Lua::new();
        lua.set_memory_limit(MEMORY_LIMIT)?;

        let lunasense = lua.create_table()?;
        // Lua has no way to list a directory.
        lunasense.set(
            "list",
            lua.create_function(|_, path: String| {
                let mut names: Vec<String> = std::fs::read_dir(&path)
                    .map(|entries| {
                        entries
                            .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
                            .collect()
                    })
                    .unwrap_or_default();
                names.sort();
                Ok(names)
            })?,
        )?;
        // Monotonic clock in seconds, for the rates.
        let start = std::time::Instant::now();
        lunasense.set(
            "time",
            lua.create_function(move |_, ()| Ok(start.elapsed().as_secs_f64()))?,
        )?;
        lua.globals().set("lunasense", lunasense)?;
        let settings = lua_value(&lua, &toml::Value::Table(config.settings))?;
        let end_run: Function = lua.load(PRELUDE).set_name("prelude").call(settings)?;

        Ok(Script {
            lua,
            name,
            code,
            timeout,
            end_run,
            include: config.include,
            exclude: config.exclude,
        })
    }

    /// The value `id` is published: the patterns of the configuration.
    fn selected(&self, id: &str) -> bool {
        (self.include.is_empty() || self.include.iter().any(|pattern| glob(pattern, id)))
            && !self.exclude.iter().any(|pattern| glob(pattern, id))
    }

    fn run(&self) -> mlua::Result<Output> {
        // Stops a script running Lua code for too long. A script waiting in
        // a C function is not stopped: the caller stops waiting for it.
        let deadline = std::time::Instant::now() + self.timeout;
        let timeout = self.timeout;
        self.lua.set_hook(
            HookTriggers::new().every_nth_instruction(HOOK_INSTRUCTIONS),
            move |_, _| {
                if std::time::Instant::now() > deadline {
                    Err(error(format!("stopped after {timeout:?}")))
                } else {
                    Ok(VmState::Continue)
                }
            },
        )?;

        // A fresh table on each run, so values from a previous run never leak.
        let sensor = self.lua.create_table()?;
        sensor.set("values", self.lua.create_table()?)?;
        self.lua.globals().set("sensor", sensor)?;
        let result = self.lua.load(&self.code).set_name(&self.name).exec();
        // Also after a failed run, without the time limit of the script.
        self.lua.remove_hook();
        let unknown: Option<String> = self.end_run.call(result.is_ok())?;
        result?;
        if let Some(unknown) = unknown {
            return Err(error(unknown));
        }

        let sensor: Table = self.lua.globals().get("sensor")?;
        let period: Option<Value> = sensor.get("period")?;
        let values: Table = sensor
            .get::<Option<Table>>("values")?
            .ok_or_else(|| error(String::from("sensor.values must be a table")))?;

        let mut readings = match sensor.get::<Value>("value")? {
            Value::Nil => readings(&values)?,
            // One value set directly in the sensor table.
            _ if values.raw_len() > 0 => {
                return Err(error(String::from(
                    "set either sensor.value or sensor.values, not both",
                )));
            }
            _ => reading(&sensor, "sensor")?.into_iter().collect(),
        };

        // The first values are kept: losing all of them for a few more on a
        // big machine (disks, interfaces, mounts) would be worse.
        readings.retain(|reading| self.selected(&reading.id));
        let dropped = readings.len().saturating_sub(MAX_READINGS);
        readings.truncate(MAX_READINGS);

        Ok(Output {
            readings,
            period: period.map(parse_period).transpose()?,
            dropped,
        })
    }
}

/// The entries of `sensor.values`, without those whose value is nil.
fn readings(values: &Table) -> mlua::Result<Vec<Reading>> {
    let len = values.raw_len();
    let mut readings = Vec::with_capacity(len);
    let mut ids = std::collections::HashSet::new();
    for i in 1..=len {
        let entry: Table = values
            .raw_get::<Option<Table>>(i)?
            .ok_or_else(|| error(format!("sensor.values[{i}] is not a table")))?;

        if let Some(reading) = reading(&entry, &format!("sensor.values[{i}]"))? {
            if !ids.insert(reading.id.clone()) {
                return Err(error(format!(
                    "sensor.values: duplicate id '{}'",
                    reading.id
                )));
            }
            readings.push(reading);
        }
    }
    Ok(readings)
}

/// A reading from a table with id, name, value, unit, class and state_class.
/// None if the value is nil: rates have no value on the first run.
fn reading(table: &Table, path: &str) -> mlua::Result<Option<Reading>> {
    let Some((value, numeric)) = format_value(table.get("value")?, path)? else {
        return Ok(None);
    };

    let text = |field: &str| -> mlua::Result<Option<String>> {
        match table.get::<Value>(field)? {
            Value::Nil => Ok(None),
            Value::String(text) => {
                Ok(Some(text.to_str()?.to_string()).filter(|text| !text.is_empty()))
            }
            other => Err(error(format!(
                "{path}.{field} must be a string, not {}",
                other.type_name()
            ))),
        }
    };

    let id = text("id")?.ok_or_else(|| error(format!("{path}.id is not set")))?;
    // "none" without a class, also written "None" (older scripts).
    let class = match text("class")? {
        Some(class) if !class.eq_ignore_ascii_case("none") => class,
        _ => String::from("none"),
    };

    // Both are topic levels and parts of Home Assistant ids.
    for (field, value) in [("id", &id), ("class", &class)] {
        if !is_identifier(value) {
            return Err(error(format!(
                "invalid {path}.{field} '{value}': only letters, digits, '-' and '_' are allowed"
            )));
        }
    }

    let state_class = match text("state_class")?.as_deref() {
        // Numbers get graphs and statistics in Home Assistant.
        None if numeric => Some(String::from("measurement")),
        None | Some("none") => None,
        Some(class @ ("measurement" | "total" | "total_increasing")) => Some(class.to_string()),
        Some(other) => {
            return Err(error(format!(
                "invalid {path}.state_class '{other}': measurement, total, total_increasing or none"
            )));
        }
    };

    Ok(Some(Reading {
        name: text("name")?.unwrap_or_else(|| id.clone()),
        id,
        class,
        unit: text("unit")?,
        state_class,
        value,
    }))
}

/// The published text of a value and whether it is a number.
fn format_value(value: Value, path: &str) -> mlua::Result<Option<(String, bool)>> {
    Ok(Some(match value {
        Value::Nil => return Ok(None),
        Value::String(text) => (text.to_str()?.to_string(), false),
        Value::Integer(number) => (number.to_string(), true),
        Value::Number(number) if number.is_finite() => {
            // At most 6 decimals: 0.1 + 0.2 is published as 0.3.
            let rounded = (number * 1e6).round() / 1e6;
            (if rounded == 0.0 { 0.0 } else { rounded }.to_string(), true)
        }
        Value::Boolean(state) => (String::from(if state { "ON" } else { "OFF" }), false),
        other => {
            return Err(error(format!(
                "{path}.value must be a string, a finite number or a boolean, not {}",
                if let Value::Number(_) = other {
                    "an infinite or NaN number"
                } else {
                    other.type_name()
                }
            )));
        }
    }))
}

/// `*` matches any text, the other characters match themselves.
fn glob(pattern: &str, text: &str) -> bool {
    let mut parts = pattern.split('*');
    let first = parts.next().unwrap_or_default();
    let Some(mut rest) = text.strip_prefix(first) else {
        return false;
    };
    let parts: Vec<&str> = parts.collect();
    let Some((last, middle)) = parts.split_last() else {
        return rest.is_empty();
    };
    for part in middle {
        match rest.find(part) {
            Some(start) => rest = &rest[start + part.len()..],
            None => return false,
        }
    }
    rest.ends_with(last)
}

/// A value of the configuration as a Lua value.
fn lua_value(lua: &Lua, value: &toml::Value) -> mlua::Result<Value> {
    Ok(match value {
        toml::Value::String(text) => Value::String(lua.create_string(text)?),
        toml::Value::Integer(number) => Value::Integer(*number),
        toml::Value::Float(number) => Value::Number(*number),
        toml::Value::Boolean(state) => Value::Boolean(*state),
        toml::Value::Datetime(time) => Value::String(lua.create_string(time.to_string())?),
        toml::Value::Array(items) => {
            let table = lua.create_table()?;
            for (index, item) in items.iter().enumerate() {
                table.raw_set(index + 1, lua_value(lua, item)?)?;
            }
            Value::Table(table)
        }
        toml::Value::Table(entries) => {
            let table = lua.create_table()?;
            for (key, item) in entries {
                table.raw_set(key.as_str(), lua_value(lua, item)?)?;
            }
            Value::Table(table)
        }
    })
}

/// `sensor.period`: a whole number of seconds, at least 1.
fn parse_period(value: Value) -> mlua::Result<u64> {
    let seconds = match value {
        Value::Integer(seconds) => Some(seconds),
        Value::Number(seconds) if seconds.fract() == 0.0 => Some(seconds as i64),
        _ => None,
    };

    match seconds.and_then(|seconds| u64::try_from(seconds).ok()) {
        Some(seconds) if seconds >= 1 => Ok(seconds),
        _ => Err(error(format!(
            "invalid sensor.period {value:?}: a whole number of seconds, at least 1, is expected"
        ))),
    }
}

pub struct Sensor {
    name: String,
    requests: mpsc::Sender<Reply>,
    /// Result of the run in progress.
    pending: Option<oneshot::Receiver<Result<Output, String>>>,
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
    output: Option<Output>,
    failing: bool,
    /// The last run had more than MAX_READINGS values.
    truncated: bool,
    /// Topic of the values: {sensor}, {class} and {id} to replace.
    topic: Template,
}

impl Sensor {
    /// Starts the thread of the sensor, `timeout` is the time given to each run.
    pub fn new(
        name: String,
        code: String,
        config: &SensorConfig,
        topic: &Template,
        update_period: Duration,
        timeout: Duration,
    ) -> Result<Sensor, String> {
        let (requests, receiver) = mpsc::channel::<Reply>();
        let (ready, started) = mpsc::sync_channel(1);

        let script_name = name.clone();
        let config = config.clone();
        std::thread::Builder::new()
            .name(format!("sensor {name}"))
            .spawn(move || {
                let script = match Script::new(script_name, code, timeout, config) {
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
            output: None,
            failing: false,
            truncated: false,
            topic: topic.clone(),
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
    fn update(&mut self, result: Result<Output, String>) -> Outcome {
        match result {
            Ok(output) => {
                if self.failing {
                    info!("Sensor {} works again", self.name);
                    self.failing = false;
                }
                if output.dropped > 0 && !self.truncated {
                    warn!(
                        "Sensor {} has {} values, only the first {MAX_READINGS} are published",
                        self.name,
                        MAX_READINGS + output.dropped
                    );
                } else if output.dropped == 0 && self.truncated {
                    info!("Sensor {} publishes all its values again", self.name);
                }
                self.truncated = output.dropped > 0;
                self.period = output
                    .period
                    .map(Duration::from_secs)
                    .unwrap_or(self.update_period)
                    .max(self.update_period);
                self.output = Some(output);
                Outcome::Updated
            }
            Err(error) => {
                if self.failing {
                    debug!("Error in sensor {}: {error}", self.name);
                } else {
                    error!("Error in sensor {}: {error}", self.name);
                    self.failing = true;
                }
                self.output = None;
                Outcome::Failed
            }
        }
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    /// Values of the last successful run, empty if the last run failed.
    pub fn readings(&self) -> &[Reading] {
        self.output
            .as_ref()
            .map(|output| output.readings.as_slice())
            .unwrap_or_default()
    }

    /// Topic where a value of this sensor is published.
    pub fn topic(&self, reading: &Reading) -> String {
        self.topic.render(&[
            ("sensor", &self.name),
            ("class", &reading.class),
            ("id", &reading.id),
        ])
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
            &SensorConfig::default(),
            &Template::parse(
                "topic",
                "prefix/{host}/{sensor}/{class}/{id}",
                "pc",
                &["host", "sensor", "class", "id"],
                &[],
            )
            .unwrap(),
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

        let reading = &sensor.readings()[0];
        // "None" of the older scripts is "none".
        assert_eq!("prefix/pc/test/none/total_mem", sensor.topic(reading));
        assert_eq!("test", reading.value);
        assert_eq!(Some("GB"), reading.unit.as_deref());
        // A string value: no Home Assistant state class.
        assert_eq!(None, reading.state_class);
    }

    #[tokio::test]
    async fn failing_sensor_publishes_nothing() {
        let code = format!("runs = (runs or 0) + 1\nif runs > 1 then error('boom') end\n{VALID}");
        let mut sensor = sensor(&code, Duration::from_secs(5));

        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(1, sensor.readings().len());

        assert_eq!(Outcome::Failed, run(&mut sensor).await);
        assert!(sensor.readings().is_empty());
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

        // With a margin: the script stops itself at its timeout, its answer
        // comes a little later.
        let start = Instant::now();
        sensor.start(due(&sensor));
        let outcome = sensor.finish(start + Duration::from_secs(1)).await;
        assert_eq!(Outcome::Failed, outcome);
        assert!(start.elapsed() < Duration::from_millis(900));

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
        assert_eq!("1", sensor.readings()[0].value);

        // Updates every 10s: not due before 30s, the data is kept.
        for elapsed in [10, 20] {
            sensor.start(t0 + Duration::from_secs(elapsed));
            assert_eq!(
                Outcome::NotDue,
                sensor.finish(deadline()).await,
                "{elapsed}s"
            );
            assert_eq!("1", sensor.readings()[0].value);
        }

        // An update slightly early still runs it.
        sensor.start(t0 + Duration::from_millis(29_900));
        assert_eq!(Outcome::Updated, sensor.finish(deadline()).await);
        assert_eq!("2", sensor.readings()[0].value);
    }

    async fn readings_of(code: &str) -> Result<Vec<Reading>, Outcome> {
        let mut sensor = sensor(code, Duration::from_secs(5));
        match run(&mut sensor).await {
            Outcome::Updated => Ok(sensor.readings().to_vec()),
            outcome => Err(outcome),
        }
    }

    #[tokio::test]
    async fn several_values() {
        let readings = readings_of(
            r#"
                lunasense.add{ id = "a", name = "A", value = 1.5, unit = "%" }
                lunasense.add{ id = "b", value = 42, class = "temperature", unit = "°C" }
                lunasense.add{ id = "c", value = "text" }
                lunasense.add{ id = "d", value = true, state_class = "none" }
                lunasense.add{ id = "e", value = 7, state_class = "total_increasing" }
                lunasense.add{ id = "skipped", value = nil }
                sensor.values[#sensor.values + 1] = { id = "f", value = 0.1 + 0.2 }
            "#,
        )
        .await
        .unwrap();

        let summary: Vec<(&str, &str, &str, Option<&str>)> = readings
            .iter()
            .map(|r| {
                (
                    r.id.as_str(),
                    r.value.as_str(),
                    r.class.as_str(),
                    r.state_class.as_deref(),
                )
            })
            .collect();
        assert_eq!(
            vec![
                ("a", "1.5", "none", Some("measurement")),
                ("b", "42", "temperature", Some("measurement")),
                ("c", "text", "none", None),
                ("d", "ON", "none", None),
                ("e", "7", "none", Some("total_increasing")),
                ("f", "0.3", "none", Some("measurement")),
            ],
            summary
        );
        assert_eq!("A", readings[0].name);
        // The name defaults to the id.
        assert_eq!("b", readings[1].name);
    }

    #[tokio::test]
    async fn no_value_is_not_an_error() {
        // A collector for hardware that is not present.
        assert_eq!(Ok(vec![]), readings_of("local nothing = true").await);
    }

    #[tokio::test]
    async fn invalid_values_are_rejected() {
        for code in [
            "lunasense.add{ id = 'a b', value = 1 }",
            "sensor.values = { { id = 'a', value = 1 }, { id = 'a', value = 2 } }",
            "lunasense.add{ value = 1 }",
            "lunasense.add{ id = 'a', value = 1, state_class = 'average' }",
            "lunasense.add{ id = 'a', value = 1 / 0 }",
            "lunasense.add{ id = 'a', value = {} }",
            "lunasense.add{ id = 'a', value = 1, unit = 5 }",
            "sensor.values = 'x'",
            "sensor.values[1] = 5",
            "sensor.value = 1 lunasense.add{ id = 'a', value = 1 }",
        ] {
            assert_eq!(Err(Outcome::Failed), readings_of(code).await, "{code}");
        }
    }

    #[tokio::test]
    async fn values_over_the_limit_are_dropped() {
        let code = "for i = 1, 1500 do lunasense.add{ id = 'v' .. i, value = i } end";
        let readings = readings_of(code).await.unwrap();
        assert_eq!(MAX_READINGS, readings.len());
        assert_eq!("v1000", readings[MAX_READINGS - 1].id);
    }

    #[tokio::test]
    async fn add_makes_ids_unique() {
        let code = r#"
            lunasense.add{ id = "a", value = 1 }
            lunasense.add{ id = "a", value = 2 }
            lunasense.add{ id = "a_2", value = 3 }
            lunasense.add{ id = "a", value = 4 }
        "#;
        let ids: Vec<String> = readings_of(code)
            .await
            .unwrap()
            .into_iter()
            .map(|reading| reading.id)
            .collect();
        assert_eq!(vec!["a", "a_2", "a_2_2", "a_3"], ids);
    }

    #[tokio::test]
    async fn prelude_helpers() {
        let readings = readings_of(
            r#"
                local dir = os.getenv("TMPDIR") or "/tmp"
                assert(lunasense.read("/nonexistent") == nil)
                assert(lunasense.number("/nonexistent") == nil)
                assert(lunasense.read("/proc/sys/kernel/ostype") == "Linux")
                assert(lunasense.number("/proc/sys/kernel/pid_max") > 0)
                local count = 0
                for _ in lunasense.lines("/nonexistent") do count = count + 1 end
                assert(count == 0)
                for _ in lunasense.lines("/proc/self/status") do count = count + 1 end
                assert(count > 5)
                assert(#lunasense.list("/nonexistent") == 0)
                local entries = lunasense.list("/proc/sys/kernel")
                for i = 2, #entries do assert(entries[i - 1] < entries[i]) end
                assert(lunasense.id("Disk", "nvme0n1p1", "read/s") == "disk_nvme0n1p1_read_s")
                assert(lunasense.run("echo hi") == "hi\n")
                assert(lunasense.run("exit 3") == nil)
                assert(lunasense.round(2.345, 2) == 2.35 and lunasense.round(nil) == nil)
                -- Rates: nil on the first run and after a counter reset.
                -- A new sensor table stands for the next run.
                local function next_run() sensor = { values = sensor.values } end
                assert(lunasense.rate("k", 100) == nil)
                local t = lunasense.time()
                while lunasense.time() - t < 0.05 do end
                next_run()
                local rate = lunasense.rate("k", 200)
                assert(rate > 100 and rate < 2000, rate)
                next_run()
                assert(lunasense.rate("k", 50) == nil)
                assert(lunasense.ratio("r", 10, 100) == nil)
                next_run()
                assert(lunasense.ratio("r", 30, 200) == 20)
                sensor.value = "ok"
                sensor.id = "ok"
            "#,
        )
        .await
        .unwrap();
        assert_eq!("ok", readings[0].value);
    }

    #[tokio::test]
    async fn rates_survive_between_runs() {
        let code = r#"
            runs = (runs or 0) + 1
            lunasense.add{ id = "rate", value = lunasense.rate("counter", runs * 1000) }
        "#;
        let mut sensor = sensor(code, Duration::from_secs(5));

        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert!(sensor.readings().is_empty(), "no rate on the first run");
        tokio::time::sleep(Duration::from_millis(100)).await;
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        let rate: f64 = sensor.readings()[0].value.parse().unwrap();
        assert!(rate > 1000.0 && rate < 20000.0, "{rate}");
    }

    #[tokio::test]
    async fn same_rate_key_twice_keeps_two_counters() {
        let code = r#"
            runs = (runs or 0) + 1
            for _, step in ipairs({ 1000, 5 }) do
                lunasense.add{ id = "x", value = lunasense.delta("x", step * runs) }
            end
        "#;
        let mut sensor = sensor(code, Duration::from_secs(5));
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        let values: Vec<(&str, &str)> = sensor
            .readings()
            .iter()
            .map(|r| (r.id.as_str(), r.value.as_str()))
            .collect();
        assert_eq!(vec![("x", "1000"), ("x_2", "5")], values);
    }

    #[tokio::test]
    async fn counters_of_gone_devices_are_forgotten() {
        // "kept" is missing for 2 runs, "gone" for 3.
        let code = r#"
            runs = (runs or 0) + 1
            if runs == 1 then
                lunasense.delta("kept", 1)
                lunasense.delta("gone", 1)
            elseif runs == 4 then
                assert(lunasense.delta("kept", 5) == 4)
            elseif runs == 5 then
                assert(lunasense.delta("gone", 5) == nil)
            end
            lunasense.add{ id = "runs", value = runs }
        "#;
        let mut sensor = sensor(code, Duration::from_secs(5));
        for runs in 1..=5 {
            assert_eq!(Outcome::Updated, run(&mut sensor).await, "run {runs}");
        }
    }

    fn configured(code: &str, config: &str) -> Sensor {
        let config: SensorConfig = toml::from_str(config).unwrap();
        Sensor::new(
            "test".into(),
            code.into(),
            &config,
            &Template::default(),
            UPDATE_PERIOD,
            Duration::from_secs(5),
        )
        .unwrap()
    }

    fn ids(sensor: &Sensor) -> Vec<&str> {
        sensor.readings().iter().map(|r| r.id.as_str()).collect()
    }

    #[test]
    fn glob_patterns() {
        for (pattern, text) in [
            ("cpu", "cpu"),
            ("cpu_*", "cpu_user"),
            ("*_user", "cpu_user"),
            ("*core*", "cpu_core0_user"),
            ("cpu_*_user", "cpu_core0_user"),
            ("*", ""),
            ("a*a", "aa"),
        ] {
            assert!(glob(pattern, text), "{pattern} {text}");
        }
        for (pattern, text) in [
            ("cpu", "cpu_user"),
            ("cpu_*", "cpu"),
            ("*_user", "cpu_system"),
            ("a*a", "a"),
            ("cpu_*_user", "cpu_user"),
        ] {
            assert!(!glob(pattern, text), "{pattern} {text}");
        }
    }

    #[tokio::test]
    async fn include_and_exclude() {
        let code = r#"
            for _, id in ipairs({ "cpu_user", "cpu_system", "cpu_core0_user", "cpu_cores" }) do
                lunasense.add{ id = id, value = 1 }
            end
        "#;

        let mut sensor = configured(code, "exclude = ['cpu_core*']");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(vec!["cpu_user", "cpu_system"], ids(&sensor));

        let mut sensor = configured(
            code,
            "include = ['*_user', 'cpu_cores']\nexclude = ['*core0*']",
        );
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(vec!["cpu_user", "cpu_cores"], ids(&sensor));
    }

    #[tokio::test]
    async fn settings() {
        let code = r#"
            local devices = lunasense.setting("devices", { "eth0" })
            local limit = lunasense.setting("limit", 2)
            local verbose = lunasense.setting("verbose", false)
            for i, device in ipairs(devices) do
                if i <= limit then lunasense.add{ id = device, value = verbose } end
            end
        "#;

        // The defaults.
        let mut sensor = configured(code, "");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(vec!["eth0"], ids(&sensor));
        assert_eq!("OFF", sensor.readings()[0].value);

        let mut sensor = configured(code, "devices = ['a', 'b', 'c']\nlimit = 2\nverbose = true");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(vec!["a", "b"], ids(&sensor));
        assert_eq!("ON", sensor.readings()[0].value);

        // A wrong type, an unknown setting (a typo).
        for config in ["limit = 'two'", "devices = 'eth0'", "devcies = ['eth1']"] {
            let mut sensor = configured(code, config);
            assert_eq!(Outcome::Failed, run(&mut sensor).await, "{config}");
        }
    }

    #[tokio::test]
    async fn sizes_and_rates_are_converted() {
        let code = r#"
            lunasense.add{ id = "disk", value = 15633018880, unit = "B", class = "data_size" }
            lunasense.add{ id = "speed", value = 512, unit = "B/s", class = "data_rate" }
            lunasense.add{ id = "mtu", value = 1500, unit = "B" }
        "#;
        let summary = |sensor: &Sensor| -> Vec<(String, String)> {
            sensor
                .readings()
                .iter()
                .map(|r| (r.value.clone(), r.unit.clone().unwrap_or_default()))
                .collect()
        };
        let pairs = |list: &[(&str, &str)]| -> Vec<(String, String)> {
            list.iter()
                .map(|(v, u)| (v.to_string(), u.to_string()))
                .collect()
        };

        // GB and MB/s by default; a size without the class data_size stays.
        let mut sensor = configured(code, "");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(
            pairs(&[("15.633", "GB"), ("0.000512", "MB/s"), ("1500", "B")]),
            summary(&sensor)
        );

        // Another default in the script, the settings of the configuration.
        let mut sensor = configured(&format!("lunasense.size_unit = 'MB'\n{code}"), "");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!("15633.019", sensor.readings()[0].value);
        let mut sensor = configured(code, "size_unit = 'GiB'\nrate_unit = 'B/s'");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        assert_eq!(
            pairs(&[("14.559", "GiB"), ("512", "B/s"), ("1500", "B")]),
            summary(&sensor)
        );

        // Known even without values to convert; an unknown unit is an error.
        let mut sensor = configured("local nothing = true", "size_unit = 'MB'");
        assert_eq!(Outcome::Updated, run(&mut sensor).await);
        let mut sensor = configured(code, "size_unit = 'gigabytes'");
        assert_eq!(Outcome::Failed, run(&mut sensor).await);
    }
}
