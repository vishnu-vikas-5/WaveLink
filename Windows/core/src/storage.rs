//! Receiver-side part files: preallocation, durable range map, hashing, atomic finish.

use crate::messages::OfferFile;
use crate::names;
use crate::rangemap::{MapFile, RangeMap};
use crate::source::{read_exact_at, write_all_at};
use crate::{Error, Result};
use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

/// How much of an already-received prefix `advance_hash` hashes per call.
const HASH_STEP: u64 = 64 * 1024 * 1024;

/// Free bytes needed beyond the file itself: max(512 MiB, 2% of the volume).
pub fn safety_margin(dir: &Path) -> u64 {
    let total = fs4::total_space(dir).unwrap_or(0);
    (512u64 * 1024 * 1024).max(total / 50)
}

pub fn free_space(dir: &Path) -> u64 {
    fs4::available_space(dir).unwrap_or(0)
}

pub struct PartFile {
    pub dir: PathBuf,
    pub final_name: String,
    pub part_path: PathBuf,
    pub map_path: PathBuf,
    pub transfer_id: String,
    pub peer: String,
    pub modified: i64,
    pub file: File,
    pub map: RangeMap,
    hasher: Sha256,
    hashed_upto: u64,
    pub resumed: bool,
}

fn part_paths(dir: &Path, transfer_id: &str, safe_name: &str) -> (PathBuf, PathBuf) {
    let tid = &transfer_id[..transfer_id.len().min(8)];
    let part = dir.join(format!("{safe_name}.{tid}.wlpart"));
    let map = dir.join(format!("{safe_name}.{tid}.wlpart.map"));
    (part, map)
}

pub fn safe_name(name: &str) -> String {
    let s = names::sanitize(name);
    if cfg!(windows) {
        names::windows_safe(&s)
    } else {
        s
    }
}

impl PartFile {
    /// Bytes still to receive if this file were opened now (for the free-space check).
    pub fn remaining_if_opened(dir: &Path, transfer_id: &str, peer: &str, f: &OfferFile, chunk: u32) -> u64 {
        let (part, map_path) = part_paths(dir, transfer_id, &safe_name(&f.name));
        if let Some(m) = load_map(&map_path, transfer_id, peer, f, chunk) {
            if part.exists() {
                return f.size - m.done_bytes();
            }
        }
        f.size
    }

    pub fn open(dir: &Path, transfer_id: &str, peer: &str, f: &OfferFile, chunk: u32) -> Result<Self> {
        let final_name = safe_name(&f.name);
        let (part_path, map_path) = part_paths(dir, transfer_id, &final_name);
        if let Some(map) = load_map(&map_path, transfer_id, peer, f, chunk) {
            if let Ok(file) = OpenOptions::new().read(true).write(true).open(&part_path) {
                if file.metadata().map(|m| m.len() == f.size).unwrap_or(false) {
                    return Ok(PartFile {
                        dir: dir.to_path_buf(),
                        final_name,
                        part_path,
                        map_path,
                        transfer_id: transfer_id.to_string(),
                        peer: peer.to_string(),
                        modified: f.modified,
                        file,
                        map,
                        hasher: Sha256::new(),
                        hashed_upto: 0,
                        resumed: true,
                    });
                }
            }
        }
        // Fresh start (or the old part did not match this source version).
        let _ = fs::remove_file(&map_path);
        let file = OpenOptions::new().read(true).write(true).create(true).truncate(true).open(&part_path)?;
        if f.size > 0 {
            if let Err(e) = fs4::fs_std::FileExt::allocate(&file, f.size) {
                drop(file);
                let _ = fs::remove_file(&part_path);
                let free = free_space(dir);
                return Err(if e.raw_os_error() == Some(28) || e.kind() == std::io::ErrorKind::StorageFull {
                    Error::NoSpace { needed: f.size, free }
                } else {
                    Error::Io(e)
                });
            }
        }
        file.set_len(f.size)?;
        let pf = PartFile {
            dir: dir.to_path_buf(),
            final_name,
            part_path,
            map_path,
            transfer_id: transfer_id.to_string(),
            peer: peer.to_string(),
            modified: f.modified,
            file,
            map: RangeMap::new(f.size, chunk),
            hasher: Sha256::new(),
            hashed_upto: 0,
            resumed: false,
        };
        pf.save_map()?;
        Ok(pf)
    }

    pub fn write_chunk(&mut self, offset: u64, data: &[u8], crc: u32) -> Result<()> {
        let cs = self.map.chunk_size as u64;
        if offset % cs != 0 {
            return Err(Error::protocol("unaligned chunk"));
        }
        let idx = offset / cs;
        if idx >= self.map.chunks() || data.len() as u64 != self.map.chunk_len(idx) {
            return Err(Error::protocol("chunk out of range"));
        }
        if let Err(e) = write_all_at(&self.file, offset, data) {
            if e.raw_os_error() == Some(28) || e.kind() == std::io::ErrorKind::StorageFull {
                return Err(Error::NoSpace { needed: data.len() as u64, free: free_space(&self.dir) });
            }
            return Err(e.into());
        }
        // Not marked durable until flush(); see save_map.
        self.map.set_done(idx, crc);
        if offset == self.hashed_upto {
            self.hasher.update(data);
            self.hashed_upto += data.len() as u64;
        }
        Ok(())
    }

    /// Flush data, then persist the map. Only after this is a chunk "durable".
    pub fn flush(&mut self) -> Result<()> {
        self.file.sync_data()?;
        self.save_map()
    }

