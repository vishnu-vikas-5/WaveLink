//! Browser page server on port 52345 (see /protocol/web-page.md): QR token pairing with
//! approval, Range downloads streamed from disk, resumable verified uploads.
//! Plain HTTP: the page is NOT encrypted on the Wi-Fi, and says so.

use crate::source::{read_exact_at, write_all_at};
use crate::{names, storage};
use rand::RngCore;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{IpAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub const PORT: u16 = 52345;
pub const PAGE: &str = include_str!("../../../webpage/index.html");
pub const HASH_JS: &str = include_str!("../../../webpage/hash.js");
/// WaveLink's icon for the browser tab and the iPhone home screen.
pub const ICON_PNG: &[u8] = include_bytes!("../../../webpage/icon.png");
const TOKEN_TTL: Duration = Duration::from_secs(10 * 60);
const SESSION_TTL: Duration = Duration::from_secs(12 * 3600);
const MAX_PIECE: usize = 32 * 1024 * 1024 + 1024;

pub trait WebHooks: Send + Sync {
    /// Blocking: ask the user whether this browser may connect. `what` is like "iPhone (Safari)".
    fn approve_browser(&self, what: &str) -> bool;
    fn on_upload_progress(&self, _name: &str, _received: u64, _total: u64) {}
    fn on_upload_saved(&self, _path: &Path) {}
    fn on_problem(&self, _message: &str) {}
}

#[derive(Clone)]
pub struct SharedFile {
    pub id: String,
    pub path: PathBuf,
    pub name: String,
    pub size: u64,
}

enum ReqState {
    Pending,
    Approved(String),
    Denied,
}

struct Upload {
    name: String,
    size: u64,
    received: u64,
    part: PathBuf,
    meta: PathBuf,
    file: File,
    hasher: Option<Sha256>, // valid while hashed == received
    /// Goes up each time the page starts (or restarts) the upload, so pieces still waiting
    /// from a dropped attempt give up instead of writing.
    generation: u64,
}

pub struct WebServer {
    pub device_name: String,
    pub dir: PathBuf,
    hooks: Arc<dyn WebHooks>,
    files: Mutex<Vec<SharedFile>>,
    tokens: Mutex<HashMap<String, Instant>>,
    requests: Mutex<HashMap<String, ReqState>>,
    sessions: Mutex<HashMap<String, Instant>>,
    uploads: Mutex<HashMap<String, Arc<Mutex<Upload>>>>,
    /// Uploads stopped from this app's Cancel button, so the page's retries get 410 and stop.
    cancelled: Mutex<HashMap<String, Instant>>,
}

const CANCEL_MEMORY: Duration = Duration::from_secs(180);

/// The page may send this many pieces at once over separate connections (more streams fill a
/// Wi-Fi or hotspot link better than one). Pieces are still written in order: a piece that
/// arrives early waits here for the one before it.
pub const PARALLEL: u64 = 3;
const PIECE: u64 = 16 * 1024 * 1024;
const AHEAD_LIMIT: u64 = (PARALLEL + 1) * 2 * PIECE;
const WAIT_FOR_TURN: Duration = Duration::from_secs(120);

/// Closes an upload's file and deletes what arrived. Waits for a piece being written to finish.
fn discard_upload(arc: Arc<Mutex<Upload>>) {
    let (part, meta) = {
        let u = arc.lock().unwrap();
        (u.part.clone(), u.meta.clone())
    };
    let mut arc = arc;
    for _ in 0..100 {
        match Arc::try_unwrap(arc) {
            Ok(m) => {
                drop(m); // closes the file first, so Windows lets us delete it
                break;
            }
            Err(a) => {
                arc = a;
                std::thread::sleep(Duration::from_millis(50));
            }
        }
    }
    let _ = fs::remove_file(&part);
    let _ = fs::remove_file(&meta);
}

fn rand_hex() -> String {
    let mut b = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut b);
    hex::encode(b)
}

