//! v2 frame header: magic u32, version u8, type u8, flags u16, length u32 (all big-endian).

use crate::{Error, Result};

pub const MAGIC: u32 = 0x4145_5448; // "AETH"
pub const VERSION: u8 = 2;
pub const HEADER_LEN: usize = 12;
pub const MAX_PAYLOAD: u32 = 8 * 1024 * 1024;
pub const DATA_HEADER_LEN: usize = 16;

pub mod t {
    pub const HELLO: u8 = 0x01;
    pub const PAIR_REQ: u8 = 0x02;
    pub const PAIR_RESP: u8 = 0x03;
    pub const OFFER: u8 = 0x04;
    pub const OFFER_RESP: u8 = 0x05;
    pub const DATA: u8 = 0x07;
    pub const ACK: u8 = 0x08;
    pub const NACK: u8 = 0x09;
    pub const FILE_END: u8 = 0x0A;
    pub const FILE_RESULT: u8 = 0x0B;
    pub const CANCEL: u8 = 0x0C;
    pub const ERROR: u8 = 0x0D;
    pub const DONE: u8 = 0x0E;
    pub const PING: u8 = 0x0F;
    pub const PONG: u8 = 0x10;
    pub const JOIN: u8 = 0x11;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Header {
    pub msg_type: u8,
    pub flags: u16,
    pub len: u32,
}

pub fn encode_header(msg_type: u8, len: u32) -> [u8; HEADER_LEN] {
    let mut h = [0u8; HEADER_LEN];
    h[0..4].copy_from_slice(&MAGIC.to_be_bytes());
    h[4] = VERSION;
    h[5] = msg_type;
    h[6..8].copy_from_slice(&0u16.to_be_bytes());
    h[8..12].copy_from_slice(&len.to_be_bytes());
    h
}

pub fn decode_header(b: &[u8]) -> Result<Header> {
    if b.len() < HEADER_LEN {
        return Err(Error::protocol("short header"));
    }
    let magic = u32::from_be_bytes([b[0], b[1], b[2], b[3]]);
    if magic != MAGIC {
        return Err(Error::protocol("bad magic"));
    }
    if b[4] != VERSION {
        return Err(Error::protocol("unsupported version"));
    }
    let len = u32::from_be_bytes([b[8], b[9], b[10], b[11]]);
    if len > MAX_PAYLOAD {
        return Err(Error::protocol("frame too large"));
    }
    Ok(Header { msg_type: b[5], flags: u16::from_be_bytes([b[6], b[7]]), len })
}

pub fn encode(msg_type: u8, payload: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(HEADER_LEN + payload.len());
    v.extend_from_slice(&encode_header(msg_type, payload.len() as u32));
    v.extend_from_slice(payload);
    v
}

/// DATA payload sub-header: file index u32, offset u64, crc32c u32.
pub fn encode_data_header(file: u32, offset: u64, crc: u32) -> [u8; DATA_HEADER_LEN] {
    let mut h = [0u8; DATA_HEADER_LEN];
    h[0..4].copy_from_slice(&file.to_be_bytes());
    h[4..12].copy_from_slice(&offset.to_be_bytes());
    h[12..16].copy_from_slice(&crc.to_be_bytes());
    h
}

pub fn decode_data_header(p: &[u8]) -> Result<(u32, u64, u32)> {
    if p.len() < DATA_HEADER_LEN {
        return Err(Error::protocol("short DATA"));
    }
    let file = u32::from_be_bytes(p[0..4].try_into().unwrap());
    let offset = u64::from_be_bytes(p[4..12].try_into().unwrap());
    let crc = u32::from_be_bytes(p[12..16].try_into().unwrap());
    Ok((file, offset, crc))
}

pub fn crc32c(data: &[u8]) -> u32 {
    crc32c::crc32c(data)
}
