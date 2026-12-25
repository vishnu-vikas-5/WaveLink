//! Browser page server: token approval, Range downloads, resumable verified uploads, full disk.

use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use wavelink_core::web::{parse_range, WebHooks, WebServer};

struct Hooks {
    allow: AtomicBool,
}
impl WebHooks for Hooks {
    fn approve_browser(&self, _what: &str) -> bool {
        self.allow.load(Ordering::SeqCst)
    }
}

struct Resp {
    code: u16,
    headers: String,
    body: Vec<u8>,
}

fn http(addr: SocketAddr, method: &str, path: &str, headers: &[(&str, &str)], body: &[u8]) -> Resp {
    let mut s = TcpStream::connect(addr).unwrap();
    let mut req = format!("{method} {path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: {}\r\n", body.len());
    for (k, v) in headers {
        req.push_str(&format!("{k}: {v}\r\n"));
    }
    req.push_str("\r\n");
    s.write_all(req.as_bytes()).unwrap();
    s.write_all(body).unwrap();
    let mut out = Vec::new();
    s.read_to_end(&mut out).unwrap();
    let split = out.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
    let head = String::from_utf8_lossy(&out[..split]).to_string();
    let code = head[9..12].parse().unwrap();
    Resp { code, headers: head, body: out[split + 4..].to_vec() }
}

fn js(r: &Resp) -> Value {
    serde_json::from_slice(&r.body).unwrap_or(Value::Null)
}

fn start(dir: PathBuf, allow: bool) -> (Arc<WebServer>, SocketAddr) {
    let srv = WebServer::new("Test PC", dir, Arc::new(Hooks { allow: AtomicBool::new(allow) }));
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = l.local_addr().unwrap();
    let s2 = Arc::clone(&srv);
    std::thread::spawn(move || s2.serve(l));
    (srv, addr)
}