impl WebServer {
    pub fn new(device_name: &str, dir: PathBuf, hooks: Arc<dyn WebHooks>) -> Arc<Self> {
        let _ = fs::create_dir_all(&dir);
        Arc::new(WebServer {
            device_name: device_name.into(),
            dir,
            hooks,
            files: Mutex::new(Vec::new()),
            tokens: Mutex::new(HashMap::new()),
            requests: Mutex::new(HashMap::new()),
            sessions: Mutex::new(HashMap::new()),
            uploads: Mutex::new(HashMap::new()),
            cancelled: Mutex::new(HashMap::new()),
        })
    }

    /// One-time token for the QR code. Returns the URL to encode.
    pub fn new_token(&self, lan_ip: &str) -> String {
        let t = rand_hex();
        let mut toks = self.tokens.lock().unwrap();
        toks.retain(|_, at| at.elapsed() < TOKEN_TTL);
        toks.insert(t.clone(), Instant::now());
        format!("http://{lan_ip}:{PORT}/?t={t}")
    }

    pub fn share(&self, paths: &[PathBuf]) {
        let mut f = self.files.lock().unwrap();
        for p in paths {
            if let Ok(m) = fs::metadata(p) {
                if m.is_file() {
                    let name = p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
                    f.push(SharedFile { id: rand_hex()[..16].to_string(), path: p.clone(), name, size: m.len() });
                }
            }
        }
    }

    pub fn shared(&self) -> Vec<SharedFile> {
        self.files.lock().unwrap().clone()
    }

    pub fn unshare(&self, id: &str) {
        self.files.lock().unwrap().retain(|f| f.id != id);
    }

    /// Stop sharing: forget files, tokens and sessions (open pages must be approved again).
    /// Cancel button in the app: stop the browser upload with this file name and delete what
    /// arrived. The page is told (410) on its next request and stops.
    pub fn cancel_upload(&self, name: &str) -> bool {
        let found: Vec<(String, Arc<Mutex<Upload>>)> = {
            let mut map = self.uploads.lock().unwrap();
            let ids: Vec<String> = map.iter().filter(|(_, u)| u.lock().map(|u| u.name == name).unwrap_or(false)).map(|(k, _)| k.clone()).collect();
            ids.into_iter().filter_map(|k| map.remove(&k).map(|u| (k, u))).collect()
        };
        let any = !found.is_empty();
        for (id, arc) in found {
            self.cancelled.lock().unwrap().insert(id, Instant::now());
            discard_upload(arc);
        }
        any
    }

    fn was_cancelled(&self, id: &str) -> bool {
        let mut c = self.cancelled.lock().unwrap();
        c.retain(|_, at| at.elapsed() < CANCEL_MEMORY);
        c.contains_key(id)
    }

    pub fn stop_sharing(&self) {
        self.files.lock().unwrap().clear();
        self.tokens.lock().unwrap().clear();
        self.sessions.lock().unwrap().clear();
        self.requests.lock().unwrap().clear();
    }

    pub fn serve(self: &Arc<Self>, listener: TcpListener) {
        for s in listener.incoming().flatten() {
            let me = Arc::clone(self);
            std::thread::spawn(move || {
                let _ = me.connection(s);
            });
        }
    }

    fn valid_session(&self, s: &str) -> bool {
        let mut ss = self.sessions.lock().unwrap();
        ss.retain(|_, at| at.elapsed() < SESSION_TTL);
        !s.is_empty() && ss.contains_key(s)
    }

    fn connection(self: &Arc<Self>, stream: TcpStream) -> std::io::Result<()> {
        stream.set_read_timeout(Some(Duration::from_secs(60)))?;
        let mut w = stream.try_clone()?;
        let mut r = BufReader::with_capacity(256 * 1024, stream);
        let result = (|| loop {
            let Some(req) = read_request(&mut r)? else { return Ok(()) };
            let keep = !req.header("connection").eq_ignore_ascii_case("close");
            self.route(req, &mut r, &mut w)?;
            if !keep {
                return Ok(());
            }
        })();
        graceful_close(&w, &mut r);
        result
    }

