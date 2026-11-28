//! Command line arguments.

pub const USAGE: &str = "\
Usage: lunasense [OPTIONS]

Options:
  -c, --config <PATH>  Configuration file [env: LUNASENSE_CONFIG] [default: /etc/lunasense/config.toml]
  -h, --help           Print help
  -V, --version        Print version

Every configuration option can be overridden by a LUNASENSE_<OPTION> environment variable.";

#[derive(Debug, PartialEq)]
pub enum Command {
    /// Run the daemon, with the configuration path given by `--config`.
    Run {
        config: Option<String>,
    },
    Help,
    Version,
}

pub fn parse(args: impl IntoIterator<Item = String>) -> Result<Command, String> {
    let mut args = args.into_iter();
    let mut config = None;

    while let Some(arg) = args.next() {
        let path = match arg.as_str() {
            "-h" | "--help" => return Ok(Command::Help),
            "-V" | "--version" => return Ok(Command::Version),
            "-c" | "--config" => args
                .next()
                .ok_or_else(|| format!("{arg} requires a path"))?,
            _ => match arg.strip_prefix("--config=") {
                Some(path) => path.to_string(),
                None => return Err(format!("unexpected argument '{arg}'")),
            },
        };

        if path.is_empty() {
            return Err(String::from("the configuration path must not be empty"));
        }
        if config.replace(path).is_some() {
            return Err(String::from("--config can be given only once"));
        }
    }

    Ok(Command::Run { config })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse_args(args: &[&str]) -> Result<Command, String> {
        parse(args.iter().map(|arg| arg.to_string()))
    }

    fn run(config: Option<&str>) -> Result<Command, String> {
        Ok(Command::Run {
            config: config.map(str::to_string),
        })
    }

    #[test]
    fn config_flag() {
        assert_eq!(run(None), parse_args(&[]));
        assert_eq!(run(Some("a.toml")), parse_args(&["-c", "a.toml"]));
        assert_eq!(run(Some("a.toml")), parse_args(&["--config", "a.toml"]));
        assert_eq!(run(Some("a.toml")), parse_args(&["--config=a.toml"]));
    }

    #[test]
    fn help_and_version() {
        assert_eq!(Ok(Command::Help), parse_args(&["-h"]));
        assert_eq!(Ok(Command::Help), parse_args(&["-c", "a.toml", "--help"]));
        assert_eq!(Ok(Command::Version), parse_args(&["--version"]));
    }

    #[test]
    fn invalid_arguments() {
        assert!(parse_args(&["a.toml"]).is_err());
        assert!(parse_args(&["-c"]).is_err());
        assert!(parse_args(&["--config="]).is_err());
        assert!(parse_args(&["-c", "a.toml", "-c", "b.toml"]).is_err());
        assert!(parse_args(&["--verbose"]).is_err());
    }
}