fn session(srv: &WebServer, addr: SocketAddr) -> String {
    let url = srv.new_token("127.0.0.1");
    let token = url.split("t=").nth(1).unwrap().to_string();
    let r = http(addr, "POST", "/api/session", &[("User-Agent", "Mozilla/5.0 (iPhone) Safari")], json!({"token": token}).to_string().as_bytes());
    assert_eq!(r.code, 200);
    let req = js(&r)["request"].as_str().unwrap().to_string();
    // Same token twice must fail.
    let again = http(addr, "POST", "/api/session", &[], json!({"token": token}).to_string().as_bytes());
    assert_eq!(again.code, 403);
    for _ in 0..50 {
        let p = js(&http(addr, "GET", &format!("/api/session/{req}"), &[], b""));
        if p["state"] == "approved" {
            return p["session"].as_str().unwrap().to_string();
        }
        if p["state"] == "denied" {
            return String::new();
        }
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    panic!("no answer")
}

#[test]
fn page_and_approval() {
    let tmp = tempfile::tempdir().unwrap();
    let (srv, addr) = start(tmp.path().to_path_buf(), true);
    assert_eq!(http(addr, "GET", "/", &[], b"").code, 200);
    assert_eq!(http(addr, "GET", "/hash.js", &[], b"").code, 200);
    assert_eq!(http(addr, "GET", "/api/files", &[], b"").code, 401, "no session, no files");
    assert_eq!(http(addr, "POST", "/api/session", &[], br#"{"token":"0123"}"#).code, 403);
    let s = session(&srv, addr);
    assert!(!s.is_empty());
    assert_eq!(http(addr, "GET", "/api/files", &[("X-WaveLink-Session", &s)], b"").code, 200);
    srv.stop_sharing();
    assert_eq!(http(addr, "GET", "/api/files", &[("X-WaveLink-Session", &s)], b"").code, 401, "stop sharing ends sessions");

    let tmp2 = tempfile::tempdir().unwrap();
    let (srv2, addr2) = start(tmp2.path().to_path_buf(), false);
    assert_eq!(session(&srv2, addr2), "", "denied by the user");
}

#[test]
fn downloads_with_ranges() {
    let tmp = tempfile::tempdir().unwrap();
    let file = tmp.path().join("movie name.bin");
    let data: Vec<u8> = (0..300_000u32).map(|i| (i % 251) as u8).collect();
    std::fs::write(&file, &data).unwrap();
    let (srv, addr) = start(tmp.path().join("in"), true);
    srv.share(&[file]);
    let s = session(&srv, addr);
    let files = js(&http(addr, "GET", "/api/files", &[("X-WaveLink-Session", &s)], b""));
    let id = files["files"][0]["id"].as_str().unwrap().to_string();
    let path = format!("/d/{id}/movie%20name.bin?s={s}");

    let full = http(addr, "GET", &path, &[], b"");
    assert_eq!(full.code, 200);
    assert_eq!(full.body, data);
    assert!(full.headers.contains("Accept-Ranges: bytes"));
    assert!(full.headers.contains("Content-Disposition: attachment"));
    assert!(full.headers.contains(&format!("Content-Length: {}", data.len())));

    let r = http(addr, "GET", &path, &[("Range", "bytes=100-199")], b"");
    assert_eq!(r.code, 206);
    assert_eq!(r.body, &data[100..200]);
    assert!(r.headers.contains(&format!("Content-Range: bytes 100-199/{}", data.len())));
    let r = http(addr, "GET", &path, &[("Range", "bytes=299990-")], b"");
    assert_eq!((r.code, r.body.as_slice()), (206, &data[299_990..]));
    let r = http(addr, "GET", &path, &[("Range", "bytes=-5")], b"");
    assert_eq!((r.code, r.body.as_slice()), (206, &data[299_995..]));
    let r = http(addr, "GET", &path, &[("Range", "bytes=300000-")], b"");
    assert_eq!(r.code, 416);
    assert!(r.headers.contains("Content-Range: bytes */300000"));
    assert_eq!(http(addr, "GET", &format!("/d/{id}/x"), &[], b"").code, 401, "download needs the session");
    assert_eq!(parse_range("bytes=5-2", 10), Some(Err(())));
}

fn sha_hex(b: &[u8]) -> String {
    hex::encode(Sha256::digest(b))
}

fn put(addr: SocketAddr, s: &str, id: &str, off: usize, piece: &[u8], crc: u32) -> Resp {
    http(addr, "PUT", &format!("/api/upload/{id}?offset={off}"), &[("X-WaveLink-Session", s), ("X-Chunk-CRC32C", &crc.to_string())], piece)
}

#[test]
fn uploads_resume_and_verify() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    let data: Vec<u8> = (0..5_000_000u32).map(|i| (i.wrapping_mul(2654435761) >> 24) as u8).collect();
    let meta = json!({"name": "../clip.mov", "size": data.len(), "lastModified": 1234}).to_string();
    let st = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()));
    let id = st["id"].as_str().unwrap().to_string();
    assert_eq!(st["received"], 0);
    let p = 2_000_000;
    let crc = wavelink_core::frame::crc32c(&data[..p]);
    assert_eq!(put(addr, &s, &id, 0, &data[..p], crc ^ 1).code, 422, "damaged piece rejected");
    assert_eq!(put(addr, &s, &id, 0, &data[..p], crc).code, 200);
    assert_eq!(put(addr, &s, &id, 0, &data[..p], crc).code, 409, "out of step");

    // The page reloads: same name/size/lastModified resumes.
    let st = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()));
    assert_eq!(st["received"], p);

    // The app restarts: a new server on the same folder still resumes from the saved progress.
    drop(srv);
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    let st = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()));
    assert_eq!(st["received"], p);
    let rest = &data[p..];
    assert_eq!(put(addr, &s, &id, p, rest, wavelink_core::frame::crc32c(rest)).code, 200);
    let fin = js(&http(addr, "POST", &format!("/api/upload/{id}/finish"), &[("X-WaveLink-Session", &s)], json!({"sha256": sha_hex(&data)}).to_string().as_bytes()));
    assert_eq!(fin["ok"], true);
    assert_eq!(std::fs::read(dir.join("clip.mov")).unwrap(), data);
    let left: Vec<String> = std::fs::read_dir(&dir).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
    assert_eq!(left, vec!["clip.mov"], "no part files left, name made safe");

    // Wrong whole-file hash: rejected and nothing kept.
    let meta2 = json!({"name": "bad.bin", "size": 10, "lastModified": 1}).to_string();
    let id2 = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta2.as_bytes()))["id"].as_str().unwrap().to_string();
    assert_eq!(put(addr, &s, &id2, 0, b"0123456789", wavelink_core::frame::crc32c(b"0123456789")).code, 200);
    let fin = js(&http(addr, "POST", &format!("/api/upload/{id2}/finish"), &[("X-WaveLink-Session", &s)], br#"{"sha256":"00"}"#));
    assert_eq!(fin["ok"], false);
    assert!(!Path::new(&dir.join("bad.bin")).exists());
}

#[test]
fn upload_refused_when_disk_is_too_small() {
    let tmp = tempfile::tempdir().unwrap();
    let mnt = tmp.path().join("small");
    std::fs::create_dir_all(&mnt).unwrap();
    let ok = std::process::Command::new("mount").args(["-t", "tmpfs", "-o", "size=32m", "tmpfs"]).arg(&mnt).status().map(|s| s.success()).unwrap_or(false);
    if !ok {
        eprintln!("SKIPPED: cannot mount tmpfs here (needs root)");
        return;
    }
    let (srv, addr) = start(mnt.clone(), true);
    let s = session(&srv, addr);
    let r = http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], json!({"name": "big.bin", "size": 100_000_000, "lastModified": 1}).to_string().as_bytes());
    let left = std::fs::read_dir(&mnt).unwrap().count();
    let _ = std::process::Command::new("umount").arg(&mnt).status();
    assert_eq!(r.code, 507);
    assert!(js(&r)["message"].as_str().unwrap().contains("Not enough free space"));
    assert_eq!(left, 0);
}

