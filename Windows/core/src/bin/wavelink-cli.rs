//! Command-line front end to the v2 core, for tests and benchmarks.
//!
//!   wavelink-cli receive --dir D --state S [--port 52343] [--pin 123456]
//!   wavelink-cli send --host H [--port 52343] --state S (--file F | --generate BYTES)
//!                     [--pin P] [--chunk BYTES] [--transfer-id ID] [--retries N]
//!                     [--abort-after BYTES] [--corrupt-chunk I]
//!   wavelink-cli speed-serve | speed --host H [--seconds 30]
//!   wavelink-cli hash FILE
//!
//! Prints no file names or addresses.

use std::net::{SocketAddr, TcpListener, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;
use wavelink_core::identity::Identity;
use wavelink_core::messages::Offer;
use wavelink_core::receiver::{DeviceInfo, Receiver, ReceiverHooks};
use wavelink_core::sender::{self, Faults, SendOptions, SenderHooks};
use wavelink_core::source::{FileSource, GeneratedSource, Source};
use wavelink_core::trust::TrustStore;

fn arg(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1).cloned())
}

fn parse_size(s: &str) -> u64 {
    let s = s.trim();
    let (num, mul) = match s.chars().last() {
        Some('G') | Some('g') => (&s[..s.len() - 1], 1_000_000_000u64),
        Some('M') | Some('m') => (&s[..s.len() - 1], 1_000_000u64),
        Some('K') | Some('k') => (&s[..s.len() - 1], 1_000u64),
        _ => (s, 1u64),
    };
    let v: f64 = num.parse().expect("bad size");
    (v * mul as f64) as u64
}

struct CliRx {
    pin: String,
}

impl ReceiverHooks for CliRx {
    fn current_pin(&self) -> String {
        self.pin.clone()
    }
    fn confirm_pairing(&self, _peer: &str, code: &str) -> bool {
        println!("pairing: verification code {}", wavelink_core::sas::display(code));
        true
    }
    fn accept_offer(&self, _peer: &str, offer: &Offer) -> bool {
        println!("offer: {} file(s), {} bytes", offer.files.len(), offer.total_size);
        true
    }
    fn on_progress(&self, _t: &str, received: u64, total: u64) {
        println!("progress {received} {total}");
    }
    fn on_file_saved(&self, _t: &str, _p: &Path) {
        println!("saved: verified and renamed");
    }
    fn on_problem(&self, _t: &str, m: &str) {
        println!("problem: {m}");
    }
}

struct CliTx {
    /// Test hook: set the cancel flag once this many bytes are acknowledged (--cancel-after).
    cancel_after: Option<u64>,
    flag: Arc<std::sync::atomic::AtomicBool>,
}
impl SenderHooks for CliTx {
    fn confirm_pairing(&self, _peer: &str, code: &str) -> bool {
        println!("pairing: verification code {}", wavelink_core::sas::display(code));
        true
    }
    fn on_progress(&self, durable: u64, total: u64) {
        println!("acked {durable} {total}");
        if self.cancel_after.is_some_and(|n| durable >= n) {
            self.flag.store(true, std::sync::atomic::Ordering::SeqCst);
        }
    }
}

fn state(args: &[String]) -> (Arc<Identity>, Arc<TrustStore>, String) {
    let dir = PathBuf::from(arg(args, "--state").expect("--state DIR"));
    let id = Identity::load_or_create(&dir, "cli").expect("identity");
    let device_id = match std::fs::read_to_string(dir.join("device-id")) {
        Ok(s) => s.trim().to_string(),
        Err(_) => {
            let s = sender::new_transfer_id();
            std::fs::write(dir.join("device-id"), &s).unwrap();
            s
        }
    };
    (Arc::new(id), Arc::new(TrustStore::open(dir.join("trusted.json"))), device_id)
}

