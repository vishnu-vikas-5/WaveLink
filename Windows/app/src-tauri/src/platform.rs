//! Windows-only pieces. Everything here is UNTESTED until run on Windows.

#[cfg(windows)]
pub fn keep_awake(on: bool) {
    use windows_sys::Win32::System::Power::{SetThreadExecutionState, ES_CONTINUOUS, ES_SYSTEM_REQUIRED};
    unsafe {
        SetThreadExecutionState(if on { ES_CONTINUOUS | ES_SYSTEM_REQUIRED } else { ES_CONTINUOUS });
    }
}

#[cfg(not(windows))]
pub fn keep_awake(_on: bool) {}

/// The Wi-Fi band from `netsh wlan show interfaces` ("2.4 GHz", "5 GHz", "6 GHz"), if Windows reports it.
/// Windows 10 1903+ prints a "Band" line in the system language; only the value is parsed.
#[cfg(windows)]
pub fn wifi_band() -> Option<String> {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let out = std::process::Command::new("netsh").args(["wlan", "show", "interfaces"]).creation_flags(CREATE_NO_WINDOW).output().ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    for line in text.lines() {
        let v = line.split(':').nth(1).map(str::trim).unwrap_or("");
        for band in ["2.4 GHz", "5 GHz", "6 GHz"] {
            if v == band { return Some(band.to_string()); }
        }
    }
    None
}

#[cfg(not(windows))]
pub fn wifi_band() -> Option<String> { None }

/// Adds "Send with WaveLink" to the Explorer right-click menu for files (current user only).
#[cfg(windows)]
pub fn register_context_menu() -> std::io::Result<()> {
    use winreg::enums::HKEY_CURRENT_USER;
    use winreg::RegKey;
    let exe = std::env::current_exe()?;
    let exe = exe.to_string_lossy();
    let hkcu = RegKey::predef(HKEY_CURRENT_USER);
    let (key, _) = hkcu.create_subkey(r"Software\Classes\*\shell\WaveLink")?;
    key.set_value("", &"Send with WaveLink")?;
    key.set_value("Icon", &exe.to_string())?;
    let (cmd, _) = key.create_subkey("command")?;
    cmd.set_value("", &format!("\"{exe}\" --send \"%1\""))?;
    Ok(())
}

#[cfg(not(windows))]
pub fn register_context_menu() -> std::io::Result<()> {
    Ok(())
}

/// Asks Windows (UAC prompt) to allow WaveLink's ports on private networks only.
#[cfg(windows)]
pub fn add_firewall_rule() -> std::io::Result<()> {
    let exe = std::env::current_exe()?;
    let rule = format!(
        "New-NetFirewallRule -DisplayName 'WaveLink' -Direction Inbound -Action Allow -Profile Private -Program '{}'",
        exe.to_string_lossy().replace('\'', "''")
    );
    let status = std::process::Command::new("powershell")
        .args([
            "-NoProfile",
            "-Command",
            &format!("Start-Process powershell -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile','-Command',\"{}\"", rule.replace('"', "`\"")),
        ])
        .status()?;
    if status.success() {
        Ok(())
    } else {
        Err(std::io::Error::other("firewall rule was not added"))
    }
}

#[cfg(not(windows))]
pub fn add_firewall_rule() -> std::io::Result<()> {
    Ok(())
}

/// Encrypts the identity key for this Windows user (DPAPI). Identity on other systems is file-mode 0600.
#[cfg(windows)]
pub fn protect(data: &[u8]) -> Option<Vec<u8>> {
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Cryptography::{CryptProtectData, CRYPT_INTEGER_BLOB};
    unsafe {
        let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: std::ptr::null_mut() };
        if CryptProtectData(&input, std::ptr::null(), std::ptr::null(), std::ptr::null(), std::ptr::null(), 0, &mut out) == 0 {
            return None;
        }
        let v = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(out.pbData as _);
        Some(v)
    }
}

#[cfg(windows)]
pub fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Cryptography::{CryptUnprotectData, CRYPT_INTEGER_BLOB};
    unsafe {
        let input = CRYPT_INTEGER_BLOB { cbData: data.len() as u32, pbData: data.as_ptr() as *mut u8 };
        let mut out = CRYPT_INTEGER_BLOB { cbData: 0, pbData: std::ptr::null_mut() };
        if CryptUnprotectData(&input, std::ptr::null_mut(), std::ptr::null(), std::ptr::null(), std::ptr::null(), 0, &mut out) == 0 {
            return None;
        }
        let v = std::slice::from_raw_parts(out.pbData, out.cbData as usize).to_vec();
        LocalFree(out.pbData as _);
        Some(v)
    }
}

#[cfg(not(windows))]
pub fn protect(data: &[u8]) -> Option<Vec<u8>> {
    Some(data.to_vec())
}

#[cfg(not(windows))]
pub fn unprotect(data: &[u8]) -> Option<Vec<u8>> {
    Some(data.to_vec())
}
