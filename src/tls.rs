//! TLS configuration of the MQTT connection.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use rustls::{ClientConfig, RootCertStore};

use crate::configuration::Configuration;

/// Usual locations of the system CA bundle.
const SYSTEM_CA_BUNDLES: &[&str] = &[
    "/etc/ssl/certs/ca-certificates.crt", // Debian, Ubuntu, Arch, Alpine
    "/etc/pki/tls/certs/ca-bundle.crt",   // Fedora, RHEL
    "/etc/ssl/ca-bundle.pem",             // openSUSE
    "/etc/ssl/cert.pem",                  // Alpine, BSD
];

fn read(option: &str, path: &Path) -> Result<Vec<u8>, String> {
    std::fs::read(path).map_err(|error| format!("Cannot read {option} {}: {error}", path.display()))
}

/// The certificates of a PEM file, at least one.
fn certificates(option: &str, path: &Path) -> Result<Vec<CertificateDer<'static>>, String> {
    let certificates = CertificateDer::pem_slice_iter(&read(option, path)?)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|error| format!("Invalid {option} {}: {error}", path.display()))?;

    if certificates.is_empty() {
        return Err(format!(
            "{option} {} contains no PEM certificate",
            path.display()
        ));
    }
    Ok(certificates)
}

/// The system CA bundle: `SSL_CERT_FILE` or the first existing usual location.
fn system_ca() -> Result<PathBuf, String> {
    if let Some(path) = std::env::var_os("SSL_CERT_FILE").filter(|path| !path.is_empty()) {
        return Ok(PathBuf::from(path));
    }

    SYSTEM_CA_BUNDLES
        .iter()
        .map(PathBuf::from)
        .find(|path| path.is_file())
        .ok_or_else(|| String::from("No system CA bundle found, set mqtt-ca"))
}

/// Builds the TLS configuration. Files are read and checked now, so that
/// a mistake is reported at startup and not on every connection attempt.
pub fn client_config(config: &Configuration) -> Result<Arc<ClientConfig>, String> {
    let ca_path = match &config.mqtt_ca {
        Some(path) => path.clone(),
        None => system_ca()?,
    };

    let mut roots = RootCertStore::empty();
    let (added, _ignored) = roots.add_parsable_certificates(certificates("mqtt-ca", &ca_path)?);
    if added == 0 {
        return Err(format!(
            "mqtt-ca {} contains no valid CA certificate",
            ca_path.display()
        ));
    }

    let builder = ClientConfig::builder().with_root_certificates(roots);

    let tls = match (&config.mqtt_client_cert, &config.mqtt_client_key) {
        (Some(cert), Some(key)) => {
            let chain = certificates("mqtt-client-cert", cert)?;
            let key = PrivateKeyDer::from_pem_slice(&read("mqtt-client-key", key)?)
                .map_err(|error| format!("Invalid mqtt-client-key {}: {error}", key.display()))?;

            builder
                .with_client_auth_cert(chain, key)
                .map_err(|error| format!("Invalid TLS client certificate or key: {error}"))?
        }
        _ => builder.with_no_client_auth(),
    };

    log::info!(
        "TLS enabled, CA {}{}",
        ca_path.display(),
        if config.mqtt_client_cert.is_some() {
            ", with client certificate"
        } else {
            ""
        }
    );

    Ok(Arc::new(tls))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pem_files_are_checked() {
        let dir = std::env::temp_dir().join(format!("lunasense-tls-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();

        let der = dir.join("ca.der");
        std::fs::write(&der, [0x30, 0x82, 0x01]).unwrap();
        let broken = dir.join("broken.pem");
        std::fs::write(
            &broken,
            "-----BEGIN CERTIFICATE-----\n!!!\n-----END CERTIFICATE-----\n",
        )
        .unwrap();

        let error = certificates("mqtt-ca", &der).err().unwrap();
        assert!(error.contains("no PEM certificate"), "{error}");
        assert!(certificates("mqtt-ca", &broken).is_err());
        let error = certificates("mqtt-ca", &dir.join("missing.pem"))
            .err()
            .unwrap();
        assert!(error.contains("Cannot read mqtt-ca"), "{error}");

        std::fs::remove_dir_all(&dir).unwrap();
    }
}
