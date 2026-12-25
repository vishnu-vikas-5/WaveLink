//! A framed v2 connection over TLS 1.3 on TCP.
//!
//! One thread owns the rustls state and does all writes; a helper thread only reads raw
//! bytes off the socket into a channel. That lets a sender keep streaming DATA while it
//! picks up ACK/NACK frames without blocking, and lets a receiver write ACKs while reading.

use crate::frame::{self, Header, HEADER_LEN};
use crate::identity::fingerprint;
use crate::{Error, Result};
use crossbeam_channel::{bounded, Receiver, RecvTimeoutError, TryRecvError};
use rustls::pki_types::ServerName;
use serde::{de::DeserializeOwned, Serialize};
use std::io::{ErrorKind, Read, Write};
use std::net::{Shutdown, SocketAddr, TcpStream};
use std::sync::Arc;
use std::time::{Duration, Instant};

pub struct Frame {
    pub msg_type: u8,
    pub payload: Vec<u8>,
}

pub struct Conn {
    tls: rustls::Connection,
    sock: TcpStream,
    rx: Receiver<Option<Vec<u8>>>,
    plain: Vec<u8>,
    start: usize,
    eof: bool,
    pub peer_fp: [u8; 32],
    pub bytes_out: u64,
}

impl Conn {
    pub fn connect(addr: SocketAddr, cfg: Arc<rustls::ClientConfig>, timeout: Duration) -> Result<Conn> {
        let sock = TcpStream::connect_timeout(&addr, timeout)?;
        let name = ServerName::try_from(crate::tls::SNI).unwrap().to_owned();
        let tls = rustls::ClientConnection::new(cfg, name)?;
        Conn::start(sock, rustls::Connection::Client(tls), timeout)
    }

    pub fn accept(sock: TcpStream, cfg: Arc<rustls::ServerConfig>) -> Result<Conn> {
        let tls = rustls::ServerConnection::new(cfg)?;
        Conn::start(sock, rustls::Connection::Server(tls), Duration::from_secs(10))
    }

