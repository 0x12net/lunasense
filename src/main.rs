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
mod tls;

use std::process::ExitCode;

use configuration::{CONFIG_PATH_ENV, Configuration};
use daemon::Daemon;

const DEFAULT_CONFIG_PATH: &str = "/etc/lunasense/config.toml";

#[tokio::main]
async fn main() -> ExitCode {
    let config_path = match cli::parse(std::env::args().skip(1)) {
        Ok(cli::Command::Run { config }) => config,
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

    permissions::check_configuration(&config);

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
