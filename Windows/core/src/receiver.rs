//! v2 receiver: accepts TLS connections, pairs, checks space, writes chunks durably, verifies.

use crate::conn::Conn;
use crate::frame::{self, t};
use crate::identity::Identity;
use crate::messages::*;
use crate::sas;
use crate::storage::{self, PartFile};
use crate::trust::{TrustState, TrustStore, TrustedDevice};
use crate::{Error, Result, ACK_INTERVAL, MAX_CHUNK, MIN_CHUNK};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// What the app's UI decides or is told. All methods may be called from network threads.
pub trait ReceiverHooks: Send + Sync {
    /// The 6-digit PIN currently shown on this device's screen.
    fn current_pin(&self) -> String;
    /// Show `code` and ask the user whether it matches the other screen.
    fn confirm_pairing(&self, peer_name: &str, code: &str) -> bool;
    /// Ask whether to accept this transfer (or auto-accept for trusted devices).
    fn accept_offer(&self, peer_name: &str, offer: &Offer) -> bool;
    fn on_progress(&self, _transfer_id: &str, _received: u64, _total: u64) {}
    fn on_file_saved(&self, _transfer_id: &str, _path: &Path) {}
    /// A clear, user-facing problem (for example not enough space).
    fn on_problem(&self, _transfer_id: &str, _message: &str) {}
    fn on_busy(&self, _busy: bool) {}
    /// Return true to stop this incoming transfer: the sender is told (CANCEL) and the partial files are deleted.
    fn should_cancel(&self, _transfer_id: &str) -> bool {
        false
    }
}

pub struct DeviceInfo {
    pub device_id: String,
    pub device_name: String,
    pub device_type: String,
}

pub struct Receiver {
    pub dir: PathBuf,
    pub me: DeviceInfo,
    pub identity: Arc<Identity>,
    pub trust: Arc<TrustStore>,
    pub hooks: Arc<dyn ReceiverHooks>,
    tls: Arc<rustls::ServerConfig>,
    stop: AtomicBool,
}

const IDLE: Duration = Duration::from_secs(120);

impl Receiver {
    pub fn new(
        dir: PathBuf,
        me: DeviceInfo,
        identity: Arc<Identity>,
        trust: Arc<TrustStore>,
        hooks: Arc<dyn ReceiverHooks>,
    ) -> Result<Arc<Self>> {
        std::fs::create_dir_all(&dir)?;
        storage::cleanup_stale(&dir, Duration::from_secs(7 * 24 * 3600));
        let tls = crate::tls::server_config(&identity)?;
        Ok(Arc::new(Receiver { dir, me, identity, trust, hooks, tls, stop: AtomicBool::new(false) }))
    }

    /// Accept connections until `stop()`. One thread per connection.
    pub fn serve(self: &Arc<Self>, listener: TcpListener) {
        for stream in listener.incoming() {
            if self.stop.load(Ordering::SeqCst) {
                break;
            }
            let Ok(stream) = stream else { continue };
            let me = Arc::clone(self);
            let _ = std::thread::Builder::new().name("wl-rx-conn".into()).spawn(move || {
                let _ = me.handle(stream);
            });
        }
    }

    pub fn stop(&self) {
        self.stop.store(true, Ordering::SeqCst);
    }