    fn route(self: &Arc<Self>, req: Request, r: &mut BufReader<TcpStream>, w: &mut TcpStream) -> std::io::Result<()> {
        let len: usize = req.header("content-length").parse().unwrap_or(0);
        let path = req.path.clone();
        let session = if !req.header("x-wavelink-session").is_empty() {
            req.header("x-wavelink-session").to_string()
        } else {
            req.query("s").unwrap_or_default()
        };
        // Bodies other than upload pieces are small JSON.
        let small_body = |r: &mut BufReader<TcpStream>| -> std::io::Result<Value> {
            if len > 64 * 1024 {
                return Ok(Value::Null);
            }
            let mut b = vec![0u8; len];
            r.read_exact(&mut b)?;
            Ok(serde_json::from_slice(&b).unwrap_or(Value::Null))
        };
        match (req.method.as_str(), path.as_str()) {
            ("GET", "/") | ("GET", "/index.html") => respond(w, 200, "text/html; charset=utf-8", PAGE.as_bytes()),
            ("GET", "/hash.js") => respond(w, 200, "text/javascript; charset=utf-8", HASH_JS.as_bytes()),
            ("GET", "/icon.png") | ("GET", "/apple-touch-icon.png") | ("GET", "/apple-touch-icon-precomposed.png") | ("GET", "/favicon.ico") => {
                drain(r, len)?;
                respond(w, 200, "image/png", ICON_PNG)
            }
            ("POST", "/api/session") => {
                let body = small_body(r)?;
                let token = body["token"].as_str().unwrap_or("");
                let ok = {
                    let mut t = self.tokens.lock().unwrap();
                    match t.remove(token) {
                        Some(at) => at.elapsed() < TOKEN_TTL,
                        None => false,
                    }
                };
                if !ok {
                    return json_resp(w, 403, &json!({"message": "This QR code has expired or was already used. Show a new one in WaveLink."}));
                }
                let id = rand_hex();
                self.requests.lock().unwrap().insert(id.clone(), ReqState::Pending);
                let me = Arc::clone(self);
                let what = describe_agent(req.header("user-agent"));
                let rid = id.clone();
                std::thread::spawn(move || {
                    let yes = me.hooks.approve_browser(&what);
                    let st = if yes {
                        let s = rand_hex();
                        me.sessions.lock().unwrap().insert(s.clone(), Instant::now());
                        ReqState::Approved(s)
                    } else {
                        ReqState::Denied
                    };
                    me.requests.lock().unwrap().insert(rid, st);
                });
                json_resp(w, 200, &json!({"request": id}))
            }
            ("GET", p) if p.starts_with("/api/session/") => {
                let id = &p["/api/session/".len()..];
                let v = match self.requests.lock().unwrap().get(id) {
                    Some(ReqState::Pending) => json!({"state": "pending"}),
                    Some(ReqState::Approved(s)) => json!({"state": "approved", "session": s}),
                    Some(ReqState::Denied) => json!({"state": "denied"}),
                    None => json!({"state": "unknown"}),
                };
                json_resp(w, 200, &v)
            }
            _ if !self.valid_session(&session) => {
                drain(r, len)?;
                json_resp(w, 401, &json!({"message": "Not connected. Scan the QR code in WaveLink again."}))
            }
            ("GET", "/api/files") => {
                let files: Vec<Value> =
                    self.files.lock().unwrap().iter().map(|f| json!({"id": f.id, "name": f.name, "size": f.size})).collect();
                json_resp(w, 200, &json!({"deviceName": self.device_name, "files": files}))
            }
            ("GET", p) if p.starts_with("/d/") => {
                let id = p[3..].split('/').next().unwrap_or("");
                let f = self.files.lock().unwrap().iter().find(|f| f.id == id).cloned();
                match f {
                    Some(f) => send_file(w, &f, req.header("range")),
                    None => json_resp(w, 404, &json!({"message": "That file is no longer shared."})),
                }
            }
            ("POST", "/api/speed") => {
                // Speed check from the page: read the body and throw it away. Nothing is saved.
                if len > MAX_PIECE {
                    drain(r, len)?;
                    return json_resp(w, 400, &json!({"message": "too large"}));
                }
                drain(r, len)?;
                json_resp(w, 200, &json!({"ok": true, "received": len}))
            }
            ("POST", "/api/upload") => {
                let body = small_body(r)?;
                self.upload_start(w, &body)
            }
            ("PUT", p) if p.starts_with("/api/upload/") => {
                let id = p["/api/upload/".len()..].to_string();
                let offset: u64 = req.query("offset").and_then(|v| v.parse().ok()).unwrap_or(u64::MAX);
                let crc: Option<u32> = req.header("x-chunk-crc32c").parse().ok();
                if len == 0 || len > MAX_PIECE {
                    drain(r, len)?;
                    return json_resp(w, 400, &json!({"message": "piece size must be 1 byte to 32 MiB"}));
                }
                let mut body = vec![0u8; len];
                r.read_exact(&mut body)?;
                self.upload_piece(w, &id, offset, crc, &body)
            }
            ("GET", p) if p.starts_with("/api/upload/") => {
                let id = &p["/api/upload/".len()..];
                match self.uploads.lock().unwrap().get(id) {
                    Some(u) => json_resp(w, 200, &json!({"received": u.lock().unwrap().received})),
                    None => json_resp(w, 404, &json!({"message": "unknown upload"})),
                }
            }
            ("DELETE", p) if p.starts_with("/api/upload/") => {
                // Cancel from the browser: forget the upload and delete what arrived so far.
                drain(r, len)?;
                let id = &p["/api/upload/".len()..];
                let gone = self.uploads.lock().unwrap().remove(id);
                if let Some(arc) = gone {
                    discard_upload(arc);
                }
                json_resp(w, 200, &json!({"ok": true}))
            }
            ("POST", p) if p.starts_with("/api/upload/") && p.ends_with("/finish") => {
                let id = p["/api/upload/".len()..p.len() - "/finish".len()].to_string();
                let body = small_body(r)?;
                self.upload_finish(w, &id, body["sha256"].as_str().unwrap_or(""))
            }
            _ => {
                drain(r, len)?;
                json_resp(w, 404, &json!({"message": "not found"}))
            }
        }
    }

