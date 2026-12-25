//! End-to-end v2 transfers over TLS on loopback: resume, corruption, pairing, disk space,
//! receiver crash. Loopback says nothing about Wi-Fi speed; these tests are about correctness.

use std::net::{SocketAddr, TcpListener};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;
use wavelink_core::identity::Identity;
use wavelink_core::messages::Offer;
use wavelink_core::receiver::{DeviceInfo, Receiver, ReceiverHooks};
use wavelink_core::sender::{self, Faults, SendOptions, SenderHooks};
use wavelink_core::source::{FileSource, GeneratedSource, Source};
use wavelink_core::trust::TrustStore;
use wavelink_core::Error;

const PIN: &str = "111222";
const MIB: u64 = 1024 * 1024;

struct Hooks;
impl ReceiverHooks for Hooks {
    fn current_pin(&self) -> String {
        PIN.into()
    }
    fn confirm_pairing(&self, _p: &str, _c: &str) -> bool {
        true
    }
    fn accept_offer(&self, _p: &str, _o: &Offer) -> bool {
        true
    }
}

struct TxHooks {
    acked: Arc<AtomicU64>,
}
impl SenderHooks for TxHooks {
    fn confirm_pairing(&self, _p: &str, _c: &str) -> bool {
        true
    }
    fn on_progress(&self, durable: u64, _t: u64) {
        self.acked.store(durable, Ordering::SeqCst);
    }
}

struct Rx {
    addr: SocketAddr,
    dir: PathBuf,
    _tmp: tempfile::TempDir,
}

fn start_receiver_in(dir: PathBuf, tmp: tempfile::TempDir) -> Rx {
    let id = Arc::new(Identity::generate("rx").unwrap());
    let trust = Arc::new(TrustStore::open(tmp.path().join("rx-trust.json")));
    let rx = Receiver::new(
        dir.clone(),
        DeviceInfo { device_id: "rx-device".into(), device_name: "rx".into(), device_type: "windows".into() },
        id,
        trust,
        Arc::new(Hooks),
    )
    .unwrap();
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = l.local_addr().unwrap();
    std::thread::spawn(move || rx.serve(l));
    Rx { addr, dir, _tmp: tmp }
}

fn start_receiver() -> Rx {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    start_receiver_in(dir, tmp)
}

struct Tx {
    id: Identity,
    trust: TrustStore,
    _tmp: tempfile::TempDir,
}

fn new_sender() -> Tx {
    let tmp = tempfile::tempdir().unwrap();
    Tx { id: Identity::generate("tx").unwrap(), trust: TrustStore::open(tmp.path().join("tx-trust.json")), _tmp: tmp }
}

fn opts(pin: Option<&str>) -> SendOptions {
    SendOptions { pin: pin.map(str::to_string), device_id: "tx-device".into(), ..Default::default() }
}

fn files_in(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> =
        std::fs::read_dir(dir).map(|r| r.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect()).unwrap_or_default();
    v.sort();
    v
}

fn assert_received(rx: &Rx, src: &dyn Source) {
    let names = files_in(&rx.dir);
    assert_eq!(names, vec![src.name().to_string()], "only the final file should be left");
    let got = sender::hash_source(&FileSource::open(&rx.dir.join(src.name())).unwrap()).unwrap();
    let want = sender::hash_source(src).unwrap();
    assert_eq!(got, want, "SHA-256 must match");
}

#[test]
fn full_transfer_verifies_sha256() {
    let rx = start_receiver();
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("a.bin", 37 * MIB + 12345, 1));
    let st = sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &opts(Some(PIN)), &TxHooks { acked: Default::default() }).unwrap();
    assert_eq!(st.data_bytes_sent, src.size());
    assert_received(&rx, &*src);
}

#[test]
fn several_files_and_empty_file() {
    let rx = start_receiver();
    let tx = new_sender();
    let a: Arc<dyn Source> = Arc::new(GeneratedSource::new("one.bin", 3 * MIB, 2));
    let b: Arc<dyn Source> = Arc::new(GeneratedSource::new("empty.bin", 0, 3));
    let c: Arc<dyn Source> = Arc::new(GeneratedSource::new("../../escape.bin", 5 * MIB + 1, 4));
    sender::send(rx.addr, &tx.id, &tx.trust, &[a, b, c], &opts(Some(PIN)), &TxHooks { acked: Default::default() }).unwrap();
    assert_eq!(files_in(&rx.dir), vec!["empty.bin", "escape.bin", "one.bin"]);
    assert!(!rx.dir.parent().unwrap().parent().unwrap().join("escape.bin").exists());
}

