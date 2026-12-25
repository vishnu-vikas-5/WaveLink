//! v2 sender: connects, pairs if needed, offers, streams chunks with a window, resumes.

use crate::conn::{Conn, Frame};
use crate::frame::{self, t};
use crate::identity::Identity;
use crate::messages::*;
use crate::sas;
use crate::source::Source;
use crate::trust::{TrustState, TrustStore, TrustedDevice};
use crate::{Error, Result, DEFAULT_CHUNK, MAX_CHUNK, MIN_CHUNK, SEND_WINDOW};
use crossbeam_channel::bounded;
use rand::RngCore;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub trait SenderHooks: Send + Sync {
    /// Show the verification code; return true when the user confirms it matches.
    fn confirm_pairing(&self, _peer_name: &str, _code: &str) -> bool {
        false
    }
    fn on_progress(&self, _sent_durable: u64, _total: u64) {}
}

pub struct NoHooks;
impl SenderHooks for NoHooks {}

/// Test-only faults, to prove resume and corruption handling work.
#[derive(Default, Clone)]
pub struct Faults {
    /// Drop the TCP connection (no TLS goodbye) after this many DATA payload bytes.
    pub abort_after_bytes: Option<u64>,
    /// Flip one byte of this chunk (after computing its CRC) the first time it is sent.
    pub corrupt_chunk: Option<u64>,
}

#[derive(Clone)]
pub struct SendOptions {
    pub chunk_size: u32,
    /// Reuse to resume an earlier transfer of the same sources.
    pub transfer_id: Option<String>,
    /// PIN shown on the receiver, needed only for first pairing.
    pub pin: Option<String>,
    pub device_id: String,
    pub device_name: String,
    pub device_type: String,
    pub faults: Faults,
    pub connect_timeout: Duration,
    /// Set to true to stop: the sender tells the receiver (CANCEL), which deletes the partial files.
    pub cancel: Option<Arc<AtomicBool>>,
}

impl Default for SendOptions {
    fn default() -> Self {
        SendOptions {
            chunk_size: DEFAULT_CHUNK,
            transfer_id: None,
            pin: None,
            device_id: "unknown".into(),
            device_name: "WaveLink".into(),
            device_type: "windows".into(),
            faults: Faults::default(),
            connect_timeout: Duration::from_secs(5),
            cancel: None,
        }
    }
}

#[derive(Debug, Default, Clone)]
pub struct SendStats {
    pub transfer_id: String,
    pub data_bytes_sent: u64,
    pub resent_chunks: u64,
    pub nacks: u64,
    pub skipped_bytes: u64,
    pub elapsed: Duration,
}

pub fn new_transfer_id() -> String {
    let mut b = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut b);
    hex::encode(b)
}

const IDLE: Duration = Duration::from_secs(120);