    fn upload_start(&self, w: &mut TcpStream, body: &Value) -> std::io::Result<()> {
        let name = names::sanitize(body["name"].as_str().unwrap_or("file"));
        let name = if cfg!(windows) { names::windows_safe(&name) } else { name };
        let Some(size) = body["size"].as_u64() else {
            return json_resp(w, 400, &json!({"message": "missing size"}));
        };
        let last_modified = body["lastModified"].as_u64().unwrap_or(0);
        let id = hex::encode(&Sha256::digest(format!("{name}|{size}|{last_modified}").as_bytes())[..16]);
        if self.was_cancelled(&id) {
            return json_resp(w, 410, &json!({"message": "Cancelled on the other device."}));
        }
        if let Some(u) = self.uploads.lock().unwrap().get(&id) {
            let mut u = u.lock().unwrap();
            u.generation += 1;
            return json_resp(w, 200, &json!({"id": id, "received": u.received, "pieceSize": PIECE, "parallel": PARALLEL}));
        }
        let part = self.dir.join(format!("{name}.{}.wlup", &id[..8]));
        let meta = self.dir.join(format!("{name}.{}.wlup.json", &id[..8]));
        // Resume after the app restarted: trust only what the metadata says was flushed.
        let mut received = 0u64;
        if let (Ok(m), Ok(pm)) = (fs::read(&meta), fs::metadata(&part)) {
            if let Ok(v) = serde_json::from_slice::<Value>(&m) {
                if v["size"].as_u64() == Some(size) && pm.len() == size {
                    received = v["received"].as_u64().unwrap_or(0).min(size);
                }
            }
        }
        let file = if received > 0 {
            OpenOptions::new().read(true).write(true).open(&part)?
        } else {
            let needed = size + storage::safety_margin(&self.dir);
            let free = storage::free_space(&self.dir);
            if free < needed {
                let msg = crate::receiver::no_space_message(needed, free);
                self.hooks.on_problem(&msg);
                return json_resp(w, 507, &json!({"message": msg}));
            }
            let f = OpenOptions::new().read(true).write(true).create(true).truncate(true).open(&part)?;
            if size > 0 && fs4::fs_std::FileExt::allocate(&f, size).is_err() {
                drop(f);
                let _ = fs::remove_file(&part);
                let msg = crate::receiver::no_space_message(size, storage::free_space(&self.dir));
                return json_resp(w, 507, &json!({"message": msg}));
            }
            f.set_len(size)?;
            f
        };
        let mut u = Upload { name, size, received, part, meta, file, hasher: if received == 0 { Some(Sha256::new()) } else { None }, generation: 0 };
        save_meta(&mut u)?;
        self.uploads.lock().unwrap().insert(id.clone(), Arc::new(Mutex::new(u)));
        json_resp(w, 200, &json!({"id": id, "received": received, "pieceSize": PIECE, "parallel": PARALLEL}))
    }