    fn handle(&self, stream: TcpStream) -> Result<()> {
        let mut c = Conn::accept(stream, Arc::clone(&self.tls))?;
        let hello: Hello = c.recv_json(t::HELLO, Duration::from_secs(10))?;
        if hello.protocol_version < 2 {
            c.send_error("protocol", "v2 required on this port");
            return Err(Error::protocol("peer is not v2"));
        }
        let peer_fp = c.peer_fp_hex();
        let state = self.trust.check(&hello.device_id, &peer_fp);
        if state == TrustState::IdentityChanged {
            c.send_error("identity_changed", "this device's identity changed since pairing");
            self.hooks.on_problem("", "A device you paired with now has a different identity. It was refused. Remove it from trusted devices and pair again if this is expected.");
            return Err(Error::IdentityChanged);
        }
        c.send_json(
            t::HELLO,
            &Hello {
                device_id: self.me.device_id.clone(),
                device_name: self.me.device_name.clone(),
                device_type: self.me.device_type.clone(),
                protocol_version: 2,
                capabilities: vec!["resume".into()],
                max_chunk: MAX_CHUNK,
                max_connections: 1,
                paired: Some(state == TrustState::Trusted),
            },
        )?;

        let mut trusted = state == TrustState::Trusted;
        let mut attempts = 0;
        loop {
            let f = c.recv(IDLE)?;
            match f.msg_type {
                t::PAIR_REQ => {
                    let req: PairReq = serde_json::from_slice(&f.payload)?;
                    attempts += 1;
                    if !constant_time_eq(req.pin.trim().as_bytes(), self.hooks.current_pin().as_bytes()) {
                        c.send_json(t::PAIR_RESP, &PairResp { accepted: false, reason: Some("bad_pin".into()) })?;
                        if attempts >= 3 {
                            return Err(Error::PairingFailed);
                        }
                        continue;
                    }
                    let code = sas::verification_code(&self.identity.fingerprint(), &c.peer_fp);
                    if self.hooks.confirm_pairing(&hello.device_name, &code) {
                        self.trust.add(TrustedDevice {
                            device_id: hello.device_id.clone(),
                            device_name: hello.device_name.clone(),
                            fingerprint: peer_fp.clone(),
                        })?;
                        trusted = true;
                        c.send_json(t::PAIR_RESP, &PairResp { accepted: true, reason: None })?;
                    } else {
                        c.send_json(t::PAIR_RESP, &PairResp { accepted: false, reason: Some("not_confirmed".into()) })?;
                        return Err(Error::PairingFailed);
                    }
                }
                t::OFFER => {
                    if !trusted {
                        c.send_json(
                            t::OFFER_RESP,
                            &OfferResp {
                                transfer_id: String::new(),
                                accepted: false,
                                reason: Some("not_paired".into()),
                                files: vec![],
                                needed_bytes: None,
                                free_bytes: None,
                            },
                        )?;
                        return Err(Error::PairingFailed);
                    }
                    let offer: Offer = serde_json::from_slice(&f.payload)?;
                    return self.run_transfer(c, &hello, &peer_fp, offer);
                }
                t::PING => c.send(t::PONG, &[])?,
                t::JOIN => {
                    c.send_error("unsupported", "parallel connections are not enabled on this device");
                    return Ok(());
                }
                _ => {
                    c.send_error("protocol", "unexpected message");
                    return Err(Error::protocol("unexpected message before OFFER"));
                }
            }
        }
    }

    fn refuse(c: &mut Conn, offer: &Offer, reason: &str, needed: Option<u64>, free: Option<u64>) -> Result<()> {
        c.send_json(
            t::OFFER_RESP,
            &OfferResp {
                transfer_id: offer.transfer_id.clone(),
                accepted: false,
                reason: Some(reason.into()),
                files: vec![],
                needed_bytes: needed,
                free_bytes: free,
            },
        )
    }