pub fn send(
    addr: SocketAddr,
    identity: &Identity,
    trust: &TrustStore,
    sources: &[Arc<dyn Source>],
    opts: &SendOptions,
    hooks: &dyn SenderHooks,
) -> Result<SendStats> {
    let cs = opts.chunk_size;
    if !(MIN_CHUNK..=MAX_CHUNK).contains(&cs) || !cs.is_power_of_two() {
        return Err(Error::protocol("chunk size must be a power of two from 1 to 4 MiB"));
    }
    let started = Instant::now();
    let cfg = crate::tls::client_config(identity)?;
    let mut c = Conn::connect(addr, cfg, opts.connect_timeout)?;
    c.send_json(
        t::HELLO,
        &Hello {
            device_id: opts.device_id.clone(),
            device_name: opts.device_name.clone(),
            device_type: opts.device_type.clone(),
            protocol_version: 2,
            capabilities: vec!["resume".into()],
            max_chunk: MAX_CHUNK,
            max_connections: 1,
            paired: None,
        },
    )?;
    let peer: Hello = c.recv_json(t::HELLO, Duration::from_secs(10))?;
    let peer_fp = c.peer_fp_hex();
    let my_view = trust.check(&peer.device_id, &peer_fp);
    if my_view == TrustState::IdentityChanged {
        return Err(Error::IdentityChanged);
    }
    if !(my_view == TrustState::Trusted && peer.paired == Some(true)) {
        let pin = opts.pin.clone().ok_or(Error::PairingFailed)?;
        c.send_json(t::PAIR_REQ, &PairReq { pin })?;
        let code = sas::verification_code(&identity.fingerprint(), &c.peer_fp);
        let local_ok = hooks.confirm_pairing(&peer.device_name, &code);
        let resp: PairResp = c.recv_json(t::PAIR_RESP, Duration::from_secs(120))?;
        if !resp.accepted || !local_ok {
            return Err(Error::PairingFailed);
        }
        trust.add(TrustedDevice { device_id: peer.device_id.clone(), device_name: peer.device_name.clone(), fingerprint: peer_fp })?;
    }

    let transfer_id = opts.transfer_id.clone().unwrap_or_else(new_transfer_id);
    let files: Vec<OfferFile> = sources
        .iter()
        .enumerate()
        .map(|(i, s)| OfferFile { index: i as u32, name: s.name().to_string(), size: s.size(), modified: s.modified() })
        .collect();
    let total: u64 = files.iter().map(|f| f.size).sum();
    c.send_json(
        t::OFFER,
        &Offer { transfer_id: transfer_id.clone(), chunk_size: cs, files: files.clone(), total_size: total, join_token: None },
    )?;
    let resp: OfferResp = c.recv_json(t::OFFER_RESP, Duration::from_secs(300))?;
    if !resp.accepted {
        let reason = resp.reason.unwrap_or_else(|| "declined".into());
        if reason == "no_space" {
            return Err(Error::NoSpace { needed: resp.needed_bytes.unwrap_or(0), free: resp.free_bytes.unwrap_or(0) });
        }
        return Err(Error::Refused { code: reason.clone(), message: reason });
    }

    let mut st = SendStats { transfer_id: transfer_id.clone(), ..Default::default() };
    let mut w = Window { sent_conn: 0, acked_conn: 0, durable: vec![0; files.len()], total };
    for (i, src) in sources.iter().enumerate() {
        let missing = resp.files.iter().find(|m| m.index == i as u32).map(|m| m.missing.clone()).unwrap_or_default();
        let missing_bytes: u64 = missing.iter().map(|r| r[1] - r[0]).sum();
        st.skipped_bytes += src.size() - missing_bytes;
        send_file(&mut c, i as u32, Arc::clone(src), cs, missing, opts, hooks, &mut st, &mut w)?;
    }
    c.send_json(t::DONE, &Done { transfer_id })?;
    // Give the receiver a moment to read DONE before we close.
    let _ = c.recv(Duration::from_secs(5));
    c.close();
    st.elapsed = started.elapsed();
    Ok(st)
}

struct Window {
    sent_conn: u64,
    acked_conn: u64,
    durable: Vec<u64>,
    total: u64,
}

enum Event {
    Result(FileResult),
}

/// Handle one incoming frame during sending. Returns a FILE_RESULT if that is what came.
fn on_frame(
    f: Frame,
    file: u32,
    resend: &mut BTreeMap<u64, u64>,
    st: &mut SendStats,
    w: &mut Window,
    hooks: &dyn SenderHooks,
    c: &mut Conn,
) -> Result<Option<Event>> {
    match f.msg_type {
        t::ACK => {
            let a: Ack = serde_json::from_slice(&f.payload)?;
            w.acked_conn = w.acked_conn.max(a.conn);
            if let Some(d) = w.durable.get_mut(a.file as usize) {
                *d = (*d).max(a.durable);
            }
            hooks.on_progress(w.durable.iter().sum(), w.total);
        }
        t::NACK => {
            let n: Nack = serde_json::from_slice(&f.payload)?;
            st.nacks += 1;
            if n.file == file {
                resend.insert(n.offset, n.length);
            }
            // A NACKed chunk was never written; it will not be acked, so free its window space.
            w.acked_conn += n.length;
        }
        t::FILE_RESULT => return Ok(Some(Event::Result(serde_json::from_slice(&f.payload)?))),
        t::PING => c.send(t::PONG, &[])?,
        t::PONG => {}
        t::ERROR => {
            let e: ErrorMsg = serde_json::from_slice(&f.payload)?;
            return Err(Error::Refused { code: e.code, message: e.message });
        }
        t::CANCEL => return Err(Error::Cancelled),
        _ => return Err(Error::protocol("unexpected message while sending")),
    }
    Ok(None)
}

