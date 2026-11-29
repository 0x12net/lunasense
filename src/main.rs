mod cli;
mod configuration;
mod daemon;
mod home_assistant;
mod logger;
mod message;
mod mqtt;
mod mqtt_packet;
mod permissions;
mod sensor;
mod template;
mod tls;

use std::process::ExitCode;

use configuration::{CONFIG_PATH_ENV, Configuration};
use daemon::Daemon;

const DEFAULT_CONFIG_PATH: &str = "/etc/lunasense/config.toml";

#[tokio::main]
async fn main() -> ExitCode {
    let config_path = match cli::parse(std::env::args().skip(1)) {
        Ok(cli::Command::Run { config }) => config,
        Ok(cli::Command::Try { scripts }) => return try_scripts(&scripts).await,
        Ok(cli::Command::Help) => {
            println!("{}", cli::USAGE);
            return ExitCode::SUCCESS;
        }
        Ok(cli::Command::Version) => {
            println!("lunasense {}", env!("CARGO_PKG_VERSION"));
            return ExitCode::SUCCESS;
        }
        Err(error) => {
            eprintln!("error: {error}\n\n{}", cli::USAGE);
            return ExitCode::from(2);
        }
    };

    // An explicitly given configuration file must exist, the default one
    // may be missing when everything is set by environment variables.
    let explicit_path = config_path.or_else(|| {
        std::env::var(CONFIG_PATH_ENV)
            .ok()
            .filter(|path| !path.is_empty())
    });
    let required = explicit_path.is_some();
    let config_path = explicit_path.unwrap_or_else(|| String::from(DEFAULT_CONFIG_PATH));

    let config = match Configuration::load(&config_path, required) {
        Ok(config) => config,
        Err(error) => {
            eprintln!("{error}");
            return ExitCode::FAILURE;
        }
    };

    logger::init(config.log_verbosity);

    if let Err(error) = permissions::check_configuration(&config) {
        log::error!("{error}");
        return ExitCode::FAILURE;
    }

    let result = match Daemon::new(config) {
        Ok(mut daemon) => daemon.run().await,
        Err(error) => Err(error),
    };

    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            log::error!("{error}");
            ExitCode::FAILURE
        }
    }
}

/// Runs sensor scripts twice, so that the rates have a value, and prints
/// the values of the second run.
async fn try_scripts(paths: &[String]) -> ExitCode {
    use std::io::Write;
    use std::time::Duration;
    use tokio::time::Instant;

    logger::init(1);

    let timeout = Duration::from_secs(5);
    // The topics are not printed.
    let topic = template::Template::default();
    // The parameters of LUNASENSE_SENSOR_<SENSOR>__<PARAMETER>.
    let parameters = match configuration::sensors_from_env(std::env::vars()) {
        Ok(parameters) => parameters,
        Err(error) => {
            eprintln!("{error}");
            return ExitCode::FAILURE;
        }
    };
    let mut sensors = Vec::new();
    for path in paths {
        let name = std::path::Path::new(path)
            .file_stem()
            .map(|name| name.to_string_lossy().to_string())
            .unwrap_or_else(|| path.clone());
        let code = match std::fs::read_to_string(path) {
            Ok(code) => code,
            Err(error) => {
                eprintln!("Cannot read {path}: {error}");
                return ExitCode::FAILURE;
            }
        };
        let config = parameters.get(&name).cloned().unwrap_or_default();
        match sensor::Sensor::new(name, code, &config, &topic, Duration::from_secs(1), timeout) {
            Ok(sensor) => sensors.push(sensor),
            Err(error) => {
                eprintln!("{error}");
                return ExitCode::FAILURE;
            }
        }
    }

    // A closed output (`| head`) stops the printing, it is not an error.
    let mut out = std::io::stdout().lock();
    let mut failed = false;
    for round in 0..2 {
        if round > 0 {
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        let now = Instant::now();
        for sensor in &mut sensors {
            sensor.start(now);
        }
        for sensor in &mut sensors {
            let outcome = sensor.finish(now + timeout).await;
            if round == 0 {
                continue;
            }

            if writeln!(
                out,
                "== {} ({} values)",
                sensor.name(),
                sensor.readings().len()
            )
            .is_err()
            {
                return ExitCode::SUCCESS;
            }
            if outcome == sensor::Outcome::Failed {
                failed = true;
                continue;
            }
            for reading in sensor.readings() {
                let line = writeln!(
                    out,
                    "{:<40} {:>16} {:<8} {:<20} {}",
                    reading.id,
                    reading.value,
                    reading.unit.as_deref().unwrap_or(""),
                    format!(
                        "{}{}",
                        reading.class,
                        reading
                            .state_class
                            .as_deref()
                            .map(|class| format!(", {class}"))
                            .unwrap_or_default()
                    ),
                    reading.name
                );
                if line.is_err() {
                    return ExitCode::SUCCESS;
                }
            }
        }
    }

    if failed {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}