    fn upload_piece(&self, w: &mut TcpStream, id: &str, offset: u64, crc: Option<u32>, body: &[u8]) -> std::io::Result<()> {
        let Some(u) = self.uploads.lock().unwrap().get(id).cloned() else {
            if self.was_cancelled(id) {
                return json_resp(w, 410, &json!({"message": "Cancelled on the other device."}));
            }
            return json_resp(w, 404, &json!({"message": "unknown upload; start again"}));
        };
        let arc = u;
        let generation = arc.lock().unwrap().generation;
        let deadline = Instant::now() + WAIT_FOR_TURN;
        // Wait for the pieces before this one, which are still arriving on other connections.
        let mut u = loop {
            let u = arc.lock().unwrap();
            if offset + body.len() as u64 > u.size {
                return json_resp(w, 409, &json!({"received": u.received}));
            }
            if offset == u.received {
                break u;
            }
            if offset < u.received || offset - u.received > AHEAD_LIMIT || u.generation != generation || Instant::now() > deadline {
                return json_resp(w, 409, &json!({"received": u.received}));
            }
            drop(u);
            let still = self.uploads.lock().unwrap().get(id).map(|a| Arc::ptr_eq(a, &arc)).unwrap_or(false);
            if !still {
                if self.was_cancelled(id) {
                    return json_resp(w, 410, &json!({"message": "Cancelled on the other device."}));
                }
                return json_resp(w, 404, &json!({"message": "unknown upload; start again"}));
            }
            std::thread::sleep(Duration::from_millis(15));
        };
        if crc != Some(crate::frame::crc32c(body)) {
            return json_resp(w, 422, &json!({"message": "piece damaged in transit; send it again", "received": u.received}));
        }
        if let Err(e) = write_all_at(&u.file, offset, body).and_then(|_| u.file.sync_data()) {
            let msg = if e.raw_os_error() == Some(28) { "The receiving device ran out of space." } else { "Could not write the file." };
            return json_resp(w, 507, &json!({"message": msg}));
        }
        if let Some(h) = u.hasher.as_mut() {
            h.update(body);
        }
        u.received += body.len() as u64;
        save_meta(&mut u)?;
        self.hooks.on_upload_progress(&u.name, u.received, u.size);
        json_resp(w, 200, &json!({"received": u.received}))
    }

    fn upload_finish(&self, w: &mut TcpStream, id: &str, sha: &str) -> std::io::Result<()> {
        let Some(arc) = self.uploads.lock().unwrap().get(id).cloned() else {
            if self.was_cancelled(id) {
                return json_resp(w, 410, &json!({"ok": false, "message": "Cancelled on the other device."}));
            }
            return json_resp(w, 404, &json!({"ok": false, "message": "unknown upload"}));
        };
        let mut u = arc.lock().unwrap();
        if u.received != u.size {
            return json_resp(w, 409, &json!({"ok": false, "received": u.received}));
        }
        let got = match u.hasher.take() {
            Some(h) => hex::encode(h.finalize()),
            None => hash_file(&u.file, u.size)?, // resumed after a restart: re-read from disk
        };
        let ok = got.eq_ignore_ascii_case(sha);
        let target_name = u.name.clone();
        drop(u);
        self.uploads.lock().unwrap().remove(id);
        let u = Arc::try_unwrap(arc).ok().map(|m| m.into_inner().unwrap());
        let Some(u) = u else { return json_resp(w, 500, &json!({"ok": false})) };
        if !ok {
            drop(u.file);
            let _ = fs::remove_file(&u.part);
            let _ = fs::remove_file(&u.meta);
            self.hooks.on_problem("A file from the browser did not arrive intact and was deleted. Send it again.");
            return json_resp(w, 200, &json!({"ok": false, "message": "The file did not arrive intact. Send it again."}));
        }
        u.file.sync_all()?;
        drop(u.file);
        let target = unique_target(&self.dir, &target_name);
        fs::rename(&u.part, &target)?;
        let _ = fs::remove_file(&u.meta);
        self.hooks.on_upload_saved(&target);
        json_resp(w, 200, &json!({"ok": true}))
    }
}