#[test]
fn resume_after_disconnect_at_30_60_95_percent() {
    for pct in [30u64, 60, 95] {
        let rx = start_receiver();
        let tx = new_sender();
        let size = 256 * MIB + 777;
        let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("big.bin", size, 5));
        let mut o = opts(Some(PIN));
        o.transfer_id = Some(sender::new_transfer_id());
        o.faults = Faults { abort_after_bytes: Some(size * pct / 100), corrupt_chunk: None };
        let hooks = TxHooks { acked: Default::default() };
        let first = sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &o, &hooks);
        assert!(matches!(first, Err(Error::Closed)), "first attempt should be cut off");
        std::thread::sleep(Duration::from_millis(300));
        o.faults = Faults::default();
        // The apps reconnect with send_with_retry; on Windows the first reconnect can be reset while
        // the receiver is still finishing the cut connection, so the test retries the same way.
        let st = sender::send_with_retry(rx.addr, &tx.id, &tx.trust, &[src.clone()], &o, &hooks, 5, Duration::from_millis(300)).unwrap();
        assert!(st.skipped_bytes > 0, "{pct}%: must resume, not restart");
        // At most what was sent before the cut: the limit rounded up to the chunk that crossed it.
        let cut = size * pct / 100;
        let sent_before_cut = cut.div_ceil(MIB) * MIB;
        assert!(st.skipped_bytes <= sent_before_cut, "{pct}%: skipped {} > sent {}", st.skipped_bytes, sent_before_cut);
        println!("{pct}%: resumed, skipped {} of {} bytes, re-sent {}", st.skipped_bytes, size, st.data_bytes_sent);
        assert_received(&rx, &*src);
    }
}

#[test]
fn corrupted_chunk_is_detected_and_resent() {
    let rx = start_receiver();
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("c.bin", 20 * MIB, 6));
    let mut o = opts(Some(PIN));
    o.faults.corrupt_chunk = Some(7);
    let st = sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &o, &TxHooks { acked: Default::default() }).unwrap();
    assert_eq!(st.nacks, 1, "receiver must reject the bad chunk once");
    assert_eq!(st.resent_chunks, 1, "sender must send it again");
    assert_received(&rx, &*src);
}

#[test]
fn pairing_needs_the_right_pin_then_remembers() {
    let rx = start_receiver();
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("p.bin", MIB, 7));
    let h = TxHooks { acked: Default::default() };
    assert!(matches!(sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &opts(None), &h), Err(Error::PairingFailed)));
    assert!(matches!(sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &opts(Some("000000")), &h), Err(Error::PairingFailed)));
    sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &opts(Some(PIN)), &h).unwrap();
    // Paired now: no PIN needed.
    sender::send(rx.addr, &tx.id, &tx.trust, &[src], &opts(None), &h).unwrap();
}

#[test]
fn changed_identity_is_refused() {
    let rx = start_receiver();
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("i.bin", MIB, 8));
    let h = TxHooks { acked: Default::default() };
    sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &opts(Some(PIN)), &h).unwrap();
    // Same device ID, new key: looks like an impostor.
    let other = Identity::generate("tx").unwrap();
    let r = sender::send(rx.addr, &other, &tx.trust, &[src], &opts(Some(PIN)), &h);
    assert!(matches!(r, Err(Error::Refused { ref code, .. }) if code == "identity_changed"), "{r:?}");
}

fn mount_tmpfs(path: &Path, size_mib: u64) -> bool {
    std::fs::create_dir_all(path).unwrap();
    Command::new("mount")
        .args(["-t", "tmpfs", "-o", &format!("size={size_mib}m"), "tmpfs"])
        .arg(path)
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

fn umount(path: &Path) {
    let _ = Command::new("umount").arg(path).status();
}

#[test]
fn not_enough_space_is_refused_up_front_with_nothing_left_behind() {
    let tmp = tempfile::tempdir().unwrap();
    let mnt = tmp.path().join("small");
    if !mount_tmpfs(&mnt, 64) {
        eprintln!("SKIPPED: cannot mount tmpfs here (needs root)");
        return;
    }
    let rx = start_receiver_in(mnt.clone(), tempfile::tempdir().unwrap());
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("huge.bin", 100 * MIB, 9));
    let r = sender::send(rx.addr, &tx.id, &tx.trust, &[src], &opts(Some(PIN)), &TxHooks { acked: Default::default() });
    let files = files_in(&mnt);
    umount(&mnt);
    match r {
        Err(Error::NoSpace { needed, free }) => assert!(needed > free && needed >= 100 * MIB, "needed {needed} free {free}"),
        other => panic!("expected NoSpace, got {other:?}"),
    }
    assert!(files.is_empty(), "no files may be left: {files:?}");
}

