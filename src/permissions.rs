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
/// A directory where only the owner of a file can replace it (/tmp).
const STICKY: u32 = 0o1000;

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

/// Refuses a configuration file that other users can change, warns about
/// weak settings that still work.
pub fn check_configuration(config: &Configuration) -> Result<(), String> {
    // It chooses the sensor scripts and the commands they run.
    if let Some(file) = &config.file {
        check_writable(file, "the configuration", "configuration")?;
    }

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

    Ok(())
}

/// Sensor scripts are executed: a file writable by every user would let
/// anyone run code as the daemon user, so it is refused.
pub fn check_script(path: &Path) -> Result<(), String> {
    check_writable(path, "the sensors", "sensor")
}

/// Refuses `path` if every user can change it or replace it (its directory),
/// warns if its group can. `changes` is what they would change, `kind` the
/// kind of file.
fn check_writable(path: &Path, changes: &str, kind: &str) -> Result<(), String> {
    let directory = path.parent().unwrap_or(Path::new("."));
    let directory = if directory.as_os_str().is_empty() {
        Path::new(".")
    } else {
        directory
    };

    let file = path;
    for (path, is_directory) in [(directory, true), (file, false)] {
        let Some(mode) = mode(path) else {
            continue; // reported when the file is read
        };
        // In a sticky directory, others cannot replace the file.
        if is_directory && mode & STICKY != 0 {
            continue;
        }

        if mode & OTHERS_WRITE != 0 {
            let who = if is_directory {
                format!("anyone can replace the {kind} file {}", file.display())
            } else {
                String::from("anyone can change it")
            };
            return Err(format!(
                "{} is writable by every user: {who}, refusing to start, run: chmod o-w {}",
                path.display(),
                path.display()
            ));
        }
        if mode & GROUP_WRITE != 0 {
            warn!(
                "{} is writable by its group, its members can change {changes}",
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

        // Sticky like /tmp: others cannot replace the file.
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o1777)).unwrap();
        assert!(check_script(&script).is_ok());

        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn writable_configuration_is_refused() {
        let dir = std::env::temp_dir().join(format!("lunasense-conf-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        let path = dir.join("config.toml");
        std::fs::write(&path, "mqtt-broker = 'b'\n").unwrap();
        let check = |mode| {
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(mode)).unwrap();
            let config = Configuration::load(path.to_str().unwrap(), true)
                .ok()
                .unwrap();
            check_configuration(&config)
        };

        assert!(check(0o644).is_ok());
        let error = check(0o646).err().unwrap();
        assert!(
            error.contains("config.toml is writable by every user"),
            "{error}"
        );

        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o777)).unwrap();
        let config = Configuration::load(path.to_str().unwrap(), true)
            .ok()
            .unwrap();
        let error = check_configuration(&config).err().unwrap();
        assert!(
            error.contains("anyone can replace the configuration file"),
            "{error}"
        );

        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