    fn run_transfer(&self, mut c: Conn, hello: &Hello, peer_fp: &str, offer: Offer) -> Result<()> {
        let cs = offer.chunk_size;
        let tid_ok = offer.transfer_id.len() == 32 && offer.transfer_id.bytes().all(|b| b.is_ascii_hexdigit());
        if !(MIN_CHUNK..=MAX_CHUNK).contains(&cs) || !cs.is_power_of_two() || !tid_ok || offer.files.is_empty() {
            c.send_error("protocol", "bad offer");
            return Err(Error::protocol("bad offer"));
        }
        if !self.hooks.accept_offer(&hello.device_name, &offer) {
            Self::refuse(&mut c, &offer, "declined", None, None)?;
            return Ok(());
        }

        // Free space BEFORE accepting: remaining bytes + margin.
        let remaining: u64 = offer
            .files
            .iter()
            .map(|f| PartFile::remaining_if_opened(&self.dir, &offer.transfer_id, peer_fp, f, cs))
            .sum();
        let needed = remaining + storage::safety_margin(&self.dir);
        let free = storage::free_space(&self.dir);
        if free < needed {
            Self::refuse(&mut c, &offer, "no_space", Some(needed), Some(free))?;
            self.hooks.on_problem(&offer.transfer_id, &no_space_message(needed, free));
            return Ok(());
        }

        let mut parts: Vec<PartFile> = Vec::new();
        for f in &offer.files {
            match PartFile::open(&self.dir, &offer.transfer_id, peer_fp, f, cs) {
                Ok(p) => parts.push(p),
                Err(Error::NoSpace { .. }) => {
                    for p in parts.into_iter().filter(|p| !p.resumed) {
                        p.discard();
                    }
                    let free = storage::free_space(&self.dir);
                    Self::refuse(&mut c, &offer, "no_space", Some(needed), Some(free))?;
                    self.hooks.on_problem(&offer.transfer_id, &no_space_message(needed, free));
                    return Ok(());
                }
                Err(e) => return Err(e),
            }
        }
        let files: Vec<FileMissing> =
            parts.iter().zip(&offer.files).map(|(p, f)| FileMissing { index: f.index, missing: p.map.missing() }).collect();
        c.send_json(
            t::OFFER_RESP,
            &OfferResp {
                transfer_id: offer.transfer_id.clone(),
                accepted: true,
                reason: None,
                files,
                needed_bytes: None,
                free_bytes: None,
            },
        )?;

        self.hooks.on_busy(true);
        let mut parts: Vec<Option<PartFile>> = parts.into_iter().map(Some).collect();
        let result = self.receive_loop(&mut c, &offer, &mut parts);
        // Whatever happened, make what we have durable so a resume can continue.
        for p in parts.iter_mut().flatten() {
            let _ = p.flush();
        }
        self.hooks.on_busy(false);
        match &result {
            Ok(()) | Err(Error::Cancelled) => c.close(),
            Err(Error::NoSpace { .. }) => {
                let msg = "The receiving device ran out of space during the transfer. Free up space and send again; it will continue where it stopped.";
                self.hooks.on_problem(&offer.transfer_id, msg);
                c.send_error("no_space", msg);
            }
            Err(_) => {}
        }
        result
    }

