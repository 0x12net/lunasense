//! Minimal logger: messages of this crate on stderr, one per line.
//! Timestamps are left to the supervisor (journald, docker, ...).

use std::io::Write;

use log::{LevelFilter, Log, Metadata, Record};

struct Logger {
    level: LevelFilter,
}

/// Only the messages of this crate, as the libraries may be verbose.
fn is_own(target: &str) -> bool {
    let crate_name = module_path!().split("::").next().unwrap_or_default();
    target == crate_name || target.starts_with(&format!("{crate_name}::"))
}

impl Log for Logger {
    fn enabled(&self, metadata: &Metadata) -> bool {
        metadata.level() <= self.level && is_own(metadata.target())
    }

    fn log(&self, record: &Record) {
        if self.enabled(record.metadata()) {
            // A failing stderr cannot be reported anywhere.
            let _ = writeln!(
                std::io::stderr().lock(),
                "{} {}",
                record.level(),
                record.args()
            );
        }
    }

    fn flush(&self) {
        let _ = std::io::stderr().flush();
    }
}

/// 0 error, 1 warn, 2 info, 3 debug, 4 or more trace.
fn level(verbosity: usize) -> LevelFilter {
    match verbosity {
        0 => LevelFilter::Error,
        1 => LevelFilter::Warn,
        2 => LevelFilter::Info,
        3 => LevelFilter::Debug,
        _ => LevelFilter::Trace,
    }
}

pub fn init(verbosity: usize) {
    let level = level(verbosity);

    // The logger lives as long as the program.
    log::set_logger(Box::leak(Box::new(Logger { level })))
        .expect("The logger is initialized only once");
    log::set_max_level(level);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn levels() {
        assert_eq!(LevelFilter::Error, level(0));
        assert_eq!(LevelFilter::Info, level(2));
        assert_eq!(LevelFilter::Trace, level(9));
    }

    #[test]
    fn only_own_messages() {
        assert!(is_own("lunasense"));
        assert!(is_own("lunasense::daemon"));
        assert!(!is_own("lunasensex"));
        assert!(!is_own("rustls::client"));
    }
}
