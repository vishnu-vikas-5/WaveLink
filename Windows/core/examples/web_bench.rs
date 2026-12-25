//! Local benchmark for the browser page server: serves on 127.0.0.1 with every browser approved,
//! prints a one-time token, and saves uploads to the given folder. Used with
//! webpage/tests/upload.bench.js to see what the page and server cost without a network in between.
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use wavelink_core::web::{WebHooks, WebServer};

struct Allow;
impl WebHooks for Allow {
    fn approve_browser(&self, _what: &str) -> bool {
        true
    }
    fn on_upload_progress(&self, _n: &str, _r: u64, _t: u64) {}
    fn on_upload_saved(&self, _p: &Path) {}
    fn on_problem(&self, _m: &str) {}
}

fn main() {
    let dir = PathBuf::from(std::env::args().nth(1).expect("folder"));
    let srv = WebServer::new("Bench", dir, Arc::new(Allow));
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let url = srv.new_token("127.0.0.1");
    println!("port={port} url={url}");
    srv.serve(l);
}
