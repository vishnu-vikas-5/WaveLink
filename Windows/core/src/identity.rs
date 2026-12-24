//! This device's long-term TLS identity: an ECDSA P-256 key and a self-signed certificate.

use crate::Result;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use sha2::{Digest, Sha256};
use std::fs;
use std::path::Path;

pub struct Identity {
    pub cert_der: Vec<u8>,
    pub key_pkcs8: Vec<u8>,
}

impl Identity {
    pub fn generate(device_name: &str) -> Result<Self> {
        let key = rcgen::KeyPair::generate_for(&rcgen::PKCS_ECDSA_P256_SHA256)
            .map_err(|e| crate::Error::protocol(format!("keygen: {e}")))?;
        let mut params = rcgen::CertificateParams::new(vec!["wavelink.local".to_string()])
            .map_err(|e| crate::Error::protocol(format!("cert params: {e}")))?;
        params.distinguished_name = rcgen::DistinguishedName::new();
        params.distinguished_name.push(rcgen::DnType::CommonName, format!("WaveLink {device_name}"));
        params.not_before = rcgen::date_time_ymd(2024, 1, 1);
        params.not_after = rcgen::date_time_ymd(2124, 1, 1);
        let cert = params.self_signed(&key).map_err(|e| crate::Error::protocol(format!("self-sign: {e}")))?;
        Ok(Identity { cert_der: cert.der().to_vec(), key_pkcs8: key.serialize_der() })
    }

    /// Load from `dir`, or create and save on first run. The key file is only readable by the
    /// current user on Unix; on Windows the app layer protects it with DPAPI (see the Tauri app).
    pub fn load_or_create(dir: &Path, device_name: &str) -> Result<Self> {
        let cert_path = dir.join("identity.cert.der");
        let key_path = dir.join("identity.key.der");
        if let (Ok(cert_der), Ok(key_pkcs8)) = (fs::read(&cert_path), fs::read(&key_path)) {
            return Ok(Identity { cert_der, key_pkcs8 });
        }
        fs::create_dir_all(dir)?;
        let id = Identity::generate(device_name)?;
        write_private(&key_path, &id.key_pkcs8)?;
        fs::write(&cert_path, &id.cert_der)?;
        Ok(id)
    }

    pub fn fingerprint(&self) -> [u8; 32] {
        fingerprint(&self.cert_der)
    }

    pub fn cert_chain(&self) -> Vec<CertificateDer<'static>> {
        vec![CertificateDer::from(self.cert_der.clone())]
    }

    pub fn private_key(&self) -> PrivateKeyDer<'static> {
        PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(self.key_pkcs8.clone()))
    }
}

pub fn fingerprint(cert_der: &[u8]) -> [u8; 32] {
    Sha256::digest(cert_der).into()
}

#[cfg(unix)]
fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(path)?;
    f.write_all(bytes)
}

#[cfg(not(unix))]
fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    fs::write(path, bytes)
}
