//! Turns a sender-supplied name into a safe bare file name (no path traversal).

pub fn sanitize(name: &str) -> String {
    let unified = name.replace('\\', "/");
    let base = unified.rsplit('/').next().unwrap_or("");
    let cleaned: String = base.chars().filter(|c| (*c as u32) >= 0x20 && *c != '\u{7f}').collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        return "file".to_string();
    }
    if trimmed.len() <= 255 {
        return trimmed.to_string();
    }
    let mut end = 255;
    while !trimmed.is_char_boundary(end) {
        end -= 1;
    }
    trimmed[..end].to_string()
}

/// Windows refuses some names; map them to something safe there too.
pub fn windows_safe(name: &str) -> String {
    let mut s: String = name
        .chars()
        .map(|c| if matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*') { '_' } else { c })
        .collect();
    while s.ends_with('.') || s.ends_with(' ') {
        s.pop();
    }
    let stem = s.split('.').next().unwrap_or("").to_ascii_uppercase();
    const RESERVED: [&str; 22] = [
        "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ];
    if s.is_empty() || RESERVED.contains(&stem.as_str()) {
        s = format!("_{s}");
    }
    s
}