#[allow(clippy::too_many_arguments)]
fn send_file(
    c: &mut Conn,
    file: u32,
    src: Arc<dyn Source>,
    cs: u32,
    missing: Vec<[u64; 2]>,
    opts: &SendOptions,
    hooks: &dyn SenderHooks,
    st: &mut SendStats,
    w: &mut Window,
) -> Result<()> {
    let size = src.size();
    let full = missing.len() == 1 && missing[0] == [0, size];

    // Reader thread: reads the missing chunks in order (prefetching) and, when sending the
    // whole file, hashes as it goes. Otherwise a second thread hashes the whole source.
    let (chunk_tx, chunk_rx) = bounded::<std::io::Result<(u64, Vec<u8>)>>(8);
    let (hash_tx, hash_rx) = bounded::<std::io::Result<String>>(1);
    {
        let src = Arc::clone(&src);
        let ranges = missing.clone();
        let hash_tx = hash_tx.clone();
        std::thread::Builder::new().name("wl-tx-read".into()).spawn(move || {
            let mut hasher = Sha256::new();
            let mut hashed: u64 = 0;
            for r in ranges {
                let mut off = r[0];
                while off < r[1] {
                    let len = ((r[1] - off).min(cs as u64)) as usize;
                    let mut buf = vec![0u8; len];
                    if let Err(e) = src.read_exact_at(off, &mut buf) {
                        let _ = chunk_tx.send(Err(e));
                        return;
                    }
                    if full && off == hashed {
                        hasher.update(&buf);
                        hashed += len as u64;
                    }
                    if chunk_tx.send(Ok((off, buf))).is_err() {
                        return;
                    }
                    off += len as u64;
                }
            }
            if full {
                let _ = hash_tx.send(Ok(hex::encode(hasher.finalize())));
            }
        })?;
    }
    if !full {
        let src = Arc::clone(&src);
        let hash_tx = hash_tx.clone();
        std::thread::Builder::new().name("wl-tx-hash".into()).spawn(move || {
            let _ = hash_tx.send(hash_source(&*src));
        })?;
    }
    drop(hash_tx);

    let mut resend: BTreeMap<u64, u64> = BTreeMap::new();
    let mut corrupted_once = false;
    let mut last_ping = Instant::now();

    let mut send_chunk = |c: &mut Conn, off: u64, data: &[u8], st: &mut SendStats, w: &mut Window| -> Result<()> {
        if opts.cancel.as_ref().is_some_and(|f| f.load(Ordering::Relaxed)) {
            let _ = c.send_json(t::CANCEL, &serde_json::json!({"transferId": st.transfer_id, "reason": "cancelled"}));
            // Read until the receiver hangs up, so our close does not reset the connection
            // before it has read CANCEL (unread data turns a close into a reset).
            let until = Instant::now() + Duration::from_secs(5);
            while let Some(left) = until.checked_duration_since(Instant::now()) {
                if c.recv(left).is_err() {
                    break;
                }
            }
            return Err(Error::Cancelled);
        }
        let crc = frame::crc32c(data);
        let idx = off / cs as u64;
        let h = frame::encode_data_header(file, off, crc);
        if opts.faults.corrupt_chunk == Some(idx) && !corrupted_once {
            corrupted_once = true;
            let mut bad = data.to_vec();
            bad[0] ^= 0xFF;
            c.send_parts(t::DATA, &[&h, &bad])?;
        } else {
            c.send_parts(t::DATA, &[&h, data])?;
        }
        st.data_bytes_sent += data.len() as u64;
        w.sent_conn += data.len() as u64;
        if let Some(limit) = opts.faults.abort_after_bytes {
            if st.data_bytes_sent >= limit {
                c.kill();
                return Err(Error::Closed);
            }
        }
        Ok(())
    };

    // 1. Stream every missing chunk.
    for item in chunk_rx.iter() {
        let (off, data) = item?;
        // Wait while the window is full.
        while w.sent_conn - w.acked_conn.min(w.sent_conn) >= SEND_WINDOW {
            let f = c.recv(IDLE)?;
            if let Some(Event::Result(_)) = on_frame(f, file, &mut resend, st, w, hooks, c)? {
                return Err(Error::protocol("early FILE_RESULT"));
            }
        }
        while let Some(f) = c.try_recv()? {
            on_frame(f, file, &mut resend, st, w, hooks, c)?;
        }
        while let Some((roff, rlen)) = resend.pop_first() {
            let mut buf = vec![0u8; rlen as usize];
            src.read_exact_at(roff, &mut buf)?;
            st.resent_chunks += 1;
            send_chunk(c, roff, &buf, st, w)?;
        }
        send_chunk(c, off, &data, st, w)?;
        last_ping = Instant::now();
    }

    // 2. Finish: FILE_END, then answer what the receiver still needs until it says ok.
    let sha = loop {
        match hash_rx.recv_timeout(Duration::from_secs(5)) {
            Ok(h) => break h?,
            Err(crossbeam_channel::RecvTimeoutError::Timeout) => {
                // Hashing a big file after a resume; keep the connection alive meanwhile.
                while let Some(f) = c.try_recv()? {
                    on_frame(f, file, &mut resend, st, w, hooks, c)?;
                }
                if last_ping.elapsed() > Duration::from_secs(10) {
                    c.send(t::PING, &[])?;
                    last_ping = Instant::now();
                }
            }
            Err(_) => return Err(Error::protocol("hash thread failed")),
        }
    };
    loop {
        while let Some((roff, rlen)) = resend.pop_first() {
            let mut buf = vec![0u8; rlen as usize];
            src.read_exact_at(roff, &mut buf)?;
            st.resent_chunks += 1;
            send_chunk(c, roff, &buf, st, w)?;
        }
        c.send_json(t::FILE_END, &FileEnd { file, sha256: sha.clone() })?;
        let result = loop {
            let f = c.recv(Duration::from_secs(600))?;
            if let Some(Event::Result(r)) = on_frame(f, file, &mut resend, st, w, hooks, c)? {
                break r;
            }
        };
        if result.ok {
            return Ok(());
        }
        if result.reason.as_deref() == Some("source_changed") {
            return Err(Error::SourceChanged);
        }
        for r in result.missing {
            let mut off = r[0];
            while off < r[1] {
                let len = (r[1] - off).min(cs as u64);
                resend.insert(off, len);
                off += len;
            }
        }
        if resend.is_empty() {
            return Err(Error::protocol("receiver rejected the file without saying why"));
        }
    }
}