#[test]
fn disk_filling_up_mid_transfer_leaves_no_bad_file_and_can_resume() {
    let tmp = tempfile::tempdir().unwrap();
    let mnt = tmp.path().join("fill");
    if !mount_tmpfs(&mnt, 1200) {
        eprintln!("SKIPPED: cannot mount tmpfs here (needs root)");
        return;
    }
    let rx = start_receiver_in(mnt.join("in"), tempfile::tempdir().unwrap());
    let tx = new_sender();
    let size = 400 * MIB;
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("f.bin", size, 10));
    let acked = Arc::new(AtomicU64::new(0));
    let filled = Arc::new(AtomicBool::new(false));
    // Fill the rest of the disk once a quarter is acked (another app eating the space).
    {
        let acked = Arc::clone(&acked);
        let filled = Arc::clone(&filled);
        let filler = mnt.join("filler");
        std::thread::spawn(move || {
            while acked.load(Ordering::SeqCst) < size / 4 {
                std::thread::sleep(Duration::from_millis(5));
            }
            let mut f = std::fs::File::create(&filler).unwrap();
            let block = vec![1u8; 4 * MIB as usize];
            while std::io::Write::write_all(&mut f, &block).is_ok() {}
            filled.store(true, Ordering::SeqCst);
        });
    }
    let mut o = opts(Some(PIN));
    o.transfer_id = Some(sender::new_transfer_id());
    let r = sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &o, &TxHooks { acked: Arc::clone(&acked) });
    let finished_first = r.is_ok();
    println!("first attempt with the disk full: {:?}", r.as_ref().err().map(|e| e.to_string()));
    while !filled.load(Ordering::SeqCst) {
        std::thread::sleep(Duration::from_millis(10));
    }
    let files_after_fill = files_in(&rx.dir);
    let _ = std::fs::remove_file(mnt.join("filler"));
    let r2 = if finished_first { Ok(Default::default()) } else { sender::send(rx.addr, &tx.id, &tx.trust, &[src.clone()], &o, &TxHooks { acked }) };
    let check = (|| -> Result<(), String> {
        if !finished_first {
            // The first attempt must fail, and only a part file (not the final name) may exist.
            if files_after_fill.iter().any(|f| f == "f.bin" || f.ends_with(".tmp")) {
                return Err(format!("only the part file and its map may exist: {files_after_fill:?}"));
            }
        }
        r2.map_err(|e| format!("resume after freeing space failed: {e}"))?;
        Ok(())
    })();
    let ok_hash = check.is_ok() && {
        let got = sender::hash_source(&FileSource::open(&rx.dir.join("f.bin")).unwrap()).unwrap();
        got == sender::hash_source(&*src).unwrap()
    };
    let left = files_in(&rx.dir);
    umount(&mnt);
    check.unwrap();
    println!("first attempt finished despite the full disk (preallocated): {finished_first}; files during: {files_after_fill:?}");
    assert!(ok_hash, "hash must match after resume");
    assert_eq!(left, vec!["f.bin"]);
}

fn spawn_cli_receiver(dir: &Path, state: &Path, port: u16) -> Child {
    Command::new(env!("CARGO_BIN_EXE_wavelink-cli"))
        .args(["receive", "--dir"])
        .arg(dir)
        .arg("--state")
        .arg(state)
        .args(["--port", &port.to_string(), "--pin", PIN])
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap()
}