#[test]
fn cancel_deletes_the_partial_upload() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    let data = vec![7u8; 1_000_000];
    let meta = json!({"name": "clip.mov", "size": 3_000_000, "lastModified": 9}).to_string();
    let id = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()))["id"].as_str().unwrap().to_string();
    assert_eq!(put(addr, &s, &id, 0, &data, wavelink_core::frame::crc32c(&data)).code, 200);
    assert!(std::fs::read_dir(&dir).unwrap().count() > 0, "partial file exists");
    assert_eq!(http(addr, "DELETE", &format!("/api/upload/{id}"), &[("X-WaveLink-Session", &s)], b"").code, 200);
    assert_eq!(http(addr, "GET", &format!("/api/upload/{id}"), &[("X-WaveLink-Session", &s)], b"").code, 404);
    assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0, "nothing left behind");
    // Starting the same file again begins at 0.
    let st = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()));
    assert_eq!(st["received"], 0);
}

#[test]
fn app_cancel_stops_the_page_and_deletes_the_partial_upload() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    let data = vec![7u8; 1_000_000];
    let meta = json!({"name": "movie.mkv", "size": 3_000_000, "lastModified": 5}).to_string();
    let id = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()))["id"].as_str().unwrap().to_string();
    assert_eq!(put(addr, &s, &id, 0, &data, wavelink_core::frame::crc32c(&data)).code, 200);
    assert!(srv.cancel_upload("movie.mkv"), "found the running upload");
    assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0, "nothing left behind");
    // The page's next piece, and a retry from the start, are told it was cancelled.
    assert_eq!(put(addr, &s, &id, 1_000_000, &data, wavelink_core::frame::crc32c(&data)).code, 410);
    assert_eq!(http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()).code, 410);
}

