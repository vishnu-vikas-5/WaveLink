//! Durable record of which chunks of a part file are safely on disk.

use base64::{engine::general_purpose::STANDARD as B64, Engine};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq)]
pub struct RangeMap {
    pub size: u64,
    pub chunk_size: u32,
    done: Vec<u8>,
    crcs: Vec<u32>,
}

impl RangeMap {
    pub fn new(size: u64, chunk_size: u32) -> Self {
        let n = chunk_count(size, chunk_size) as usize;
        RangeMap { size, chunk_size, done: vec![0; n.div_ceil(8)], crcs: vec![0; n] }
    }

    pub fn chunks(&self) -> u64 {
        chunk_count(self.size, self.chunk_size)
    }

    pub fn chunk_len(&self, i: u64) -> u64 {
        let start = i * self.chunk_size as u64;
        (self.size - start).min(self.chunk_size as u64)
    }

    pub fn is_done(&self, i: u64) -> bool {
        self.done[(i / 8) as usize] & (0x80 >> (i % 8)) != 0
    }

    pub fn set_done(&mut self, i: u64, crc: u32) {
        self.done[(i / 8) as usize] |= 0x80 >> (i % 8);
        self.crcs[i as usize] = crc;
    }

    pub fn clear(&mut self, i: u64) {
        self.done[(i / 8) as usize] &= !(0x80 >> (i % 8));
        self.crcs[i as usize] = 0;
    }

    pub fn crc(&self, i: u64) -> u32 {
        self.crcs[i as usize]
    }

    pub fn done_bytes(&self) -> u64 {
        (0..self.chunks()).filter(|i| self.is_done(*i)).map(|i| self.chunk_len(i)).sum()
    }

    pub fn complete(&self) -> bool {
        (0..self.chunks()).all(|i| self.is_done(i))
    }

    /// Missing byte ranges `[start, end)`, merged.
    pub fn missing(&self) -> Vec<[u64; 2]> {
        let mut out: Vec<[u64; 2]> = Vec::new();
        for i in 0..self.chunks() {
            if self.is_done(i) {
                continue;
            }
            let s = i * self.chunk_size as u64;
            let e = s + self.chunk_len(i);
            match out.last_mut() {
                Some(last) if last[1] == s => last[1] = e,
                _ => out.push([s, e]),
            }
        }
        out
    }

    pub fn bitmap_b64(&self) -> String {
        B64.encode(&self.done)
    }

    pub fn crc_b64(&self) -> String {
        let mut b = Vec::with_capacity(self.crcs.len() * 4);
        for c in &self.crcs {
            b.extend_from_slice(&c.to_be_bytes());
        }
        B64.encode(b)
    }

    pub fn from_parts(size: u64, chunk_size: u32, bitmap_b64: &str, crc_b64: &str) -> Option<Self> {
        let mut m = RangeMap::new(size, chunk_size);
        let done = B64.decode(bitmap_b64).ok()?;
        if done.len() != m.done.len() {
            return None;
        }
        let crc_raw = B64.decode(crc_b64).ok()?;
        if crc_raw.len() != m.crcs.len() * 4 {
            return None;
        }
        m.done = done;
        for (i, c) in crc_raw.chunks_exact(4).enumerate() {
            m.crcs[i] = u32::from_be_bytes([c[0], c[1], c[2], c[3]]);
        }
        Some(m)
    }
}

pub fn chunk_count(size: u64, chunk_size: u32) -> u64 {
    size.div_ceil(chunk_size as u64)
}

/// On-disk JSON form (`<name>.wlpart.map`).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MapFile {
    pub v: u32,
    pub transfer_id: String,
    pub peer: String,
    pub name: String,
    pub size: u64,
    pub modified: i64,
    pub chunk_size: u32,
    pub done: String,
    pub crc: String,
}
