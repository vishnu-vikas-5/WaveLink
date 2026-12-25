//! Speed test (see /protocol/speedtest.md): generated data, receiver-measured.

use rand::RngCore;
use std::io::{Read, Write};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub const PORT: u16 = 52344;
const MAGIC: &[u8; 8] = b"WLSPEED1";

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SpeedResult {
    pub bytes: u64,
    pub micros: u64,
}

impl SpeedResult {
    pub fn mb_per_s(&self) -> f64 {
        if self.micros == 0 {
            0.0
        } else {
            self.bytes as f64 / (self.micros as f64 / 1e6) / 1e6
        }
    }
    pub fn minutes_for_20gb(&self) -> f64 {
        let m = self.mb_per_s();
        if m <= 0.0 {
            f64::INFINITY
        } else {
            20e9 / (m * 1e6) / 60.0
        }
    }
    pub fn verdict(&self) -> String {
        if self.mb_per_s() <= 0.0 {
            return "No data arrived. Target 20 min: FAIL.".into();
        }
        let mins = self.minutes_for_20gb();
        format!(
            "At this speed, 20 GB takes {:.1} minutes. Target 20 min: {}.",
            mins,
            if mins <= 20.0 { "PASS" } else { "FAIL" }
        )
    }
}

pub fn run(addr: SocketAddr, seconds: u32, mut progress: impl FnMut(f64, f64)) -> std::io::Result<SpeedResult> {
    let secs = seconds.clamp(1, 60);
    let mut s = TcpStream::connect_timeout(&addr, Duration::from_secs(5))?;
    s.set_read_timeout(Some(Duration::from_secs(10)))?;
    let mut hdr = Vec::with_capacity(16);
    hdr.extend_from_slice(MAGIC);
    hdr.extend_from_slice(&secs.to_be_bytes());
    hdr.extend_from_slice(&0u32.to_be_bytes());
    s.write_all(&hdr)?;
    let mut ready = [0u8; 8];
    s.read_exact(&mut ready)?;
    if &ready != MAGIC {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, "peer is not a speed test receiver"));
    }
    s.set_read_timeout(Some(Duration::from_secs(30)))?;
    let mut payload = vec![0u8; 1 << 20];
    rand::thread_rng().fill_bytes(&mut payload);
    let start = Instant::now();
    let end = start + Duration::from_secs(secs as u64);
    let mut sent = 0u64;
    let mut next = start + Duration::from_secs(1);
    while Instant::now() < end {
        s.write_all(&payload)?;
        sent += payload.len() as u64;
        let now = Instant::now();
        if now >= next {
            let el = (now - start).as_secs_f64();
            progress(el, sent as f64 / el / 1e6);
            next += Duration::from_secs(1);
        }
    }
    s.shutdown(Shutdown::Write)?;
    let mut r = [0u8; 16];
    s.read_exact(&mut r)?;
    Ok(SpeedResult {
        bytes: u64::from_be_bytes(r[0..8].try_into().unwrap()),
        micros: u64::from_be_bytes(r[8..16].try_into().unwrap()),
    })
}

/// Receiver: one test at a time. Calls `on_result` after each finished test.
pub fn serve(listener: TcpListener, on_result: impl Fn(SpeedResult) + Send + Sync + 'static) {
    let busy = Arc::new(AtomicBool::new(false));
    let on_result = Arc::new(on_result);
    for stream in listener.incoming().flatten() {
        if busy.swap(true, Ordering::SeqCst) {
            continue; // drop: one test at a time
        }
        let busy = Arc::clone(&busy);
        let on_result = Arc::clone(&on_result);
        std::thread::spawn(move || {
            if let Ok(Some(r)) = serve_one(stream) {
                on_result(r);
            }
            busy.store(false, Ordering::SeqCst);
        });
    }
}

fn serve_one(mut s: TcpStream) -> std::io::Result<Option<SpeedResult>> {
    s.set_read_timeout(Some(Duration::from_secs(15)))?;
    let mut hdr = [0u8; 16];
    s.read_exact(&mut hdr)?;
    if &hdr[0..8] != MAGIC {
        return Ok(None);
    }
    let secs = u32::from_be_bytes(hdr[8..12].try_into().unwrap());
    if !(1..=60).contains(&secs) {
        return Ok(None);
    }
    s.write_all(MAGIC)?;
    let deadline = Instant::now() + Duration::from_secs(secs as u64 + 10);
    let mut buf = vec![0u8; 4 * 1024 * 1024];
    let (mut total, mut first, mut last) = (0u64, None::<Instant>, None::<Instant>);
    loop {
        if Instant::now() > deadline {
            return Ok(None);
        }
        let n = s.read(&mut buf)?;
        if n == 0 {
            break;
        }
        let now = Instant::now();
        first.get_or_insert(now);
        last = Some(now);
        total += n as u64;
    }
    let micros = match (first, last) {
        (Some(f), Some(l)) => (l - f).as_micros() as u64,
        _ => 0,
    };
    let mut r = Vec::with_capacity(16);
    r.extend_from_slice(&total.to_be_bytes());
    r.extend_from_slice(&micros.to_be_bytes());
    s.write_all(&r)?;
    Ok(Some(SpeedResult { bytes: total, micros }))
}