fn save_meta(u: &mut Upload) -> std::io::Result<()> {
    let tmp = u.meta.with_extension("json.tmp");
    fs::write(&tmp, serde_json::to_vec(&json!({"name": u.name, "size": u.size, "received": u.received})).unwrap())?;
    fs::rename(tmp, &u.meta)
}

fn hash_file(f: &File, size: u64) -> std::io::Result<String> {
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 4 * 1024 * 1024];
    let mut off = 0u64;
    while off < size {
        let n = ((size - off) as usize).min(buf.len());
        read_exact_at(f, off, &mut buf[..n])?;
        h.update(&buf[..n]);
        off += n as u64;
    }
    Ok(hex::encode(h.finalize()))
}

fn unique_target(dir: &Path, name: &str) -> PathBuf {
    let first = dir.join(name);
    if !first.exists() {
        return first;
    }
    let (stem, ext) = match name.rfind('.') {
        Some(p) if p > 0 => (&name[..p], &name[p..]),
        _ => (name, ""),
    };
    (1..).map(|n| dir.join(format!("{stem} ({n}){ext}"))).find(|c| !c.exists()).unwrap()
}

fn describe_agent(ua: &str) -> String {
    let dev = if ua.contains("iPhone") {
        "iPhone"
    } else if ua.contains("iPad") {
        "iPad"
    } else if ua.contains("Android") {
        "Android phone"
    } else {
        "computer"
    };
    let browser = if ua.contains("CriOS") || ua.contains("Chrome") {
        "Chrome"
    } else if ua.contains("Firefox") || ua.contains("FxiOS") {
        "Firefox"
    } else if ua.contains("Safari") {
        "Safari"
    } else {
        "browser"
    };
    format!("{dev} ({browser})")
}

// ---------- tiny HTTP/1.1 ----------

pub struct Request {
    pub method: String,
    pub path: String,
    query: String,
    headers: Vec<(String, String)>,
}

impl Request {
    pub fn header(&self, name: &str) -> &str {
        self.headers.iter().find(|(k, _)| k == name).map(|(_, v)| v.as_str()).unwrap_or("")
    }
    pub fn query(&self, key: &str) -> Option<String> {
        self.query.split('&').find_map(|kv| {
            let (k, v) = kv.split_once('=')?;
            (k == key).then(|| percent_decode(v))
        })
    }
}

fn read_request(r: &mut BufReader<TcpStream>) -> std::io::Result<Option<Request>> {
    let mut line = String::new();
    if r.read_line(&mut line)? == 0 {
        return Ok(None);
    }
    let mut parts = line.split_whitespace();
    let (Some(method), Some(target)) = (parts.next(), parts.next()) else { return Ok(None) };
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let mut headers = Vec::new();
    let mut total = line.len();
    loop {
        let mut h = String::new();
        let n = r.read_line(&mut h)?;
        total += n;
        if n == 0 || total > 16 * 1024 {
            return Ok(None);
        }
        let h = h.trim_end();
        if h.is_empty() {
            break;
        }
        if let Some((k, v)) = h.split_once(':') {
            headers.push((k.trim().to_ascii_lowercase(), v.trim().to_string()));
        }
    }
    Ok(Some(Request { method: method.to_string(), path: percent_decode(path), query: query.to_string(), headers }))
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16) {
                out.push(v);
                i += 3;
                continue;
            }
        }
        out.push(if b[i] == b'+' { b' ' } else { b[i] });
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn drain(r: &mut BufReader<TcpStream>, mut len: usize) -> std::io::Result<()> {
    let mut buf = [0u8; 64 * 1024];
    while len > 0 {
        let cap = len.min(buf.len());
        let n = r.read(&mut buf[..cap])?;
        if n == 0 {
            break;
        }
        len -= n;
    }
    Ok(())
}

