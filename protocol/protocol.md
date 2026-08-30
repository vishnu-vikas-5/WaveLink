# AetherLink Transfer Protocol Specification (v1.0)

AetherLink is an application-layer peer-to-peer binary + JSON frame protocol operating over local TCP with TLS 1.3 encryption.

## 1. Network Discovery & Service Type

- **mDNS / Bonjour / NSD Service Type**: `_vtransfer._tcp` (or `_aetherlink._tcp`)
- **TXT Record Keys**:
  - `name`: Human-readable device name (e.g., `Vishnu's MacBook` or `Vishnu's S23`)
  - `kind`: Device platform (`mac` or `android`)
  - `pv`: Protocol version (`1`)
  - `id`: Unique persistent device ID UUID string
  - `port`: Active listener port (e.g. `52341`)

---

## 2. Framing & Transport Layer

Every frame sent across the TCP stream consists of an 8-byte Binary Frame Header followed by the Payload.

### 2.1 Frame Header Layout (8 Bytes)

| Offset | Field Name | Type | Description |
| :--- | :--- | :--- | :--- |
| `0..3` | `Magic` | `UInt32` (BE) | Fixed magic bytes: `0x41455448` (`AETH`) |
| `4` | `Version` | `UInt8` | Protocol version (`0x01`) |
| `5` | `MessageType` | `UInt8` | Frame payload message type ID |
| `6..7` | `PayloadLength`| `UInt16` (BE)| Length of payload following header (up to 65,535 bytes for control messages, or binary payload for chunks) |

For `FILE_CHUNK` (Type `0x05`), `PayloadLength` represents the metadata length, followed by binary chunk payload data of specified length.

---

## 3. Message Types (`MessageType` Code)

| Type Hex | Name | Payload Format | Description |
| :--- | :--- | :--- | :--- |
| `0x01` | `HELLO` | JSON | Device metadata handshake |
| `0x02` | `PAIR_REQ` | JSON | Security pairing request with 6-digit PIN challenge |
| `0x03` | `PAIR_RESP` | JSON | Pairing PIN authorization response |
| `0x04` | `TRANSFER_REQ` | JSON | Transfer proposal (file count, total size, transfer ID) |
| `0x05` | `TRANSFER_RESP`| JSON | Accept or decline response |
| `0x06` | `FILE_META` | JSON | Metadata for an individual file/folder entry |
| `0x07` | `FILE_CHUNK` | JSON Header + Binary | Chunk metadata + raw byte block (default 1 MiB) |
| `0x08` | `CHUNK_ACK` | JSON | Chunk reception acknowledgment / chunk bitmap |
| `0x09` | `RESUME_REQ` | JSON | Query for missing chunks during transfer resume |
| `0x0A` | `RESUME_RESP` | JSON | List/bitset of received chunk indices |
| `0x0B` | `TRANSFER_DONE`| JSON | Notification of completed transfer session |
| `0x0C` | `CANCEL` | JSON | Transfer session cancellation by sender or receiver |
| `0x0D` | `ERROR` | JSON | Protocol error code and message |

---

## 4. Lifecycle Protocol Flow

```
Sender                                            Receiver
  │                                                   │
  ├─────── [0x01] HELLO (Device Meta) ───────────────>│
  │<────── [0x01] HELLO (Device Meta) ────────────────┤
  │                                                   │
  ├─────── [0x02] PAIR_REQ (Pin / Key Auth) ─────────>│
  │<────── [0x03] PAIR_RESP (Approved/Denied) ────────┤
  │                                                   │
  ├─────── [0x04] TRANSFER_REQ (Summary) ────────────>│
  │<────── [0x05] TRANSFER_RESP (Accepted) ───────────┤
  │                                                   │
  ├─────── [0x06] FILE_META (File 1 of N) ───────────>│
  ├─────── [0x07] FILE_CHUNK (Chunk 0) ──────────────>│
  ├─────── [0x07] FILE_CHUNK (Chunk 1) ──────────────>│
  │<────── [0x08] CHUNK_ACK (Chunk 0, 1) ─────────────┤
  │       ...                                         │
  ├─────── [0x07] FILE_CHUNK (Chunk M) ──────────────>│
  ├─────── [0x0B] TRANSFER_DONE ─────────────────────>│
  │<────── [0x0B] TRANSFER_DONE (Acknowledged) ───────┤
```

---

## 5. JSON Schemas

### 5.1 Device Info (`HELLO`)
```json
{
  "deviceId": "550e8400-e29b-41d4-a716-446655440000",
  "deviceName": "Vishnu's MacBook",
  "deviceType": "mac",
  "protocolVersion": 1,
  "capabilities": ["file-transfer", "folder-transfer", "resume"]
}
```

### 5.2 File Metadata (`FILE_META`)
```json
{
  "transferId": "tr_98234712983",
  "fileId": "file_001",
  "name": "project.zip",
  "relativePath": "project/project.zip",
  "totalSizeBytes": 2587349821,
  "chunkSize": 1048576,
  "totalChunks": 2468,
  "sha256Hash": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "isFolder": false
}
```

### 5.3 File Chunk (`FILE_CHUNK`)
```json
{
  "transferId": "tr_98234712983",
  "fileId": "file_001",
  "chunkIndex": 3581,
  "offset": 3754827776,
  "chunkSizeBytes": 1048576,
  "sha256Checksum": "a1b2c3d4..."
}
```

### 5.4 Resume Query (`RESUME_REQ`)
```json
{
  "transferId": "tr_98234712983",
  "fileId": "file_001",
  "receivedChunks": [0, 1, 2, 3, ..., 3580]
}
```
