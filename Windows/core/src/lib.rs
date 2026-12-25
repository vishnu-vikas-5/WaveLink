//! WaveLink protocol v2 reference implementation.
//!
//! See `/protocol/protocol-v2.md`. This crate is the Windows app's core and the
//! reference the Mac and Android implementations are tested against (through the
//! shared test vectors in `/protocol/test-vectors`).
//!
//! Privacy: nothing in this crate logs file names, file contents, IP addresses or
//! fingerprints.

pub mod conn;
pub mod error;
pub mod frame;
pub mod identity;
pub mod messages;
pub mod names;
pub mod negotiate;
pub mod rangemap;
pub mod receiver;
pub mod sas;
pub mod sender;
pub mod source;
pub mod speedtest;
pub mod storage;
pub mod tls;
pub mod trust;
pub mod web;

pub use error::{Error, Result};

/// v2 TLS port.
pub const V2_PORT: u16 = 52343;
/// v1 port, also used for version negotiation.
pub const V1_PORT: u16 = 52341;
/// Bytes between receiver ACKs (each one follows a flush to disk).
pub const ACK_INTERVAL: u64 = 16 * 1024 * 1024;
/// Most bytes a sender keeps in flight without an ACK, per connection.
pub const SEND_WINDOW: u64 = 64 * 1024 * 1024;
/// Default chunk size; see TESTING.md for the benchmark behind it.
pub const DEFAULT_CHUNK: u32 = 1024 * 1024;
pub const MIN_CHUNK: u32 = 1024 * 1024;
pub const MAX_CHUNK: u32 = 4 * 1024 * 1024;