pub fn hash_source(src: &dyn Source) -> std::io::Result<String> {
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 4 * 1024 * 1024];
    let mut off = 0u64;
    while off < src.size() {
        let len = ((src.size() - off).min(buf.len() as u64)) as usize;
        src.read_exact_at(off, &mut buf[..len])?;
        h.update(&buf[..len]);
        off += len as u64;
    }
    Ok(hex::encode(h.finalize()))
}

/// Keep trying (for example while Wi-Fi drops) with the same transfer ID, so each attempt
/// resumes where the receiver's range map says it stopped.
pub fn send_with_retry(
    addr: SocketAddr,
    identity: &Identity,
    trust: &TrustStore,
    sources: &[Arc<dyn Source>],
    opts: &SendOptions,
    hooks: &dyn SenderHooks,
    attempts: u32,
    pause: Duration,
) -> Result<SendStats> {
    let mut o = opts.clone();
    o.transfer_id = Some(o.transfer_id.clone().unwrap_or_else(new_transfer_id));
    let mut last = Error::Closed;
    for n in 0..attempts {
        match send(addr, identity, trust, sources, &o, hooks) {
            Ok(s) => return Ok(s),
            Err(e @ (Error::Io(_) | Error::Closed | Error::Timeout | Error::Tls(_))) => {
                last = e;
                // Only the first attempt is allowed to inject faults.
                o.faults = Faults::default();
                if n + 1 < attempts {
                    std::thread::sleep(pause);
                }
            }
            Err(e) => return Err(e),
        }
    }
    Err(last)
}
