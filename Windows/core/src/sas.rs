//! Short verification code shown on both devices during first pairing.

use sha2::{Digest, Sha256};

pub fn verification_code(fp_a: &[u8; 32], fp_b: &[u8; 32]) -> String {
    let (a, b) = if fp_a <= fp_b { (fp_a, fp_b) } else { (fp_b, fp_a) };
    let mut h = Sha256::new();
    h.update(b"WaveLink-SAS-v1");
    h.update(a);
    h.update(b);
    let d = h.finalize();
    let n = u32::from_be_bytes([d[0], d[1], d[2], d[3]]) % 1_000_000;
    format!("{n:06}")
}

/// "123456" -> "123 456" for display.
pub fn display(code: &str) -> String {
    if code.len() == 6 {
        format!("{} {}", &code[..3], &code[3..])
    } else {
        code.to_string()
    }
}
