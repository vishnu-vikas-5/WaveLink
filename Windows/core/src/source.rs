//! Things a sender can send: a real file, or generated data for benchmarks.

use rand::{RngCore, SeedableRng};
use rand_chacha::ChaCha8Rng;
use std::fs::File;
use std::io;
use std::path::Path;

pub trait Source: Send + Sync {
    fn name(&self) -> &str;
    fn size(&self) -> u64;
    /// Unix seconds; with `size` it identifies this version of the source.
    fn modified(&self) -> i64;
    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()>;
}

pub struct FileSource {
    name: String,
    file: File,
    size: u64,
    modified: i64,
}

impl FileSource {
    pub fn open(path: &Path) -> io::Result<Self> {
        let file = File::open(path)?;
        let meta = file.metadata()?;
        let modified = meta
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "file".into());
        Ok(FileSource { name, size: meta.len(), modified, file })
    }
}

impl Source for FileSource {
    fn name(&self) -> &str {
        &self.name
    }
    fn size(&self) -> u64 {
        self.size
    }
    fn modified(&self) -> i64 {
        self.modified
    }
    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()> {
        read_exact_at(&self.file, offset, buf)
    }
}

/// Deterministic pseudo-random data, so a benchmark needs no disk read on the sender.
/// Byte content depends only on (seed, offset), so any range can be re-sent.
pub struct GeneratedSource {
    name: String,
    size: u64,
    seed: u64,
}

const GEN_BLOCK: u64 = 64 * 1024;

impl GeneratedSource {
    pub fn new(name: &str, size: u64, seed: u64) -> Self {
        GeneratedSource { name: name.to_string(), size, seed }
    }
}

impl Source for GeneratedSource {
    fn name(&self) -> &str {
        &self.name
    }
    fn size(&self) -> u64 {
        self.size
    }
    fn modified(&self) -> i64 {
        1_700_000_000
    }
    fn read_exact_at(&self, offset: u64, buf: &mut [u8]) -> io::Result<()> {
        if offset + buf.len() as u64 > self.size {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "past end"));
        }
        let mut pos = offset;
        let mut out = 0usize;
        let mut block = [0u8; GEN_BLOCK as usize];
        while out < buf.len() {
            let b = pos / GEN_BLOCK;
            let within = (pos % GEN_BLOCK) as usize;
            let mut rng = ChaCha8Rng::seed_from_u64(self.seed ^ b.wrapping_mul(0x9E37_79B9_7F4A_7C15));
            rng.fill_bytes(&mut block);
            let take = (GEN_BLOCK as usize - within).min(buf.len() - out);
            buf[out..out + take].copy_from_slice(&block[within..within + take]);
            out += take;
            pos += take as u64;
        }
        Ok(())
    }
}

#[cfg(unix)]
pub fn read_exact_at(file: &File, offset: u64, buf: &mut [u8]) -> io::Result<()> {
    use std::os::unix::fs::FileExt;
    file.read_exact_at(buf, offset)
}

#[cfg(windows)]
pub fn read_exact_at(file: &File, mut offset: u64, mut buf: &mut [u8]) -> io::Result<()> {
    use std::os::windows::fs::FileExt;
    while !buf.is_empty() {
        let n = file.seek_read(buf, offset)?;
        if n == 0 {
            return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "short read"));
        }
        buf = &mut buf[n..];
        offset += n as u64;
    }
    Ok(())
}

#[cfg(unix)]
pub fn write_all_at(file: &File, offset: u64, buf: &[u8]) -> io::Result<()> {
    use std::os::unix::fs::FileExt;
    file.write_all_at(buf, offset)
}

#[cfg(windows)]
pub fn write_all_at(file: &File, mut offset: u64, mut buf: &[u8]) -> io::Result<()> {
    use std::os::windows::fs::FileExt;
    while !buf.is_empty() {
        let n = file.seek_write(buf, offset)?;
        if n == 0 {
            return Err(io::Error::new(io::ErrorKind::WriteZero, "short write"));
        }
        buf = &buf[n..];
        offset += n as u64;
    }
    Ok(())
}