fn status_text(code: u16) -> &'static str {
    match code {
        200 => "OK",
        206 => "Partial Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        409 => "Conflict",
        410 => "Gone",
        416 => "Range Not Satisfiable",
        422 => "Unprocessable Entity",
        507 => "Insufficient Storage",
        _ => "Error",
    }
}

fn respond(w: &mut TcpStream, code: u16, ctype: &str, body: &[u8]) -> std::io::Result<()> {
    let head = format!(
        "HTTP/1.1 {code} {}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n",
        status_text(code),
        body.len()
    );
    w.write_all(head.as_bytes())?;
    w.write_all(body)?;
    w.flush()
}

fn json_resp(w: &mut TcpStream, code: u16, v: &Value) -> std::io::Result<()> {
    respond(w, code, "application/json", v.to_string().as_bytes())
}

/// Parses a single `bytes=` range against `size`. `Err(())` means unsatisfiable.
pub fn parse_range(h: &str, size: u64) -> Option<Result<(u64, u64), ()>> {
    let spec = h.trim().strip_prefix("bytes=")?;
    if spec.contains(',') {
        return None; // several ranges: serve the whole file
    }
    let (a, b) = spec.split_once('-')?;
    let r = if a.is_empty() {
        let n: u64 = b.trim().parse().ok()?;
        if n == 0 || size == 0 {
            Err(())
        } else {
            Ok((size - n.min(size), size - 1))
        }
    } else {
        let start: u64 = a.trim().parse().ok()?;
        let end: u64 = if b.trim().is_empty() { size.saturating_sub(1) } else { b.trim().parse::<u64>().ok()?.min(size.saturating_sub(1)) };
        if start >= size || start > end {
            Err(())
        } else {
            Ok((start, end))
        }
    };
    Some(r)
}

fn send_file(w: &mut TcpStream, f: &SharedFile, range: &str) -> std::io::Result<()> {
    let file = match File::open(&f.path) {
        Ok(x) => x,
        Err(_) => return json_resp(w, 404, &json!({"message": "That file is gone."})),
    };
    let size = file.metadata()?.len();
    let disp = format!(
        "attachment; filename=\"{}\"; filename*=UTF-8''{}",
        f.name.replace(['"', '\\', '\r', '\n'], "_"),
        f.name.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-._~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect::<String>()
    );
    let etag = format!("\"{:x}-{}\"", size, f.id);
    let (code, start, end) = match if range.is_empty() { None } else { parse_range(range, size) } {
        Some(Ok((s, e))) => (206, s, e),
        Some(Err(())) => {
            let head = format!("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{size}\r\nContent-Length: 0\r\n\r\n");
            return w.write_all(head.as_bytes());
        }
        None => (200, 0, size.saturating_sub(1)),
    };
    let len = if size == 0 { 0 } else { end - start + 1 };
    let mut head = format!(
        "HTTP/1.1 {code} {}\r\nContent-Type: application/octet-stream\r\nContent-Disposition: {disp}\r\nAccept-Ranges: bytes\r\nETag: {etag}\r\nContent-Length: {len}\r\nCache-Control: no-store\r\n",
        status_text(code)
    );
    if code == 206 {
        head.push_str(&format!("Content-Range: bytes {start}-{end}/{size}\r\n"));
    }
    head.push_str("\r\n");
    w.write_all(head.as_bytes())?;
    // Stream from disk; never hold the file in memory.
    let mut buf = vec![0u8; 1024 * 1024];
    let mut off = start;
    let mut left = len;
    while left > 0 {
        let n = (left as usize).min(buf.len());
        read_exact_at(&file, off, &mut buf[..n])?;
        w.write_all(&buf[..n])?;
        off += n as u64;
        left -= n as u64;
    }
    w.flush()
}

/// Close so the browser gets the whole response: send FIN, then read until the browser closes
/// (or 2 s pass). Closing a socket that still has unread input makes Windows (and other systems)
/// send a reset, which can throw away the response the browser has not read yet.
fn graceful_close(w: &TcpStream, r: &mut BufReader<TcpStream>) {
    let _ = w.shutdown(std::net::Shutdown::Write);
    let _ = r.get_ref().set_read_timeout(Some(Duration::from_secs(2)));
    let mut buf = [0u8; 16 * 1024];
    let mut left = 4 * 1024 * 1024usize;
    while left > 0 {
        match r.read(&mut buf) {
            Ok(0) | Err(_) => break,
            Ok(n) => left = left.saturating_sub(n),
        }
    }
}