    fn receive_loop(&self, c: &mut Conn, offer: &Offer, parts: &mut [Option<PartFile>]) -> Result<()> {
        let total: u64 = offer.total_size;
        let index_of = |file: u32| offer.files.iter().position(|f| f.index == file);
        let mut since_flush = vec![0u64; parts.len()];
        let mut conn_bytes: u64 = 0;
        let mut conn_unflushed: u64 = 0;
        let mut last_progress = Instant::now();
        let base: u64 = parts.iter().flatten().map(|p| p.map.done_bytes()).sum();
        let mut received_now: u64 = 0;

        loop {
            let f = c.recv(IDLE)?;
            match f.msg_type {
                t::DATA => {
                    if self.hooks.should_cancel(&offer.transfer_id) {
                        let _ = c.send_json(t::CANCEL, &serde_json::json!({"transferId": offer.transfer_id, "reason": "cancelled"}));
                        for p in parts.iter_mut() {
                            if let Some(p) = p.take() {
                                p.discard();
                            }
                        }
                        // Keep reading until the sender hangs up: closing now could abort the
                        // connection (Windows does) before the sender reads CANCEL, and it would retry.
                        let until = std::time::Instant::now() + Duration::from_secs(5);
                        while let Some(left) = until.checked_duration_since(std::time::Instant::now()) {
                            if c.recv(left).is_err() {
                                break;
                            }
                        }
                        return Err(Error::Cancelled);
                    }
                    let (file, offset, crc) = frame::decode_data_header(&f.payload)?;
                    let i = index_of(file).ok_or_else(|| Error::protocol("unknown file index"))?;
                    let data = &f.payload[frame::DATA_HEADER_LEN..];
                    let Some(part) = parts[i].as_mut() else { continue };
                    if frame::crc32c(data) != crc {
                        c.send_json(
                            t::NACK,
                            &Nack { file, offset, length: data.len() as u64, reason: "crc".into() },
                        )?;
                        continue;
                    }
                    part.write_chunk(offset, data, crc)?;
                    part.advance_hash()?;
                    since_flush[i] += data.len() as u64;
                    conn_unflushed += data.len() as u64;
                    received_now += data.len() as u64;
                    if since_flush[i] >= ACK_INTERVAL {
                        part.flush()?;
                        since_flush[i] = 0;
                        conn_bytes += conn_unflushed;
                        conn_unflushed = 0;
                        c.send_json(t::ACK, &Ack { file, durable: part.map.done_bytes(), conn: conn_bytes })?;
                    }
                    if last_progress.elapsed() > Duration::from_millis(250) {
                        last_progress = Instant::now();
                        self.hooks.on_progress(&offer.transfer_id, base + received_now, total);
                    }
                }
                t::FILE_END => {
                    let end: FileEnd = serde_json::from_slice(&f.payload)?;
                    let i = index_of(end.file).ok_or_else(|| Error::protocol("unknown file index"))?;
                    let Some(part) = parts[i].as_mut() else {
                        c.send_json(t::FILE_RESULT, &FileResult { file: end.file, ok: true, missing: vec![], reason: None })?;
                        continue;
                    };
                    part.flush()?;
                    since_flush[i] = 0;
                    conn_bytes += conn_unflushed;
                    conn_unflushed = 0;
                    c.send_json(t::ACK, &Ack { file: end.file, durable: part.map.done_bytes(), conn: conn_bytes })?;
                    if !part.map.complete() {
                        let missing = part.map.missing();
                        c.send_json(t::FILE_RESULT, &FileResult { file: end.file, ok: false, missing, reason: None })?;
                        continue;
                    }
                    let got = part.hash_hex_with(&mut || c.send(t::PING, &[]))?;
                    if got.eq_ignore_ascii_case(&end.sha256) {
                        let path = parts[i].take().unwrap().finish()?;
                        self.hooks.on_file_saved(&offer.transfer_id, &path);
                        c.send_json(t::FILE_RESULT, &FileResult { file: end.file, ok: true, missing: vec![], reason: None })?;
                    } else {
                        let bad = part.recheck_crcs()?;
                        if bad.is_empty() {
                            parts[i].take().unwrap().discard();
                            self.hooks.on_problem(&offer.transfer_id, "The file changed on the other device while it was being sent. Send it again.");
                            c.send_json(
                                t::FILE_RESULT,
                                &FileResult { file: end.file, ok: false, missing: vec![], reason: Some("source_changed".into()) },
                            )?;
                        } else {
                            let missing = part.map.missing();
                            c.send_json(t::FILE_RESULT, &FileResult { file: end.file, ok: false, missing, reason: None })?;
                        }
                    }
                }
                t::DONE => {
                    self.hooks.on_progress(&offer.transfer_id, total, total);
                    return Ok(());
                }
                t::CANCEL => {
                    // The sender stopped on purpose: delete what arrived, so nothing half-done is left.
                    for p in parts.iter_mut() {
                        if let Some(p) = p.take() {
                            p.discard();
                        }
                    }
                    self.hooks.on_problem(&offer.transfer_id, "The other device cancelled the transfer.");
                    return Err(Error::Cancelled);
                }
                t::PING => c.send(t::PONG, &[])?,
                t::PONG => {}
                t::ERROR => {
                    let e: ErrorMsg = serde_json::from_slice(&f.payload)?;
                    return Err(Error::Refused { code: e.code, message: e.message });
                }
                _ => {
                    c.send_error("protocol", "unexpected message");
                    return Err(Error::protocol("unexpected message"));
                }
            }
        }
    }
}

pub fn no_space_message(needed: u64, free: u64) -> String {
    format!(
        "Not enough free space. This transfer needs {:.1} GB (including a safety margin) and {:.1} GB is free. Free up space and send again.",
        needed as f64 / 1e9,
        free as f64 / 1e9
    )
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}
