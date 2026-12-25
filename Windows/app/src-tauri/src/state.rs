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
// rename_all names the variants ("acceptOffer"); rename_all_fields names their fields
// ("totalBytes"), which is what ui/app.js reads.
#[serde(rename_all = "camelCase", rename_all_fields = "camelCase", tag = "kind")]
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
    /// When the transfer started (ms since 1970) and, once finished, how long it took.
    #[serde(default)]
    pub started_ms: u64,
    #[serde(default)]
    pub took_secs: Option<f64>,
    /// Whether the Cancel button can stop it.
    #[serde(default)]
    pub cancellable: bool,
    /// Bytes already there when this run started (a resume), for the speed figure.
    #[serde(skip)]
    pub start_done: u64,
}

pub const CANCELLED: &str = "Cancelled.";

/// Returns a new cancel flag for this transfer; the Cancel button sets it.
impl Shared {
    pub fn cancel_flag(&self, id: &str) -> Arc<std::sync::atomic::AtomicBool> {
        let f = Arc::new(std::sync::atomic::AtomicBool::new(false));
        self.cancels.lock().unwrap().insert(id.to_string(), Arc::clone(&f));
        f
    }
    pub fn cancel(&self, id: &str) {
        if let Some(f) = self.cancels.lock().unwrap().get(id) {
            f.store(true, Ordering::SeqCst);
        }
        self.changed();
    }
    /// Clears the finished list (the files themselves stay in Downloads).
    pub fn clear_history(&self) {
        let mut h = self.history.lock().unwrap();
        h.clear();
        let _ = std::fs::write(self.data_dir.join("history.json"), b"[]");
        drop(h);
        self.changed();
    }
    pub fn is_cancelled(&self, id: &str) -> bool {
        self.cancels.lock().unwrap().get(id).is_some_and(|f| f.load(Ordering::SeqCst))
    }
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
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
    /// Cancel flags for running transfers, by transfer id.
    pub cancels: Mutex<HashMap<String, Arc<std::sync::atomic::AtomicBool>>>,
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
            cancels: Mutex::new(HashMap::new()),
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
            started_ms: now_ms(),
            took_secs: None,
            cancellable: false,
            start_done: done,
        });
        e.cancellable = self.cancels.lock().unwrap().contains_key(id);
        e.done = done;
        e.total = total.max(1);
        e.mb_per_s = if mbps > 0.0 {
            mbps
        } else {
            let secs = now_ms().saturating_sub(e.started_ms) as f64 / 1000.0;
            if secs > 0.5 { done.saturating_sub(e.start_done) as f64 / secs / 1e6 } else { 0.0 }
        };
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
            started_ms: now_ms(),
            took_secs: None,
            cancellable: false,
            start_done: 0,
        });
        drop(t);
        self.cancels.lock().unwrap().remove(id);
        v.cancellable = false;
        let took = (now_ms().saturating_sub(v.started_ms)) as f64 / 1000.0;
        v.took_secs = Some(took);
        if ok && took > 0.0 {
            // Average over the whole run, start to verified.
            v.mb_per_s = v.total.saturating_sub(v.start_done) as f64 / took / 1e6;
        }
        v.state = if ok {
            "done".into()
        } else if message.as_deref() == Some(CANCELLED) {
            "cancelled".into()
        } else {
            "failed".into()
        };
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

#[cfg(test)]
mod ui_names {
    use super::*;

    /// The window reads these exact names; a mismatch showed "NaN GB" in the receive prompt.
    #[test]
    fn accept_offer_prompt_uses_the_names_the_window_reads() {
        let v = serde_json::to_value(PromptView::AcceptOffer { id: 7, peer: "Phone".into(), files: 1, total_bytes: 6_910_000_000, free_bytes: 120_000_000_000 }).unwrap();
        assert_eq!(v["kind"], "acceptOffer");
        assert_eq!(v["totalBytes"], 6_910_000_000u64);
        assert_eq!(v["freeBytes"], 120_000_000_000u64);
        assert_eq!(v["files"], 1);
        let v = serde_json::to_value(PromptView::ApproveBrowser { id: 1, what: "iPhone (Safari)".into() }).unwrap();
        assert_eq!(v["kind"], "approveBrowser");
        assert_eq!(v["what"], "iPhone (Safari)");
    }
}