/// Picks the address to put in the browser page's QR code.
///
/// `default_v4` is the address of the default route (may be absent). `cands` are this device's
/// interface addresses as (interface name, address). Order of preference:
/// 1. the default-route IPv4, if it is a private LAN address (10/8, 172.16/12, 192.168/16);
/// 2. any other private IPv4 on a non-virtual interface;
/// 3. a global or unique-local IPv6 address, in brackets.
///
/// Step 3 matters for iPhone Personal Hotspot on iOS 18 and later: every client there gets the same
/// IPv4 address (192.0.0.2), which is not reachable, while IPv6 still works.
pub fn choose_host(default_v4: Option<IpAddr>, cands: &[(String, IpAddr)]) -> Option<String> {
    let virt = |n: &str| {
        let n = n.to_ascii_lowercase();
        ["vethernet", "virtualbox", "vmware", "vmnet", "wsl", "hyper-v", "docker", "tailscale", "zerotier", "loopback", "isatap", "teredo", "openvpn", "wireguard"]
            .iter()
            .any(|v| n.contains(v))
            || ["utun", "tun", "tap", "ppp"].iter().any(|v| n.starts_with(v))
    };
    let private_v4 = |ip: &IpAddr| match ip {
        IpAddr::V4(a) => a.is_private(),
        _ => false,
    };
    if let Some(d) = default_v4 {
        if private_v4(&d) && cands.iter().any(|(n, ip)| *ip == d && !virt(n)) {
            return Some(d.to_string());
        }
    }
    if let Some((_, ip)) = cands.iter().find(|(n, ip)| !virt(n) && private_v4(ip)) {
        return Some(ip.to_string());
    }
    let v6_ok = |ip: &IpAddr, global: bool| match ip {
        IpAddr::V6(a) => {
            let s0 = a.segments()[0];
            if global { (s0 & 0xe000) == 0x2000 } else { (s0 & 0xfe00) == 0xfc00 }
        }
        _ => false,
    };
    for global in [true, false] {
        if let Some((_, ip)) = cands.iter().find(|(n, ip)| !virt(n) && v6_ok(ip, global)) {
            return Some(format!("[{ip}]"));
        }
    }
    default_v4.map(|d| d.to_string())
}

#[cfg(test)]
mod host_tests {
    use super::choose_host;
    use std::net::IpAddr;

    fn c(n: &str, a: &str) -> (String, IpAddr) {
        (n.to_string(), a.parse().unwrap())
    }

    #[test]
    fn home_wifi_uses_ipv4() {
        let cands = [c("Wi-Fi", "192.168.1.20"), c("Wi-Fi", "2401:db8::20"), c("vEthernet (WSL)", "172.28.0.1")];
        assert_eq!(choose_host(Some("192.168.1.20".parse().unwrap()), &cands).as_deref(), Some("192.168.1.20"));
    }

    #[test]
    fn old_iphone_hotspot_uses_172_20_10() {
        let cands = [c("Wi-Fi", "172.20.10.3")];
        assert_eq!(choose_host(Some("172.20.10.3".parse().unwrap()), &cands).as_deref(), Some("172.20.10.3"));
    }

    #[test]
    fn ios18_hotspot_falls_back_to_ipv6() {
        let cands = [c("Wi-Fi", "192.0.0.2"), c("Wi-Fi", "fe80::1"), c("Wi-Fi", "2401:4900:1:2::5"), c("vEthernet (WSL)", "172.28.0.1")];
        assert_eq!(choose_host(Some("192.0.0.2".parse().unwrap()), &cands).as_deref(), Some("[2401:4900:1:2::5]"));
    }

    #[test]
    fn vpn_default_route_is_skipped() {
        let cands = [c("Tailscale", "100.64.0.1"), c("Wi-Fi", "10.0.0.7")];
        assert_eq!(choose_host(Some("100.64.0.1".parse().unwrap()), &cands).as_deref(), Some("10.0.0.7"));
    }
}
