//! mDNS discovery and advertising on `_vtransfer._tcp` (same service as the Mac and Android apps).

use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use serde::Serialize;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

const SERVICE: &str = "_vtransfer._tcp.local.";

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Peer {
    pub id: String,
    pub name: String,
    pub kind: String,
    pub host: String,
    pub v1_port: u16,
    pub v2_port: Option<u16>,
}

pub struct Discovery {
    _daemon: ServiceDaemon,
    pub peers: Arc<Mutex<HashMap<String, Peer>>>,
}

pub fn start(device_id: &str, device_name: &str) -> Option<Discovery> {
    let daemon = ServiceDaemon::new().ok()?;
    let host = format!("wavelink-{}.local.", &device_id[..device_id.len().min(8)]);
    let props = [
        ("name", device_name),
        ("kind", "windows"),
        ("pv", "2"),
        ("p2", "52343"),
        ("id", device_id),
    ];
    if let Ok(info) = ServiceInfo::new(SERVICE, device_name, &host, "", wavelink_core::V1_PORT, &props[..]) {
        let _ = daemon.register(info.enable_addr_auto());
    }
    let peers: Arc<Mutex<HashMap<String, Peer>>> = Arc::new(Mutex::new(HashMap::new()));
    if let Ok(rx) = daemon.browse(SERVICE) {
        let peers = Arc::clone(&peers);
        let me = device_id.to_string();
        std::thread::spawn(move || {
            while let Ok(ev) = rx.recv() {
                match ev {
                    ServiceEvent::ServiceResolved(info) => {
                        let id = info.get_property_val_str("id").unwrap_or(info.get_fullname()).to_string();
                        if id == me {
                            continue;
                        }
                        let Some(addr) = info.get_addresses().iter().find(|a| a.is_ipv4()).copied() else { continue };
                        let pv: u32 = info.get_property_val_str("pv").and_then(|v| v.parse().ok()).unwrap_or(1);
                        let p2: Option<u16> = info.get_property_val_str("p2").and_then(|v| v.parse().ok());
                        let name = info
                            .get_property_val_str("name")
                            .map(str::to_string)
                            .unwrap_or_else(|| info.get_fullname().split('.').next().unwrap_or("Device").to_string());
                        let kind = info.get_property_val_str("kind").unwrap_or("device").to_string();
                        peers.lock().unwrap().insert(
                            info.get_fullname().to_string(),
                            Peer { id, name, kind, host: addr.to_string(), v1_port: info.get_port(), v2_port: if pv >= 2 { p2 } else { None } },
                        );
                    }
                    ServiceEvent::ServiceRemoved(_, fullname) => {
                        peers.lock().unwrap().remove(&fullname);
                    }
                    _ => {}
                }
            }
        });
    }
    Some(Discovery { _daemon: daemon, peers })
}
