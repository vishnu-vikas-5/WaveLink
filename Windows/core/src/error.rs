use thiserror::Error;

#[derive(Debug, Error)]
pub enum Error {
    #[error("network error: {0}")]
    Io(#[from] std::io::Error),
    #[error("TLS error: {0}")]
    Tls(#[from] rustls::Error),
    #[error("protocol error: {0}")]
    Protocol(String),
    #[error("the other device refused ({code}): {message}")]
    Refused { code: String, message: String },
    #[error("not enough free space: {needed} bytes needed, {free} free")]
    NoSpace { needed: u64, free: u64 },
    #[error("this device's identity changed since you paired; it may be a different device")]
    IdentityChanged,
    #[error("pairing was not confirmed")]
    PairingFailed,
    #[error("the connection went quiet for too long")]
    Timeout,
    #[error("the connection closed")]
    Closed,
    #[error("cancelled")]
    Cancelled,
    #[error("the file changed on the sending device during the transfer; send it again")]
    SourceChanged,
    #[error("JSON: {0}")]
    Json(#[from] serde_json::Error),
}

pub type Result<T> = std::result::Result<T, Error>;

impl Error {
    pub fn protocol(msg: impl Into<String>) -> Self {
        Error::Protocol(msg.into())
    }
}
