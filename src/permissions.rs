//! Startup checks of the process user and of the permissions of the files
//! that hold secrets or code.

use std::net::IpAddr;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::Path;

use log::*;

use crate::configuration::Configuration;

const OTHERS_READ: u32 = 0o004;
const GROUP_WRITE: u32 = 0o020;
const OTHERS_WRITE: u32 = 0o002;

fn mode(path: &Path) -> Option<u32> {
    std::fs::metadata(path)
        .ok()
        .map(|metadata| metadata.permissions().mode())
}

/// Effective user of this process: /proc/self belongs to it.
fn running_as_root() -> bool {
    std::fs::metadata("/proc/self").is_ok_and(|metadata| metadata.uid() == 0)
}

fn is_local(host: &str) -> bool {
    host == "localhost"
        || host
            .parse::<IpAddr>()
            .is_ok_and(|address| address.is_loopback())
}

/// Warns about weak settings that still work.
pub fn check_configuration(config: &Configuration) {
    if running_as_root() {
        warn!("Running as root is not needed, run lunasense as an unprivileged user");
    }

    if config.mqtt_password.is_some() {
        if let Some(file) = &config.file {
            if mode(file).is_some_and(|mode| mode & OTHERS_READ != 0) {
                warn!(
                    "{} contains the MQTT password and is readable by every user, run: chmod o-r {}",
                    file.display(),
                    file.display()
                );
            }
        }

        if !config.mqtt_tls && !is_local(&config.mqtt_broker) {
            warn!(
                "The MQTT password is sent unencrypted to {}, enable mqtt-tls",
                config.mqtt_broker
            );
        }
    }

    if let Some(key) = &config.mqtt_client_key {
        if mode(key).is_some_and(|mode| mode & OTHERS_READ != 0) {
            warn!(
                "The TLS client key {} is readable by every user, run: chmod o-r {}",
                key.display(),
                key.display()
            );
        }
    }
}

/// Sensor scripts are executed: a file writable by every user would let
/// anyone run code as the daemon user, so it is refused.
pub fn check_script(path: &Path) -> Result<(), String> {
    let directory = path.parent().unwrap_or(Path::new("."));

    for path in [directory, path] {
        let Some(mode) = mode(path) else {
            continue; // reported when the file is read
        };

        if mode & OTHERS_WRITE != 0 {
            return Err(format!(
                "{} is writable by every user, refusing to run it, run: chmod o-w {}",
                path.display(),
                path.display()
            ));
        }
        if mode & GROUP_WRITE != 0 {
            warn!(
                "{} is writable by its group, its members can change the sensors",
                path.display()
            );
        }
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_brokers() {
        assert!(is_local("localhost"));
        assert!(is_local("127.0.0.1"));
        assert!(is_local("::1"));
        assert!(!is_local("192.168.1.10"));
        assert!(!is_local("broker.example.com"));
    }

    #[test]
    fn writable_scripts_are_refused() {
        let dir = std::env::temp_dir().join(format!("lunasense-perm-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        let script = dir.join("s.lua");
        std::fs::write(&script, "").unwrap();

        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(check_script(&script).is_ok());

        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o666)).unwrap();
        assert!(check_script(&script).is_err());

        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o644)).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o777)).unwrap();
        assert!(check_script(&script).is_err());

        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