#[test]
fn pieces_sent_at_once_are_written_in_order() {
    // The page sends up to three pieces at a time on separate connections. A piece that
    // arrives before the one ahead of it waits its turn; the file and its hash come out right.
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    let data: Vec<u8> = (0..3_000_000u32).map(|i| (i.wrapping_mul(2246822519) >> 23) as u8).collect();
    let meta = json!({"name": "par.bin", "size": data.len(), "lastModified": 7}).to_string();
    let st = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()));
    assert_eq!(st["parallel"], 3);
    let id = st["id"].as_str().unwrap().to_string();
    let p = 1_000_000;
    let mut handles = Vec::new();
    // Last piece first, then the middle one, then the first.
    for (k, delay) in [(2usize, 0u64), (1, 150), (0, 300)] {
        let (s, id, piece) = (s.clone(), id.clone(), data[k * p..(k + 1) * p].to_vec());
        handles.push(std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(delay));
            put(addr, &s, &id, k * p, &piece, wavelink_core::frame::crc32c(&piece)).code
        }));
    }
    for h in handles {
        assert_eq!(h.join().unwrap(), 200);
    }
    let fin = js(&http(addr, "POST", &format!("/api/upload/{id}/finish"), &[("X-WaveLink-Session", &s)], json!({"sha256": sha_hex(&data)}).to_string().as_bytes()));
    assert_eq!(fin["ok"], true);
    assert_eq!(std::fs::read(dir.join("par.bin")).unwrap(), data);
}

#[test]
fn a_waiting_piece_gives_up_when_the_page_restarts_the_upload() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    let data = vec![5u8; 2_000_000];
    let meta = json!({"name": "gen.bin", "size": data.len(), "lastModified": 9}).to_string();
    let id = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()))["id"].as_str().unwrap().to_string();
    let (s2, id2, piece) = (s.clone(), id.clone(), data[1_000_000..].to_vec());
    let early = std::thread::spawn(move || put(addr, &s2, &id2, 1_000_000, &piece, wavelink_core::frame::crc32c(&piece)).code);
    std::thread::sleep(std::time::Duration::from_millis(200));
    // The connection dropped and the page started over: the old waiting piece must not write.
    let st = js(&http(addr, "POST", "/api/upload", &[("X-WaveLink-Session", &s)], meta.as_bytes()));
    assert_eq!(st["received"], 0);
    assert_eq!(early.join().unwrap(), 409);
    // Pieces too far ahead are refused straight away.
    assert_eq!(put(addr, &s, &id, 1 << 30, &[1], wavelink_core::frame::crc32c(&[1])).code, 409);
}

#[test]
fn speed_check_reads_and_keeps_nothing() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("in");
    let (srv, addr) = start(dir.clone(), true);
    let s = session(&srv, addr);
    assert_eq!(http(addr, "POST", "/api/speed", &[], &[0u8; 1000]).code, 401, "needs the session");
    let r = http(addr, "POST", "/api/speed", &[("X-WaveLink-Session", &s)], &vec![0u8; 4_000_000]);
    assert_eq!(r.code, 200);
    assert_eq!(js(&r)["received"], 4_000_000);
    let n = std::fs::read_dir(&dir).map(|d| d.count()).unwrap_or(0);
    assert_eq!(n, 0, "nothing saved");
}

#[test]
fn serves_the_wavelink_icon() {
    let tmp = tempfile::tempdir().unwrap();
    let (_srv, addr) = start(tmp.path().join("in"), true);
    let r = http(addr, "GET", "/apple-touch-icon.png", &[], b"");
    assert_eq!(r.code, 200);
    assert!(r.headers.to_lowercase().contains("image/png"));
    assert_eq!(&r.body[1..4], b"PNG");
}
