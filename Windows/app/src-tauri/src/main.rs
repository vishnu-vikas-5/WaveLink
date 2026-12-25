//! WaveLink for Windows: Tauri v2 shell around wavelink-core (protocol v2).
//! UNTESTED on Windows: built in CI (windows-latest); see TESTING.md for the manual checks.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod discovery;
mod platform;
mod state;

use state::{Answer, PromptView, Shared};
use std::net::{SocketAddr, TcpListener, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tauri::menu::{Menu, MenuItem};
use tauri::tray::TrayIconBuilder;
use tauri::{Emitter, Manager, State, WindowEvent};
use tauri_plugin_notification::NotificationExt;
use wavelink_core::identity::Identity;
use wavelink_core::messages::Offer;
use wavelink_core::receiver::{DeviceInfo, Receiver, ReceiverHooks};
use wavelink_core::sender::{self, SendOptions, SenderHooks};
use wavelink_core::source::{FileSource, Source};
use wavelink_core::trust::TrustStore;

struct AppCore {
    shared: Arc<Shared>,
    web: Arc<wavelink_core::web::WebServer>,
    web_url: std::sync::Mutex<Option<String>>,
    identity: Arc<Identity>,
    trust: Arc<TrustStore>,
    device_id: String,
    device_name: String,
    discovery: Option<discovery::Discovery>,
}

// ---------- identity with the key protected by DPAPI on Windows ----------

fn load_identity(dir: &Path, name: &str) -> Identity {
    let cert = dir.join("identity.cert.der");
    let key = dir.join("identity.key.dpapi");
    if let (Ok(c), Ok(k)) = (std::fs::read(&cert), std::fs::read(&key)) {
        if let Some(k) = platform::unprotect(&k) {
            return Identity { cert_der: c, key_pkcs8: k };
        }
    }
    let id = Identity::generate(name).expect("could not create identity");
    let _ = std::fs::create_dir_all(dir);
    let _ = std::fs::write(&cert, &id.cert_der);
    if let Some(p) = platform::protect(&id.key_pkcs8) {
        let _ = std::fs::write(&key, p);
    }
    id
}

// ---------- receiver hooks ----------

struct Hooks {
    shared: Arc<Shared>,
    started: std::sync::Mutex<Option<(Instant, u64)>>,
}

impl ReceiverHooks for Hooks {
    fn current_pin(&self) -> String {
        self.shared.pin.lock().unwrap().clone()
    }
    fn confirm_pairing(&self, peer: &str, code: &str) -> bool {
        let code = wavelink_core::sas::display(code);
        matches!(
            self.shared.ask(|id| PromptView::ConfirmCode { id, peer: peer.into(), code }, Duration::from_secs(120)),
            Some(Answer::Yes(true))
        )
    }
    fn accept_offer(&self, peer: &str, offer: &Offer) -> bool {
        let free = wavelink_core::storage::free_space(&self.shared.downloads);
        matches!(
            self.shared.ask(
                |id| PromptView::AcceptOffer { id, peer: peer.into(), files: offer.files.len(), total_bytes: offer.total_size, free_bytes: free },
                Duration::from_secs(120)
            ),
            Some(Answer::Yes(true))
        )
    }
    fn on_progress(&self, tid: &str, received: u64, total: u64) {
        let mut s = self.started.lock().unwrap();
        let (t0, b0) = *s.get_or_insert((Instant::now(), received));
        let el = t0.elapsed().as_secs_f64();
        let mbps = if el > 0.0 { (received - b0.min(received)) as f64 / el / 1e6 } else { 0.0 };
        if !self.shared.cancels.lock().unwrap().contains_key(tid) {
            self.shared.cancel_flag(tid);
        }
        self.shared.progress(tid, "Incoming transfer", true, received, total, mbps);
    }
    fn should_cancel(&self, tid: &str) -> bool {
        if !self.shared.is_cancelled(tid) {
            return false;
        }
        *self.started.lock().unwrap() = None;
        self.shared.finish(tid, "", true, false, Some(state::CANCELLED.into()));
        true
    }
    fn on_file_saved(&self, tid: &str, path: &Path) {
        *self.started.lock().unwrap() = None;
        let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        self.shared.finish(tid, &name, true, true, None);
        let _ = self.shared.app.notification().builder().title("File received").body("Saved and verified in Downloads\\WaveLink").show();
    }
    fn on_problem(&self, tid: &str, message: &str) {
        // A transfer that was showing as active has ended: move it to history with the reason.
        if self.shared.transfers.lock().unwrap().contains_key(tid) {
            *self.started.lock().unwrap() = None;
            self.shared.finish(tid, "", true, false, Some(message.into()));
        }
        self.shared.set_notice(message);
    }
    fn on_busy(&self, busy: bool) {
        self.shared.set_busy(busy);
    }
}

// ---------- browser page (iPhone) ----------

struct WebHooksImpl {
    shared: Arc<Shared>,
}

impl wavelink_core::web::WebHooks for WebHooksImpl {
    fn approve_browser(&self, what: &str) -> bool {
        matches!(
            self.shared.ask(|id| PromptView::ApproveBrowser { id, what: what.into() }, Duration::from_secs(120)),
            Some(Answer::Yes(true))
        )
    }
    fn on_upload_progress(&self, name: &str, received: u64, total: u64) {
        let id = format!("web-{name}-{total}");
        if !self.shared.cancels.lock().unwrap().contains_key(&id) {
            self.shared.cancel_flag(&id); // shows the Cancel button
        }
        self.shared.progress(&id, name, true, received, total, 0.0);
    }
    fn on_upload_saved(&self, path: &Path) {
        let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        let total = std::fs::metadata(path).map(|m| m.len()).unwrap_or(0);
        self.shared.finish(&format!("web-{name}-{total}"), &name, true, true, None);
        let _ = self.shared.app.notification().builder().title("File received").body("Saved and verified in Downloads\\WaveLink").show();
    }
    fn on_problem(&self, message: &str) {
        self.shared.set_notice(message);
    }
}

/// This PC's address for the browser page's QR code (no packet is sent). See
/// wavelink_core::web::choose_host: private IPv4 first, then IPv6 (needed on iOS 18+ iPhone hotspots).
fn lan_ip() -> String {
    let default_v4 = std::net::UdpSocket::bind("0.0.0.0:0")
        .and_then(|s| {
            s.connect("10.255.255.255:1")?;
            s.local_addr()
        })
        .map(|a| a.ip())
        .ok();
    let cands: Vec<(String, std::net::IpAddr)> = if_addrs::get_if_addrs()
        .map(|v| v.into_iter().filter(|i| !i.is_loopback()).map(|i| (i.name.clone(), i.ip())).collect())
        .unwrap_or_default();
    wavelink_core::web::choose_host(default_v4, &cands).unwrap_or_else(|| "127.0.0.1".into())
}

fn qr_svg(text: &str) -> String {
    qrcode::QrCode::new(text.as_bytes())
        .map(|c| c.render::<qrcode::render::svg::Color>().min_dimensions(220, 220).quiet_zone(true).build())
        .unwrap_or_default()
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct WebView {
    url: Option<String>,
    qr_svg: Option<String>,
    files: Vec<serde_json::Value>,
}

#[tauri::command]
fn web_state(core: State<'_, AppCore>) -> WebView {
    let url = core.web_url.lock().unwrap().clone();
    WebView {
        qr_svg: url.as_deref().map(qr_svg),
        url,
        files: core.web.shared().iter().map(|f| serde_json::json!({"id": f.id, "name": f.name, "size": f.size})).collect(),
    }
}

/// Shows a fresh one-time QR code (valid 10 minutes) and optionally adds files to share.
#[tauri::command]
fn web_share(app: tauri::AppHandle, core: State<'_, AppCore>, pick: bool) {
    if pick {
        use tauri_plugin_dialog::DialogExt;
        if let Some(picked) = app.dialog().file().blocking_pick_files() {
            let files: Vec<PathBuf> = picked.into_iter().filter_map(|f| f.into_path().ok()).collect();
            core.web.share(&files);
        }
    }
    *core.web_url.lock().unwrap() = Some(core.web.new_token(&lan_ip()));
    core.shared.changed();
}

#[tauri::command]
fn web_stop(core: State<'_, AppCore>) {
    core.web.stop_sharing();
    *core.web_url.lock().unwrap() = None;
    core.shared.changed();
}

// ---------- sending ----------

struct TxHooks {
    shared: Arc<Shared>,
    tid: String,
    name: String,
    t0: Instant,
}

impl SenderHooks for TxHooks {
    fn confirm_pairing(&self, peer: &str, code: &str) -> bool {
        let code = wavelink_core::sas::display(code);
        matches!(
            self.shared.ask(|id| PromptView::ConfirmCode { id, peer: peer.into(), code }, Duration::from_secs(120)),
            Some(Answer::Yes(true))
        )
    }
    fn on_progress(&self, durable: u64, total: u64) {
        let el = self.t0.elapsed().as_secs_f64();
        self.shared.progress(&self.tid, &self.name, false, durable, total, if el > 0.0 { durable as f64 / el / 1e6 } else { 0.0 });
    }
}

fn send_paths(core: &AppCore, paths: Vec<PathBuf>, peer: discovery::Peer) {
    let shared = Arc::clone(&core.shared);
    let identity = Arc::clone(&core.identity);
    let trust = Arc::clone(&core.trust);
    let (device_id, device_name) = (core.device_id.clone(), core.device_name.clone());
    std::thread::spawn(move || {
        if platform::wifi_band().as_deref() == Some("2.4 GHz") {
            shared.set_notice("This PC is on 2.4 GHz Wi-Fi, which is usually too slow for big files. Switch to a 5 GHz network if you can.");
        }
        let v2_port = match peer.v2_port {
            Some(p) => p,
            None => {
                let me = wavelink_core::negotiate::V1Hello {
                    device_id: device_id.clone(),
                    device_name: device_name.clone(),
                    device_type: "windows".into(),
                    protocol_version: 2,
                    capabilities: vec!["resume".into()],
                    v2_port: Some(wavelink_core::V2_PORT),
                };
                let addr: SocketAddr = match (peer.host.as_str(), peer.v1_port).to_socket_addrs().ok().and_then(|mut a| a.next()) {
                    Some(a) => a,
                    None => return shared.set_notice("Could not reach that device."),
                };
                match wavelink_core::negotiate::probe(addr, &me) {
                    Ok(wavelink_core::negotiate::Choice::V2(p)) => p,
                    Ok(wavelink_core::negotiate::Choice::V1(_)) => {
                        return shared.set_notice(format!("{} runs an older WaveLink. Update it to send from Windows.", peer.name))
                    }
                    Err(_) => {
                        return shared.set_notice("Your devices can see each other but cannot connect. The Wi-Fi may be a guest network or have client isolation turned on; try a home network or a phone hotspot.")
                    }
                }
            }
        };
        let sources: Vec<Arc<dyn Source>> = match paths.iter().map(|p| FileSource::open(p).map(|s| Arc::new(s) as Arc<dyn Source>)).collect() {
            Ok(s) => s,
            Err(_) => return shared.set_notice("WaveLink could not open one of the files."),
        };
        let name = if sources.len() == 1 { sources[0].name().to_string() } else { format!("{} files", sources.len()) };
        let addr: SocketAddr = match (peer.host.as_str(), v2_port).to_socket_addrs().ok().and_then(|mut a| a.next()) {
            Some(a) => a,
            None => return,
        };
        let tid = sender::new_transfer_id();
        let hooks = TxHooks { shared: Arc::clone(&shared), tid: tid.clone(), name: name.clone(), t0: Instant::now() };
        let cancel = shared.cancel_flag(&tid);
        let mut opts = SendOptions {
            transfer_id: Some(tid.clone()),
            cancel: Some(Arc::clone(&cancel)),
            device_id,
            device_name,
            device_type: "windows".into(),
            ..Default::default()
        };
        shared.set_busy(true);
        let result = loop {
            match sender::send_with_retry(addr, &identity, &trust, &sources, &opts, &hooks, 30, Duration::from_secs(2)) {
                Err(wavelink_core::Error::PairingFailed) if opts.pin.is_none() => {
                    match shared.ask(|id| PromptView::EnterPin { id, peer: peer.name.clone() }, Duration::from_secs(300)) {
                        Some(Answer::Pin(Some(p))) if p.len() == 6 => opts.pin = Some(p),
                        _ => break Err(wavelink_core::Error::PairingFailed),
                    }
                }
                other => break other,
            }
        };
        shared.set_busy(false);
        match result {
            Ok(_) => {
                shared.finish(&tid, &name, false, true, None);
                let _ = shared.app.notification().builder().title("File sent").body(format!("Sent and verified on {}", peer.name)).show();
            }
            Err(e) => {
                let msg = match &e {
                    wavelink_core::Error::NoSpace { needed, free } => wavelink_core::receiver::no_space_message(*needed, *free),
                    wavelink_core::Error::Refused { message, .. } => message.clone(),
                    wavelink_core::Error::PairingFailed => "Pairing was not completed.".into(),
                    wavelink_core::Error::IdentityChanged => e.to_string(),
                    wavelink_core::Error::Cancelled if cancel.load(std::sync::atomic::Ordering::SeqCst) => state::CANCELLED.into(),
                    wavelink_core::Error::Cancelled => "The other device cancelled the transfer.".into(),
                    _ => "The connection kept dropping. Send again to continue where it stopped.".into(),
                };
                shared.finish(&tid, &name, false, false, Some(msg.clone()));
                if msg != state::CANCELLED {
                    shared.set_notice(msg);
                }
            }
        }
    });
}

// ---------- commands ----------

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct StateView {
    device_name: String,
    pin: String,
    peers: Vec<discovery::Peer>,
    trusted: Vec<wavelink_core::trust::TrustedDevice>,
    transfers: Vec<state::TransferView>,
    history: Vec<state::TransferView>,
    prompt: Option<PromptView>,
    notice: Option<String>,
    downloads: String,
    firewall_done: bool,
}

#[tauri::command]
fn get_state(core: State<'_, AppCore>) -> StateView {
    let s = &core.shared;
    let mut peers: Vec<_> = core.discovery.as_ref().map(|d| d.peers.lock().unwrap().values().cloned().collect()).unwrap_or_default();
    peers.sort_by(|a, b| a.name.cmp(&b.name));
    StateView {
        device_name: core.device_name.clone(),
        pin: s.pin.lock().unwrap().clone(),
        peers,
        trusted: core.trust.list(),
        transfers: s.transfers.lock().unwrap().values().cloned().collect(),
        history: s.history.lock().unwrap().iter().take(50).cloned().collect(),
        prompt: s.prompt.lock().unwrap().as_ref().map(|(v, _)| v.clone()),
        notice: s.notice.lock().unwrap().clone(),
        downloads: s.downloads.to_string_lossy().into_owned(),
        firewall_done: s.data_dir.join("firewall-done").exists(),
    }
}

fn find_peer(core: &AppCore, id: &str) -> Option<discovery::Peer> {
    core.discovery.as_ref()?.peers.lock().unwrap().values().find(|p| p.id == id).cloned()
}

#[tauri::command]
fn send_to(core: State<'_, AppCore>, peer_id: String, paths: Vec<String>) -> Result<(), String> {
    let peer = find_peer(&core, &peer_id).ok_or("That device is no longer visible.")?;
    let files: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).filter(|p| p.is_file()).collect();
    if files.is_empty() {
        return Err("Choose one or more files (folders are not supported yet).".into());
    }
    send_paths(&core, files, peer);
    Ok(())
}

#[tauri::command]
fn pick_and_send(app: tauri::AppHandle, core: State<'_, AppCore>, peer_id: String) -> Result<(), String> {
    use tauri_plugin_dialog::DialogExt;
    let peer = find_peer(&core, &peer_id).ok_or("That device is no longer visible.")?;
    let Some(picked) = app.dialog().file().blocking_pick_files() else { return Ok(()) };
    let files: Vec<PathBuf> = picked.into_iter().filter_map(|f| f.into_path().ok()).collect();
    if !files.is_empty() {
        send_paths(&core, files, peer);
    }
    Ok(())
}

#[tauri::command]
fn answer_prompt(core: State<'_, AppCore>, id: u64, yes: bool, pin: Option<String>) {
    let a = match pin {
        Some(p) => Answer::Pin(Some(p)),
        None => Answer::Yes(yes),
    };
    core.shared.answer(id, a);
}

#[tauri::command]
fn clear_history(core: State<'_, AppCore>) {
    core.shared.clear_history();
}

#[tauri::command]
fn cancel_transfer(core: State<'_, AppCore>, id: String) {
    if id.starts_with("web-") {
        // A browser (iPhone) upload: stop it in the page server, which deletes what arrived
        // and tells the page on its next request.
        let name = core.shared.transfers.lock().unwrap().get(&id).map(|t| t.name.clone());
        if let Some(name) = name {
            core.web.cancel_upload(&name);
            core.shared.finish(&id, &name, true, false, Some(state::CANCELLED.into()));
        }
        return;
    }
    core.shared.cancel(&id);
}

#[tauri::command]
fn new_pin(core: State<'_, AppCore>) {
    *core.shared.pin.lock().unwrap() = state::new_pin();
    core.shared.changed();
}

#[tauri::command]
fn forget_device(core: State<'_, AppCore>, fingerprint: String) {
    let _ = core.trust.remove(&fingerprint);
    core.shared.changed();
}

#[tauri::command]
fn clear_notice(core: State<'_, AppCore>) {
    *core.shared.notice.lock().unwrap() = None;
    core.shared.changed();
}

#[tauri::command]
fn speed_test(core: State<'_, AppCore>, peer_id: String) -> Result<String, String> {
    let peer = find_peer(&core, &peer_id).ok_or("That device is no longer visible.")?;
    let addr: SocketAddr = (peer.host.as_str(), wavelink_core::speedtest::PORT)
        .to_socket_addrs()
        .ok()
        .and_then(|mut a| a.next())
        .ok_or("Could not reach that device.")?;
    let r = wavelink_core::speedtest::run(addr, 30, |_, _| {})
        .map_err(|_| "Could not reach the other device's speed test. Make sure WaveLink is open and up to date on both devices.".to_string())?;
    let goal = if r.minutes_for_20gb() <= 10.0 { "met" } else { "not met" };
    Ok(format!("Measured {:.1} MB/s ({:.0} Mbps), counted by the receiving device. {} 10-minute goal: {goal}.", r.mb_per_s(), r.mb_per_s() * 8.0, r.verdict()))
}

#[tauri::command]
fn open_downloads(core: State<'_, AppCore>) {
    let _ = std::process::Command::new(if cfg!(windows) { "explorer" } else { "xdg-open" }).arg(&core.shared.downloads).spawn();
}

#[tauri::command]
fn allow_firewall(core: State<'_, AppCore>) -> Result<(), String> {
    platform::add_firewall_rule().map_err(|_| "Windows did not add the firewall rule. You can allow WaveLink later in Windows Security > Firewall.".to_string())?;
    let _ = std::fs::write(core.shared.data_dir.join("firewall-done"), b"1");
    core.shared.changed();
    Ok(())
}

#[tauri::command]
fn set_autostart(app: tauri::AppHandle, on: bool) -> Result<(), String> {
    use tauri_plugin_autostart::ManagerExt;
    let m = app.autolaunch();
    (if on { m.enable() } else { m.disable() }).map_err(|e| e.to_string())
}

#[tauri::command]
fn get_autostart(app: tauri::AppHandle) -> bool {
    use tauri_plugin_autostart::ManagerExt;
    app.autolaunch().is_enabled().unwrap_or(false)
}

fn paths_from_args(args: &[String]) -> Vec<String> {
    match args.iter().position(|a| a == "--send") {
        Some(i) => args[i + 1..].to_vec(),
        None => vec![],
    }
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, args, _cwd| {
            // "Send with WaveLink" from Explorer while the app is already running.
            let paths = paths_from_args(&args);
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.show();
                let _ = w.set_focus();
            }
            if !paths.is_empty() {
                let _ = app.emit("send-request", paths);
            }
        }))
        .plugin(tauri_plugin_notification::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_autostart::init(tauri_plugin_autostart::MacosLauncher::LaunchAgent, Some(vec!["--minimized"])))
        .setup(|app| {
            let handle = app.handle().clone();
            let data_dir = app.path().app_data_dir().unwrap_or_else(|_| std::env::temp_dir().join("WaveLink"));
            let _ = std::fs::create_dir_all(&data_dir);
            let downloads = dirs::download_dir().unwrap_or_else(|| data_dir.clone()).join("WaveLink");
            let _ = std::fs::create_dir_all(&downloads);
            let device_name = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows PC".into());
            let id_file = data_dir.join("device-id");
            let device_id = std::fs::read_to_string(&id_file).ok().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| {
                let s = sender::new_transfer_id();
                let _ = std::fs::write(&id_file, &s);
                s
            });
            let shared = Shared::new(handle.clone(), data_dir.clone(), downloads.clone());
            let identity = Arc::new(load_identity(&data_dir, &device_name));
            let trust = Arc::new(TrustStore::open(data_dir.join("trusted.json")));

            // v2 receiver (TLS) on 52343.
            match Receiver::new(
                downloads.clone(),
                DeviceInfo { device_id: device_id.clone(), device_name: device_name.clone(), device_type: "windows".into() },
                Arc::clone(&identity),
                Arc::clone(&trust),
                Arc::new(Hooks { shared: Arc::clone(&shared), started: Default::default() }),
            ) {
                Ok(rx) => match TcpListener::bind(("0.0.0.0", wavelink_core::V2_PORT)) {
                    Ok(l) => {
                        std::thread::spawn(move || rx.serve(l));
                    }
                    Err(_) => shared.set_notice("Port 52343 is in use, so this PC cannot receive. Close other copies of WaveLink."),
                },
                Err(_) => shared.set_notice("WaveLink could not start its receiver."),
            }
            // Answer v2 negotiation on the v1 port so phones and Macs find the v2 port.
            if let Ok(l) = TcpListener::bind(("0.0.0.0", wavelink_core::V1_PORT)) {
                let me = wavelink_core::negotiate::V1Hello {
                    device_id: device_id.clone(),
                    device_name: device_name.clone(),
                    device_type: "windows".into(),
                    protocol_version: 2,
                    capabilities: vec!["resume".into()],
                    v2_port: Some(wavelink_core::V2_PORT),
                };
                std::thread::spawn(move || wavelink_core::negotiate::serve_v1_hello(l, me));
            }
            // Speed test receiver on 52344.
            if let Ok(l) = TcpListener::bind(("0.0.0.0", wavelink_core::speedtest::PORT)) {
                let s2 = Arc::clone(&shared);
                std::thread::spawn(move || {
                    wavelink_core::speedtest::serve(l, move |r| {
                        s2.set_notice(format!("Speed test received: {:.1} MB/s. {}", r.mb_per_s(), r.verdict()))
                    })
                });
            }
            // Browser page for iPhone (plain HTTP on 52345; the page says it is not encrypted).
            let web = wavelink_core::web::WebServer::new(&device_name, downloads.clone(), Arc::new(WebHooksImpl { shared: Arc::clone(&shared) }));
            match TcpListener::bind(("0.0.0.0", wavelink_core::web::PORT)) {
                Ok(l) => {
                    let w2 = Arc::clone(&web);
                    std::thread::spawn(move || w2.serve(l));
                }
                Err(_) => shared.set_notice("Port 52345 is in use, so the iPhone page is not available."),
            }
            // Also listen on IPv6: on iOS 18+ iPhone hotspots the iPhone can only reach this PC over IPv6.
            if let Ok(l6) = TcpListener::bind(("::", wavelink_core::web::PORT)) {
                let w6 = Arc::clone(&web);
                std::thread::spawn(move || w6.serve(l6));
            }
            let discovery = discovery::start(&device_id, &device_name);
            let _ = platform::register_context_menu();

            // Tray icon: Show / Quit. Closing the window hides it to the tray.
            let show = MenuItem::with_id(app, "show", "Show WaveLink", true, None::<&str>)?;
            let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&show, &quit])?;
            TrayIconBuilder::new()
                .icon(app.default_window_icon().cloned().unwrap())
                .tooltip("WaveLink")
                .menu(&menu)
                .on_menu_event(|app, e| match e.id.as_ref() {
                    "show" => {
                        if let Some(w) = app.get_webview_window("main") {
                            let _ = w.show();
                            let _ = w.set_focus();
                        }
                    }
                    "quit" => app.exit(0),
                    _ => {}
                })
                .build(app)?;

            let first_paths = paths_from_args(&std::env::args().collect::<Vec<_>>());
            if std::env::args().any(|a| a == "--minimized") {
                if let Some(w) = app.get_webview_window("main") {
                    let _ = w.hide();
                }
            }
            app.manage(AppCore { shared, web, web_url: Default::default(), identity, trust, device_id, device_name, discovery });
            if !first_paths.is_empty() {
                let h = handle.clone();
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(1500));
                    let _ = h.emit("send-request", first_paths);
                });
            }
            Ok(())
        })
        .on_window_event(|window, event| match event {
            WindowEvent::CloseRequested { api, .. } => {
                api.prevent_close();
                let _ = window.hide();
            }
            WindowEvent::DragDrop(tauri::DragDropEvent::Drop { paths, .. }) => {
                let list: Vec<String> = paths.iter().map(|p| p.to_string_lossy().into_owned()).collect();
                let _ = window.emit("send-request", list);
            }
            _ => {}
        })
        .invoke_handler(tauri::generate_handler![
            get_state, send_to, pick_and_send, answer_prompt, new_pin, forget_device, clear_notice,
            speed_test, open_downloads, allow_firewall, set_autostart, get_autostart, web_state, web_share, web_stop, cancel_transfer, clear_history
        ])
        .run(tauri::generate_context!())
        .expect("error while running WaveLink");
}
