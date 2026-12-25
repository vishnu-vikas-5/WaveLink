//! Choosing v1 or v2 over the v1 port (52341), as in protocol-v2.md section 2.

use crate::{Error, Result};
use serde::{Deserialize, Serialize};
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::time::{Duration, Instant};

const V1_MAGIC: u32 = 0x4145_5448;
const V1_HELLO: u8 = 0x01;
const BANNER: &[u8] = b"AETHERLINK_NAME:";

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct V1Hello {
    pub device_id: String,
    pub device_name: String,
    pub device_type: String,
    pub protocol_version: u32,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub v2_port: Option<u16>,
}

pub fn v1_frame(msg_type: u8, payload: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(8 + payload.len());
    v.extend_from_slice(&V1_MAGIC.to_be_bytes());
    v.push(1);
    v.push(msg_type);
    v.extend_from_slice(&(payload.len() as u16).to_be_bytes());
    v.extend_from_slice(payload);
    v
}

pub enum Choice {
    /// Peer speaks v2 on this port.
    V2(u16),
    /// Peer is v1 (old app). The open connection can carry on with v1 frames.
    V1(TcpStream),
}

/// Ask a peer on its v1 port whether it speaks v2.
pub fn probe(addr: SocketAddr, me: &V1Hello) -> Result<Choice> {
    let mut s = TcpStream::connect_timeout(&addr, Duration::from_secs(4))?;
    s.set_nodelay(true)?;
    // Old Android receivers send a text banner first; skip it if it comes.
    s.set_read_timeout(Some(Duration::from_millis(300)))?;
    let mut pending: Vec<u8> = Vec::new();
    let mut one = [0u8; 1];
    let mut buf = [0u8; 256];
    if let Ok(n) = s.read(&mut buf) {
        pending.extend_from_slice(&buf[..n]);
        if pending.starts_with(BANNER) || BANNER.starts_with(&pending) {
            while !pending.contains(&b'\n') && pending.len() < 256 {
                match s.read(&mut one) {
                    Ok(1) => pending.push(one[0]),
                    _ => break,
                }
            }
            if let Some(p) = pending.iter().position(|b| *b == b'\n') {
                pending.drain(..=p);
            }
        }
    }
    s.write_all(&v1_frame(V1_HELLO, &serde_json::to_vec(me)?))?;
    let deadline = Instant::now() + Duration::from_secs(2);
    s.set_read_timeout(Some(Duration::from_millis(200)))?;
    loop {
        if pending.len() >= 8 {
            let magic = u32::from_be_bytes([pending[0], pending[1], pending[2], pending[3]]);
            if magic != V1_MAGIC {
                return Err(Error::protocol("peer on v1 port sent something unexpected"));
            }
            let len = u16::from_be_bytes([pending[6], pending[7]]) as usize;
            if pending.len() >= 8 + len {
                if pending[5] == V1_HELLO {
                    let h: V1Hello = serde_json::from_slice(&pending[8..8 + len])?;
                    if h.protocol_version >= 2 {
                        if let Some(p) = h.v2_port {
                            return Ok(Choice::V2(p));
                        }
                    }
                }
                s.set_read_timeout(None)?;
                return Ok(Choice::V1(s));
            }
        }
        if Instant::now() > deadline {
            // Old Mac receivers ignore HELLO: treat silence as v1.
            s.set_read_timeout(None)?;
            return Ok(Choice::V1(s));
        }
        match s.read(&mut buf) {
            Ok(0) => return Err(Error::Closed),
            Ok(n) => pending.extend_from_slice(&buf[..n]),
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(e) => return Err(e.into()),
        }
    }
}

/// For apps that only speak v2 (Windows): answer HELLO on the v1 port so v2 peers can find
/// the v2 port; close anything else, since a v1 transfer cannot be received here.
pub fn serve_v1_hello(listener: TcpListener, me: V1Hello) {
    for stream in listener.incoming().flatten() {
        let me = me.clone();
        std::thread::spawn(move || {
            let _ = answer_one(stream, &me);
        });
    }
}

fn answer_one(mut s: TcpStream, me: &V1Hello) -> Result<()> {
    s.set_read_timeout(Some(Duration::from_secs(5)))?;
    let mut h = [0u8; 8];
    s.read_exact(&mut h)?;
    if u32::from_be_bytes([h[0], h[1], h[2], h[3]]) != V1_MAGIC || h[5] != V1_HELLO {
        return Ok(());
    }
    let len = u16::from_be_bytes([h[6], h[7]]) as usize;
    let mut p = vec![0u8; len];
    s.read_exact(&mut p)?;
    s.write_all(&v1_frame(V1_HELLO, &serde_json::to_vec(me)?))?;
    Ok(())
}
