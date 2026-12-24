//! App state shared by the UI commands, the receiver hooks and the sender threads.

use crossbeam_channel::{bounded, Sender};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "kind")]
pub enum PromptView {
    ConfirmCode { id: u64, peer: String, code: String },
    EnterPin { id: u64, peer: String },
    AcceptOffer { id: u64, peer: String, files: usize, total_bytes: u64, free_bytes: u64 },
    ApproveBrowser { id: u64, what: String },
}

pub enum Answer {
    Yes(bool),
    Pin(Option<String>),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TransferView {
    pub id: String,
    pub name: String,
    pub incoming: bool,
    pub done: u64,
    pub total: u64,
    pub mb_per_s: f64,
    pub state: String, // "active" | "done" | "failed"
    pub message: Option<String>,
    pub finished_at: Option<u64>,
}

pub struct Shared {
    pub app: AppHandle,
    pub data_dir: PathBuf,
    pub downloads: PathBuf,
    pub pin: Mutex<String>,
    pub prompt: Mutex<Option<(PromptView, Sender<Answer>)>>,
    pub transfers: Mutex<HashMap<String, TransferView>>,
    pub history: Mutex<Vec<TransferView>>,
    pub notice: Mutex<Option<String>>,
    pub busy: AtomicU64,
    next_id: AtomicU64,
}

impl Shared {
    pub fn new(app: AppHandle, data_dir: PathBuf, downloads: PathBuf) -> Arc<Self> {
        let history = std::fs::read(data_dir.join("history.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        Arc::new(Shared {
            app,
            data_dir,
            downloads,
            pin: Mutex::new(new_pin()),
            prompt: Mutex::new(None),
            transfers: Mutex::new(HashMap::new()),
            history: Mutex::new(history),
            notice: Mutex::new(None),
            busy: AtomicU64::new(0),
            next_id: AtomicU64::new(1),
        })
    }

    pub fn changed(&self) {
        let _ = self.app.emit("state-changed", ());
    }

    /// Shows a prompt and blocks the calling (network) thread until the user answers.
    pub fn ask(&self, make: impl FnOnce(u64) -> PromptView, timeout: Duration) -> Option<Answer> {
        let id = self.next_id.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = bounded(1);
        *self.prompt.lock().unwrap() = Some((make(id), tx));
        self.changed();
        let _ = tauri::Manager::get_webview_window(&self.app, "main").map(|w| {
            let _ = w.show();
            let _ = w.set_focus();
        });
        let r = rx.recv_timeout(timeout).ok();
        let mut p = self.prompt.lock().unwrap();
        if p.as_ref().map(|(v, _)| prompt_id(v)) == Some(id) {
            *p = None;
        }
        drop(p);
        self.changed();
        r
    }

    pub fn answer(&self, id: u64, a: Answer) {
        if let Some((v, tx)) = self.prompt.lock().unwrap().take() {
            if prompt_id(&v) == id {
                let _ = tx.send(a);
            }
        }
        self.changed();
    }

    pub fn set_notice(&self, msg: impl Into<String>) {
        *self.notice.lock().unwrap() = Some(msg.into());
        self.changed();
    }

    pub fn progress(&self, id: &str, name: &str, incoming: bool, done: u64, total: u64, mbps: f64) {
        let mut t = self.transfers.lock().unwrap();
        let e = t.entry(id.to_string()).or_insert_with(|| TransferView {
            id: id.into(),
            name: name.into(),
            incoming,
            done: 0,
            total,
            mb_per_s: 0.0,
            state: "active".into(),
            message: None,
            finished_at: None,
        });
        e.done = done;
        e.total = total.max(1);
        e.mb_per_s = mbps;
        if !name.is_empty() {
            e.name = name.into();
        }
        drop(t);
        self.changed();
    }

    pub fn finish(&self, id: &str, name: &str, incoming: bool, ok: bool, message: Option<String>) {
        let mut t = self.transfers.lock().unwrap();
        let mut v = t.remove(id).unwrap_or(TransferView {
            id: id.into(),
            name: name.into(),
            incoming,
            done: 0,
            total: 1,
            mb_per_s: 0.0,
            state: "active".into(),
            message: None,
            finished_at: None,
        });
        drop(t);
        v.state = if ok { "done".into() } else { "failed".into() };
        if ok {
            v.done = v.total;
        }
        if !name.is_empty() {
            v.name = name.into();
        }
        v.message = message;
        v.finished_at = Some(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0));
        let mut h = self.history.lock().unwrap();
        h.insert(0, v);
        h.truncate(200);
        let _ = std::fs::write(self.data_dir.join("history.json"), serde_json::to_vec(&*h).unwrap_or_default());
        drop(h);
        self.changed();
    }

    pub fn set_busy(&self, on: bool) {
        let n = if on { self.busy.fetch_add(1, Ordering::SeqCst) + 1 } else { self.busy.fetch_sub(1, Ordering::SeqCst) - 1 };
        crate::platform::keep_awake(n > 0);
    }
}

pub fn prompt_id(v: &PromptView) -> u64 {
    match v {
        PromptView::ConfirmCode { id, .. }
        | PromptView::EnterPin { id, .. }
        | PromptView::AcceptOffer { id, .. }
        | PromptView::ApproveBrowser { id, .. } => *id,
    }
}

pub fn new_pin() -> String {
    use std::time::{SystemTime, UNIX_EPOCH};
    let t = wavelink_core::sender::new_transfer_id();
    let n = u64::from_str_radix(&t[..12], 16).unwrap_or(SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos() as u64);
    format!("{:06}", n % 1_000_000)
}