    fn start(mut sock: TcpStream, mut tls: rustls::Connection, timeout: Duration) -> Result<Conn> {
        sock.set_nodelay(true)?;
        sock.set_read_timeout(Some(timeout))?;
        while tls.is_handshaking() {
            tls.complete_io(&mut sock)?;
        }
        if tls.alpn_protocol() != Some(crate::tls::ALPN) {
            return Err(Error::protocol("peer did not agree on wavelink/2"));
        }
        let peer_fp = match tls.peer_certificates() {
            Some(certs) if !certs.is_empty() => fingerprint(certs[0].as_ref()),
            _ => return Err(Error::protocol("peer sent no certificate")),
        };
        sock.set_read_timeout(None)?;
        let mut reader = sock.try_clone()?;
        let (txc, rx) = bounded::<Option<Vec<u8>>>(256);
        std::thread::Builder::new().name("wl-net-rx".into()).spawn(move || {
            let mut buf = vec![0u8; 256 * 1024];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => {
                        let _ = txc.send(None);
                        break;
                    }
                    Ok(n) => {
                        if txc.send(Some(buf[..n].to_vec())).is_err() {
                            break;
                        }
                    }
                }
            }
        })?;
        let mut c = Conn { tls, sock, rx, plain: Vec::new(), start: 0, eof: false, peer_fp, bytes_out: 0 };
        // The handshake may have read application data that came in the same packets
        // (for example the peer's HELLO right after its Finished). Pick it up now.
        c.tls.process_new_packets()?;
        c.drain_plain()?;
        c.flush_tls()?;
        Ok(c)
    }

    pub fn peer_fp_hex(&self) -> String {
        hex::encode(self.peer_fp)
    }

    fn flush_tls(&mut self) -> Result<()> {
        while self.tls.wants_write() {
            self.tls.write_tls(&mut self.sock)?;
        }
        Ok(())
    }

    /// Send one frame whose payload is the concatenation of `parts`.
    pub fn send_parts(&mut self, msg_type: u8, parts: &[&[u8]]) -> Result<()> {
        let len: usize = parts.iter().map(|p| p.len()).sum();
        if len > frame::MAX_PAYLOAD as usize {
            return Err(Error::protocol("payload too large"));
        }
        let h = frame::encode_header(msg_type, len as u32);
        self.write_plain(&h)?;
        for p in parts {
            self.write_plain(p)?;
        }
        self.flush_tls()?;
        self.bytes_out += (HEADER_LEN + len) as u64;
        Ok(())
    }

    /// rustls buffers a limited amount of plaintext; push it out as we go.
    fn write_plain(&mut self, mut data: &[u8]) -> Result<()> {
        while !data.is_empty() {
            let n = self.tls.writer().write(data)?;
            data = &data[n..];
            if n == 0 || self.tls.wants_write() {
                self.flush_tls()?;
            }
        }
        Ok(())
    }

    pub fn send(&mut self, msg_type: u8, payload: &[u8]) -> Result<()> {
        self.send_parts(msg_type, &[payload])
    }

    pub fn send_json<T: Serialize>(&mut self, msg_type: u8, v: &T) -> Result<()> {
        let b = serde_json::to_vec(v)?;
        self.send(msg_type, &b)
    }

    fn feed(&mut self, bytes: &[u8]) -> Result<()> {
        let mut slice = bytes;
        while !slice.is_empty() {
            self.tls.read_tls(&mut slice)?;
            self.tls.process_new_packets()?;
            self.drain_plain()?;
        }
        self.flush_tls()
    }

    fn drain_plain(&mut self) -> Result<()> {
        let mut tmp = [0u8; 64 * 1024];
        loop {
            match self.tls.reader().read(&mut tmp) {
                Ok(0) => {
                    self.eof = true;
                    return Ok(());
                }
                Ok(n) => self.plain.extend_from_slice(&tmp[..n]),
                Err(e) if e.kind() == ErrorKind::WouldBlock => return Ok(()),
                Err(e) if e.kind() == ErrorKind::UnexpectedEof => {
                    self.eof = true;
                    return Ok(());
                }
                Err(e) => return Err(e.into()),
            }
        }
    }

    fn parse(&mut self) -> Result<Option<Frame>> {
        let avail = self.plain.len() - self.start;
        if avail < HEADER_LEN {
            return Ok(None);
        }
        let Header { msg_type, len, .. } = frame::decode_header(&self.plain[self.start..self.start + HEADER_LEN])?;
        let total = HEADER_LEN + len as usize;
        if avail < total {
            return Ok(None);
        }
        let s = self.start + HEADER_LEN;
        let payload = self.plain[s..s + len as usize].to_vec();
        self.start += total;
        if self.start == self.plain.len() {
            self.plain.clear();
            self.start = 0;
        } else if self.start > 16 * 1024 * 1024 {
            self.plain.drain(..self.start);
            self.start = 0;
        }
        Ok(Some(Frame { msg_type, payload }))
    }

    /// A frame if one is already available, without waiting.
    pub fn try_recv(&mut self) -> Result<Option<Frame>> {
        loop {
            if let Some(f) = self.parse()? {
                return Ok(Some(f));
            }
            match self.rx.try_recv() {
                Ok(Some(b)) => self.feed(&b)?,
                Ok(None) | Err(TryRecvError::Disconnected) => {
                    self.eof = true;
                    return Err(Error::Closed);
                }
                Err(TryRecvError::Empty) => {
                    if self.eof {
                        return Err(Error::Closed);
                    }
                    return Ok(None);
                }
            }
        }
    }

    pub fn recv(&mut self, timeout: Duration) -> Result<Frame> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(f) = self.parse()? {
                return Ok(f);
            }
            if self.eof {
                return Err(Error::Closed);
            }
            let left = deadline.saturating_duration_since(Instant::now());
            match self.rx.recv_timeout(left) {
                Ok(Some(b)) => self.feed(&b)?,
                Ok(None) => {
                    self.eof = true;
                }
                Err(RecvTimeoutError::Timeout) => return Err(Error::Timeout),
                Err(RecvTimeoutError::Disconnected) => self.eof = true,
            }
        }
    }

    pub fn recv_json<T: DeserializeOwned>(&mut self, expect: u8, timeout: Duration) -> Result<T> {
        let f = self.recv(timeout)?;
        if f.msg_type == frame::t::ERROR {
            let e: crate::messages::ErrorMsg = serde_json::from_slice(&f.payload)?;
            return Err(Error::Refused { code: e.code, message: e.message });
        }
        if f.msg_type != expect {
            return Err(Error::protocol(format!("expected type {expect:#04x}, got {:#04x}", f.msg_type)));
        }
        Ok(serde_json::from_slice(&f.payload)?)
    }

    pub fn send_error(&mut self, code: &str, message: &str) {
        let _ = self.send_json(
            frame::t::ERROR,
            &crate::messages::ErrorMsg { code: code.into(), message: message.into() },
        );
    }

    pub fn close(mut self) {
        self.tls.send_close_notify();
        let _ = self.flush_tls();
        let _ = self.sock.shutdown(Shutdown::Write);
    }

    /// Drop the TCP connection without a TLS goodbye (used to test resume).
    pub fn kill(&self) {
        let _ = self.sock.shutdown(Shutdown::Both);
    }

    pub fn socket_clone(&self) -> std::io::Result<TcpStream> {
        self.sock.try_clone()
    }
}
