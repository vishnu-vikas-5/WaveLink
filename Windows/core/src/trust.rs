//! Trusted devices, pinned by certificate fingerprint (trust on first use).

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TrustedDevice {
    pub device_id: String,
    pub device_name: String,
    pub fingerprint: String,
}

#[derive(Debug, PartialEq, Eq)]
pub enum TrustState {
    Trusted,
    Unknown,
    /// Same device ID, different certificate.
    IdentityChanged,
}

pub struct TrustStore {
    path: PathBuf,
    devices: Mutex<Vec<TrustedDevice>>,
}

impl TrustStore {
    pub fn open(path: PathBuf) -> Self {
        let devices = fs::read(&path).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        TrustStore { path, devices: Mutex::new(devices) }
    }

    pub fn check(&self, device_id: &str, fingerprint_hex: &str) -> TrustState {
        let devs = self.devices.lock().unwrap();
        if devs.iter().any(|d| d.fingerprint == fingerprint_hex) {
            return TrustState::Trusted;
        }
        if devs.iter().any(|d| d.device_id == device_id) {
            return TrustState::IdentityChanged;
        }
        TrustState::Unknown
    }

    pub fn add(&self, dev: TrustedDevice) -> std::io::Result<()> {
        let mut devs = self.devices.lock().unwrap();
        devs.retain(|d| d.fingerprint != dev.fingerprint);
        devs.push(dev);
        self.save(&devs)
    }

    pub fn remove(&self, fingerprint_hex: &str) -> std::io::Result<()> {
        let mut devs = self.devices.lock().unwrap();
        devs.retain(|d| d.fingerprint != fingerprint_hex);
        self.save(&devs)
    }

    pub fn list(&self) -> Vec<TrustedDevice> {
        self.devices.lock().unwrap().clone()
    }

    fn save(&self, devs: &[TrustedDevice]) -> std::io::Result<()> {
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent)?;
        }
        let tmp = self.path.with_extension("tmp");
        fs::write(&tmp, serde_json::to_vec_pretty(devs).unwrap())?;
        fs::rename(tmp, &self.path)
    }
}