#[test]
fn receiver_app_killed_and_restarted_mid_transfer() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let state = tmp.path().join("state");
    let port = {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        l.local_addr().unwrap().port()
    };
    let mut child = spawn_cli_receiver(&dir, &state, port);
    std::thread::sleep(Duration::from_millis(400));
    let tx = new_sender();
    let size = 300 * MIB;
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("k.bin", size, 11));
    let acked = Arc::new(AtomicU64::new(0));
    let restarted = Arc::new(AtomicBool::new(false));
    let killer = {
        let acked = Arc::clone(&acked);
        let restarted = Arc::clone(&restarted);
        let (dir, state) = (dir.clone(), state.clone());
        std::thread::spawn(move || {
            while acked.load(Ordering::SeqCst) < size / 2 {
                std::thread::sleep(Duration::from_millis(2));
            }
            child.kill().unwrap(); // SIGKILL: no clean shutdown at all
            child.wait().unwrap();
            std::thread::sleep(Duration::from_millis(500));
            let c = spawn_cli_receiver(&dir, &state, port);
            restarted.store(true, Ordering::SeqCst);
            c
        })
    };
    let addr: SocketAddr = format!("127.0.0.1:{port}").parse().unwrap();
    let mut o = opts(Some(PIN));
    o.transfer_id = Some(sender::new_transfer_id());
    let st = sender::send_with_retry(addr, &tx.id, &tx.trust, &[src.clone()], &o, &TxHooks { acked }, 40, Duration::from_millis(250))
        .unwrap();
    let mut second = killer.join().unwrap();
    assert!(restarted.load(Ordering::SeqCst));
    assert!(st.skipped_bytes >= size / 2 - 16 * MIB, "should resume from the durable range map, skipped {}", st.skipped_bytes);
    let got = sender::hash_source(&FileSource::open(&dir.join("k.bin")).unwrap()).unwrap();
    let _ = second.kill();
    assert_eq!(got, sender::hash_source(&*src).unwrap());
    assert_eq!(files_in(&dir), vec!["k.bin"]);
}

struct CancelAt {
    flag: Arc<AtomicBool>,
    at: u64,
}
impl SenderHooks for CancelAt {
    fn confirm_pairing(&self, _p: &str, _c: &str) -> bool {
        true
    }
    fn on_progress(&self, durable: u64, _t: u64) {
        if durable >= self.at {
            self.flag.store(true, Ordering::SeqCst);
        }
    }
}

#[test]
fn cancel_stops_the_sender_and_the_receiver_deletes_partial_files() {
    let rx = start_receiver();
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("cancel-me.bin", 256 * MIB, 7));
    let flag = Arc::new(AtomicBool::new(false));
    let mut o = opts(Some(PIN));
    o.cancel = Some(Arc::clone(&flag));
    let r = sender::send(rx.addr, &tx.id, &tx.trust, &[src], &o, &CancelAt { flag, at: 32 * MIB });
    assert!(matches!(r, Err(Error::Cancelled)), "got {r:?}");
    // Give the receiver a moment to see CANCEL and clean up.
    for _ in 0..50 {
        if files_in(&rx.dir).is_empty() {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    assert_eq!(files_in(&rx.dir), Vec::<String>::new(), "nothing half-done left behind");
}

struct CancellingRx {
    seen: AtomicU64,
}
impl ReceiverHooks for CancellingRx {
    fn current_pin(&self) -> String {
        PIN.into()
    }
    fn confirm_pairing(&self, _p: &str, _c: &str) -> bool {
        true
    }
    fn accept_offer(&self, _p: &str, _o: &Offer) -> bool {
        true
    }
    fn on_progress(&self, _t: &str, received: u64, _total: u64) {
        self.seen.store(received, Ordering::SeqCst);
    }
    fn should_cancel(&self, _t: &str) -> bool {
        self.seen.load(Ordering::SeqCst) >= 32 * MIB
    }
}

#[test]
fn receiver_cancel_stops_the_sender_and_leaves_nothing() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let rx = Receiver::new(
        dir.clone(),
        DeviceInfo { device_id: "rx-device".into(), device_name: "rx".into(), device_type: "windows".into() },
        Arc::new(Identity::generate("rx").unwrap()),
        Arc::new(TrustStore::open(tmp.path().join("rx-trust.json"))),
        Arc::new(CancellingRx { seen: AtomicU64::new(0) }),
    )
    .unwrap();
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = l.local_addr().unwrap();
    std::thread::spawn(move || rx.serve(l));
    let tx = new_sender();
    let src: Arc<dyn Source> = Arc::new(GeneratedSource::new("big.bin", 256 * MIB, 9));
    let r = sender::send_with_retry(addr, &tx.id, &tx.trust, &[src], &opts(Some(PIN)), &TxHooks { acked: Default::default() }, 3, Duration::from_millis(100));
    assert!(matches!(r, Err(Error::Cancelled)), "got {r:?}");
    for _ in 0..50 {
        if files_in(&dir).is_empty() {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    assert_eq!(files_in(&dir), Vec::<String>::new());
}