    fn save_map(&self) -> Result<()> {
        let mf = MapFile {
            v: 1,
            transfer_id: self.transfer_id.clone(),
            peer: self.peer.clone(),
            name: self.final_name.clone(),
            size: self.map.size,
            modified: self.modified,
            chunk_size: self.map.chunk_size,
            done: self.map.bitmap_b64(),
            crc: self.map.crc_b64(),
        };
        let tmp = self.map_path.with_extension("map.tmp");
        let write = || -> std::io::Result<()> {
            let mut f = File::create(&tmp)?;
            f.write_all(&serde_json::to_vec(&mf).map_err(std::io::Error::other)?)?;
            f.sync_all()?;
            fs::rename(&tmp, &self.map_path)
        };
        if let Err(e) = write() {
            let _ = fs::remove_file(&tmp);
            if e.raw_os_error() == Some(28) || e.kind() == std::io::ErrorKind::StorageFull {
                return Err(Error::NoSpace { needed: 0, free: free_space(&self.dir) });
            }
            return Err(e.into());
        }
        Ok(())
    }

    /// Feed the hasher with chunks already on disk that follow the hashed prefix.
    /// Hash the done prefix, at most `budget` bytes. `tick` runs about every 5 s so the caller
    /// can keep the connection alive while a long resumed prefix is hashed.
    fn catch_up_hash(&mut self, budget: u64, tick: &mut dyn FnMut() -> Result<()>) -> Result<()> {
        let cs = self.map.chunk_size as u64;
        let mut buf = vec![0u8; cs as usize];
        let mut hashed_now = 0u64;
        let mut last_tick = std::time::Instant::now();
        while self.hashed_upto < self.map.size && hashed_now < budget {
            let idx = self.hashed_upto / cs;
            if !self.map.is_done(idx) {
                break;
            }
            let len = self.map.chunk_len(idx) as usize;
            read_exact_at(&self.file, self.hashed_upto, &mut buf[..len])?;
            self.hasher.update(&buf[..len]);
            self.hashed_upto += len as u64;
            hashed_now += len as u64;
            if last_tick.elapsed() > std::time::Duration::from_secs(5) {
                tick()?;
                last_tick = std::time::Instant::now();
            }
        }
        Ok(())
    }

    /// Call after every write; cheap when nothing is pending. After a resume the prefix that
    /// was already received is hashed a little at a time (64 MiB per call), so ACKs keep flowing.
    pub fn advance_hash(&mut self) -> Result<()> {
        let cs = self.map.chunk_size as u64;
        if self.hashed_upto < self.map.size && self.map.is_done(self.hashed_upto / cs) {
            self.catch_up_hash(HASH_STEP, &mut || Ok(()))?;
        }
        Ok(())
    }

    pub fn hash_hex(&mut self) -> Result<String> {
        self.hash_hex_with(&mut || Ok(()))
    }

    /// Finish hashing; `tick` runs about every 5 s (the receiver sends PING from it).
    pub fn hash_hex_with(&mut self, tick: &mut dyn FnMut() -> Result<()>) -> Result<String> {
        self.catch_up_hash(u64::MAX, tick)?;
        if self.hashed_upto != self.map.size {
            return Err(Error::protocol("hash requested before file is complete"));
        }
        Ok(hex::encode(self.hasher.clone().finalize()))
    }

    /// After a hash mismatch: re-check every chunk against its stored CRC; clear bad ones.
    pub fn recheck_crcs(&mut self) -> Result<Vec<u64>> {
        let cs = self.map.chunk_size as usize;
        let mut buf = vec![0u8; cs];
        let mut bad = Vec::new();
        for i in 0..self.map.chunks() {
            let len = self.map.chunk_len(i) as usize;
            read_exact_at(&self.file, i * cs as u64, &mut buf[..len])?;
            if crate::frame::crc32c(&buf[..len]) != self.map.crc(i) {
                self.map.clear(i);
                bad.push(i);
            }
        }
        self.hasher = Sha256::new();
        self.hashed_upto = 0;
        self.save_map()?;
        Ok(bad)
    }

    /// Atomically move the verified part file to its final name. Returns the final path.
    pub fn finish(self) -> Result<PathBuf> {
        self.file.sync_all()?;
        drop(self.file);
        let target = unique_target(&self.dir, &self.final_name);
        fs::rename(&self.part_path, &target)?;
        let _ = fs::remove_file(&self.map_path);
        Ok(target)
    }

    /// Delete the part file and its map (source changed, cancelled for good, etc.).
    pub fn discard(self) {
        drop(self.file);
        let _ = fs::remove_file(&self.part_path);
        let _ = fs::remove_file(&self.map_path);
    }
}

fn load_map(path: &Path, transfer_id: &str, peer: &str, f: &OfferFile, chunk: u32) -> Option<RangeMap> {
    let bytes = fs::read(path).ok()?;
    let mf: MapFile = serde_json::from_slice(&bytes).ok()?;
    if mf.v != 1
        || mf.transfer_id != transfer_id
        || mf.peer != peer
        || mf.size != f.size
        || mf.modified != f.modified
        || mf.chunk_size != chunk
    {
        return None;
    }
    RangeMap::from_parts(mf.size, mf.chunk_size, &mf.done, &mf.crc)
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
    for n in 1.. {
        let candidate = dir.join(format!("{stem} ({n}){ext}"));
        if !candidate.exists() {
            return candidate;
        }
    }
    unreachable!()
}

/// Remove part files and maps older than `max_age` that nobody resumed.
pub fn cleanup_stale(dir: &Path, max_age: std::time::Duration) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    let now = std::time::SystemTime::now();
    for e in entries.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if !(name.ends_with(".wlpart") || name.ends_with(".wlpart.map")) {
            continue;
        }
        if let Ok(m) = e.metadata().and_then(|m| m.modified()) {
            if now.duration_since(m).map(|d| d > max_age).unwrap_or(false) {
                let _ = fs::remove_file(e.path());
            }
        }
    }
}