fn addr(args: &[String], port: u16) -> SocketAddr {
    let host = arg(args, "--host").expect("--host");
    let port: u16 = arg(args, "--port").map(|p| p.parse().unwrap()).unwrap_or(port);
    (host.as_str(), port).to_socket_addrs().unwrap().next().unwrap()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("receive") => {
            let (id, trust, device_id) = state(&args);
            let dir = PathBuf::from(arg(&args, "--dir").expect("--dir"));
            let port: u16 = arg(&args, "--port").map(|p| p.parse().unwrap()).unwrap_or(wavelink_core::V2_PORT);
            let pin = arg(&args, "--pin").unwrap_or_else(|| "123456".into());
            let rx = Receiver::new(
                dir,
                DeviceInfo { device_id, device_name: "cli-receiver".into(), device_type: "windows".into() },
                id,
                trust,
                Arc::new(CliRx { pin }),
            )
            .expect("receiver");
            let l = TcpListener::bind(("0.0.0.0", port)).expect("bind");
            println!("listening");
            rx.serve(l);
        }
        Some("send") => {
            let (id, trust, device_id) = state(&args);
            let src: Arc<dyn Source> = if let Some(f) = arg(&args, "--file") {
                Arc::new(FileSource::open(Path::new(&f)).expect("open"))
            } else {
                let size = parse_size(&arg(&args, "--generate").expect("--file or --generate"));
                Arc::new(GeneratedSource::new("generated.bin", size, 42))
            };
            let cancel_flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
            let opts = SendOptions {
                chunk_size: arg(&args, "--chunk").map(|c| parse_size(&c) as u32).unwrap_or(wavelink_core::DEFAULT_CHUNK),
                transfer_id: arg(&args, "--transfer-id"),
                pin: arg(&args, "--pin"),
                device_id,
                device_name: "cli-sender".into(),
                device_type: "windows".into(),
                faults: Faults {
                    abort_after_bytes: arg(&args, "--abort-after").map(|v| parse_size(&v)),
                    corrupt_chunk: arg(&args, "--corrupt-chunk").map(|v| v.parse().unwrap()),
                },
                connect_timeout: Duration::from_secs(5),
                cancel: Some(Arc::clone(&cancel_flag)),
            };
            let hooks = CliTx { cancel_after: arg(&args, "--cancel-after").map(|v| parse_size(&v)), flag: cancel_flag };
            let retries: u32 = arg(&args, "--retries").map(|v| v.parse().unwrap()).unwrap_or(1);
            let a = addr(&args, wavelink_core::V2_PORT);
            let r = sender::send_with_retry(a, &id, &trust, &[src.clone()], &opts, &hooks, retries, Duration::from_millis(500));
            match r {
                Ok(s) => {
                    let secs = s.elapsed.as_secs_f64();
                    let mbps = src.size() as f64 / secs / 1e6;
                    println!(
                        "done transfer={} size={} sent={} skipped={} resent_chunks={} nacks={} seconds={:.2} MBps={:.1} projected_20GB_minutes={:.1}",
                        s.transfer_id, src.size(), s.data_bytes_sent, s.skipped_bytes, s.resent_chunks, s.nacks, secs, mbps,
                        20e9 / (mbps * 1e6) / 60.0
                    );
                }
                Err(e) => {
                    println!("error: {e}");
                    std::process::exit(2);
                }
            }
        }
        Some("speed-serve") => {
            let l = TcpListener::bind(("0.0.0.0", wavelink_core::speedtest::PORT)).expect("bind");
            println!("listening");
            wavelink_core::speedtest::serve(l, |r| println!("{:.1} MB/s. {}", r.mb_per_s(), r.verdict()));
        }
        Some("speed") => {
            let a = addr(&args, wavelink_core::speedtest::PORT);
            let secs: u32 = arg(&args, "--seconds").map(|v| v.parse().unwrap()).unwrap_or(30);
            let r = wavelink_core::speedtest::run(a, secs, |el, m| println!("{el:.0}s {m:.1} MB/s")).expect("speed test");
            println!("{:.1} MB/s. {}", r.mb_per_s(), r.verdict());
        }
        Some("hash") => {
            let f = FileSource::open(Path::new(&args[2])).expect("open");
            println!("{}", sender::hash_source(&f).unwrap());
        }
        Some("hash-generated") => {
            let g = GeneratedSource::new("g", parse_size(&args[2]), 42);
            println!("{}", sender::hash_source(&g).unwrap());
        }
        _ => {
            eprintln!("usage: see the top of src/bin/wavelink-cli.rs");
            std::process::exit(1);
        }
    }
}
