# WaveLink Transfer Protocol v2

Status: draft, implemented in the Rust core (`/Windows/core`, the reference),
Kotlin (`/Android/.../v2`) and Swift (`/macOS/V2`). Test vectors are in
`/protocol/test-vectors/` and every implementation's tests load them.

v2 sits next to v1. v1 (port 52341, `protocol.md` plus the real behaviour in
`AUDIT.md`) is unchanged and still works between any two apps.

All integers are big-endian. "MB" means 10^6 bytes, "MiB" 2^20 bytes.

## 1. Ports and discovery

| Port | Use |
| ---: | :--- |
| 52341/tcp | v1 transfers, and v2 version negotiation (section 2) |
| 52342/udp | v1 beacon (unchanged) |
| 52343/tcp | **v2, TLS 1.3 only** |
| 52344/tcp | speed test (`speedtest.md`) |
| 52345/tcp | browser page for iPhone and other browsers (Phase 3) |

mDNS service type stays `_vtransfer._tcp` on port 52341. v2 apps add TXT keys:

- `pv=2`
- `p2=52343` (the v2 port)

## 2. Choosing v1 or v2

A v2 sender picks the protocol like this:

1. If the peer's TXT record has `pv>=2` and `p2`, connect with TLS to `p2`.
2. Otherwise connect to 52341. Old Android receivers send a text line
   `AETHERLINK_NAME:<name>\n` as soon as you connect: if the first bytes are
   `AETHERLINK_NAME:`, read and drop up to and including the first `\n`
   (at most 256 bytes; give up waiting for it after 300 ms).
3. Send a **v1 frame** (8-byte v1 header, version byte `0x01`, type `0x01`
   HELLO) whose JSON says `"protocolVersion": 2` and `"v2Port": 52343`.
4. Wait up to 2 s for a v1 HELLO back.
   - `protocolVersion >= 2` with `v2Port`: close, connect with TLS to `v2Port`.
   - `protocolVersion == 1` (old Android), or no answer (old Mac ignores HELLO):
     carry on with v1 on the same connection, exactly as v1 senders do today.

A v2 receiver's v1 server answers a HELLO with `protocolVersion: 2` and
`v2Port`. It never sends v2 frames on 52341. Nothing v1 peers do changes.

Why not upgrade the same socket: Network.framework (Mac) cannot start TLS on an
existing plain TCP connection, and a TLS handshake sent to an old v1 receiver
on 52341 would be dropped (Android) or scanned byte by byte (Mac).

## 3. TLS and device identity

- TLS 1.3 only, ALPN `wavelink/2`. Both sides present a certificate (mutual TLS).
- Each install creates one ECDSA P-256 key pair and a self-signed X.509
  certificate on first launch and keeps it: Mac Keychain, Android Keystore,
  Windows file protected with DPAPI.
- The TLS stacks accept any certificate during the handshake (there is no CA).
  Trust is decided right after the handshake by the **fingerprint**:
  `fingerprint = SHA-256(certificate DER)`, 32 bytes, shown as lowercase hex.
- Trusted devices are stored as `{deviceId, deviceName, fingerprint}`.
  - Fingerprint trusted: no pairing step.
  - `deviceId` known but fingerprint different: refuse with
    `identity_changed` and tell the user. Never re-pair silently.
  - Unknown: pairing (section 4) is required before any transfer.

## 4. First pairing: PIN plus verification code

Runs inside the TLS connection, after HELLO.

1. The receiver shows a 6-digit PIN (random, new for each pairing attempt).
2. The sender's user types it; the sender sends `PAIR_REQ {"pin": "123456"}`.
3. Both devices compute and show the **verification code** (below). Each user
   checks the codes are the same on both screens.
4. The receiver's user taps "Codes match": receiver sends
   `PAIR_RESP {"accepted": true}`. A wrong PIN gets `{"accepted": false,
   "reason": "bad_pin"}`; after 3 wrong PINs the receiver closes and makes a
   new PIN.
5. The sender's user also confirms the code. Only then does either side store
   the other as trusted (trust on first use, pinned by fingerprint).

Verification code (both sides get the same digits only if neither TLS
connection was intercepted, because an attacker in the middle would have to
present its own certificate to each side):

```
a, b    = the two 32-byte fingerprints, a <= b (bytewise)
digest  = SHA-256("WaveLink-SAS-v1" || a || b)
code    = (uint32 from digest[0..4]) mod 1_000_000, zero-padded to 6 digits
```

Shown as `123 456`. Vectors: `test-vectors/sas.json`.

## 5. Frames

Every v2 message is one frame:

| Offset | Size | Field |
| ---: | ---: | :--- |
| 0 | 4 | magic `0x41455448` ("AETH", same as v1) |
| 4 | 1 | version `0x02` |
| 5 | 1 | type |
| 6 | 2 | flags, `0` (reserved; receivers ignore unknown bits) |
| 8 | 4 | payload length, at most 8 MiB (`8388608`) |
| 12 | n | payload |

A receiver closes the connection on a bad magic, a version other than 2, or a
length over the maximum. Vectors: `test-vectors/frames.json`.

### Message types

| Type | Name | Payload | Direction |
| :--- | :--- | :--- | :--- |
| `0x01` | HELLO | JSON | both |
| `0x02` | PAIR_REQ | JSON `{pin}` | sender to receiver |
| `0x03` | PAIR_RESP | JSON `{accepted, reason?}` | receiver to sender |
| `0x04` | OFFER | JSON (below) | sender to receiver |
| `0x05` | OFFER_RESP | JSON (below) | receiver to sender |
| `0x07` | DATA | binary (below) | sender to receiver |
| `0x08` | ACK | JSON `{file, durable, conn}` | receiver to sender |
| `0x09` | NACK | JSON `{file, offset, length, reason}` | receiver to sender |
| `0x0A` | FILE_END | JSON `{file, sha256}` | sender to receiver |
| `0x0B` | FILE_RESULT | JSON `{file, ok, missing?, reason?}` | receiver to sender |
| `0x0C` | CANCEL | JSON `{transferId, reason}` | both |
| `0x0D` | ERROR | JSON `{code, message}` | both |
| `0x0E` | DONE | JSON `{transferId}` | sender to receiver |
| `0x0F` | PING | empty | both |
| `0x10` | PONG | empty | both |
| `0x11` | JOIN | JSON `{transferId, joinToken}` | sender to receiver, extra connections |

Unknown types: answer `ERROR {"code":"protocol"}` and close.

### HELLO

The sender (the side that connected) sends HELLO first; the receiver answers
with its own HELLO, adding `"paired": true` when it already trusts the
sender's fingerprint.

```json
{"deviceId":"…","deviceName":"…","deviceType":"mac|android|windows",
 "protocolVersion":2,"capabilities":["resume","parallel"],
 "maxChunk":4194304,"maxConnections":4,"paired":false}
```

The sender pairs (section 4) unless the receiver said `paired: true` **and**
the sender also trusts the receiver's fingerprint. A receiver accepts
`PAIR_REQ` even from a device it already trusts.

### OFFER and OFFER_RESP

```json
{"transferId":"32 lowercase hex chars (128-bit random)",
 "chunkSize":1048576,
 "files":[{"index":0,"name":"movie.mkv","size":21474836480,"modified":1766500000}],
 "totalSize":21474836480,
 "joinToken":"32 hex chars, only if the sender may open extra connections"}
```

- `name` is a bare file name. Receivers strip any path: take the part after
  the last `/` or `\`, drop control characters, trim spaces, turn `.`/`..`/empty into
  `file` instead, cap at 255 bytes of UTF-8. A sub-folder layout is not part of
  v2.0.
- `chunkSize` is 1 MiB to 4 MiB and a power of two.
- `modified` (Unix seconds) and `size` identify the source version. A resume
  is only valid if both match what the receiver stored.

Receiver answer:

```json
{"transferId":"…","accepted":true,
 "files":[{"index":0,"missing":[[0,21474836480]]}]}
```

- New file: `missing` is the whole file. Resumed file: only the byte ranges
  still needed. Ranges are `[start, end)` and chunk-aligned except the last.
- `accepted:false` comes with `reason`: `declined`, `no_space`, `busy`,
  `not_paired`.
- **Free space is checked before accepting.** The receiver needs
  `remaining bytes + max(512 MiB, 2% of the volume)` free. Otherwise
  `no_space`, and the UI says how much is needed and how much is free.
- On accept the receiver preallocates every new file at full size (so a full
  disk fails now, not at 95%).

### DATA

| Offset | Size | Field |
| ---: | ---: | :--- |
| 0 | 4 | file index |
| 4 | 8 | byte offset in the file |
| 12 | 4 | CRC32C (Castagnoli) of the data |
| 16 | n | data, `n <= chunkSize` |

One DATA frame carries one chunk: `offset` is a multiple of `chunkSize` and `n`
is `chunkSize` except for the file's last chunk. Vectors:
`test-vectors/crc32c.json`, `test-vectors/frames.json`.

The receiver checks the CRC. On mismatch it does not write, sends
`NACK {"file":0,"offset":…,"length":…,"reason":"crc"}`, and the sender sends
that chunk again. TLS already protects the wire, so a CRC failure points to a
bug or a memory/disk fault; it is still caught.

### ACK and the window

- The receiver writes chunks, and every 16 MiB of newly written data (and at
  the end of each file) it flushes the file to disk (`fdatasync` /
  `F_FULLFSYNC` is not required, `fsync` level), then saves the range map
  (section 6), then sends `ACK {"file":0,"durable":N}` where `N` is the
  number of bytes of that file now safely on disk.
- The sender keeps at most **64 MiB** of DATA payload sent on a connection
  but not yet covered by that connection's latest `conn` value. Acks are cumulative per file, never per chunk, so round-trip
  time does not limit speed.

### End of a file

1. After its last missing chunk the sender sends
   `FILE_END {"file":0,"sha256":"64 hex"}` (SHA-256 of the whole source file).
2. The receiver waits until every chunk is on disk, flushes, and computes the
   SHA-256 of the part file (it hashes in order while receiving; after a resume
   it re-reads what it already had).
3. Hash matches: rename the part file to the final name in one step (atomic
   rename in the same folder; if the name is taken, add ` (1)`, ` (2)`, …),
   delete the range map, send `FILE_RESULT {"file":0,"ok":true}`.
4. Chunks still missing: `FILE_RESULT {"ok":false,"missing":[[s,e],…]}`. The
   sender sends them and a new FILE_END.
5. Hash mismatch: the receiver re-reads every chunk and checks it against the
   CRC it stored when the chunk arrived. Chunks that fail are listed as
   `missing` (as in 4). If every chunk passes, the source changed during the
   transfer: `{"ok":false,"reason":"source_changed"}`, the part file and map
   are deleted, and the user is told to send again.
6. After the last file: `DONE`, then both close.

### Cancel

Either side may stop a transfer on purpose with `CANCEL {"transferId", "reason": "cancelled"}`.
The other side stops. The receiver deletes the transfer's partial files (`.wlpart` and its
map), so a cancelled transfer leaves nothing behind and does not resume; sending again starts
from zero. A sender that cancels keeps reading until the receiver closes the connection (at
most 5 seconds), so that closing does not reset the connection before CANCEL is read. A
sender treats CANCEL from the receiver as final and does not retry. Files that were already
verified and saved stay.

### Liveness

PING every 10 s when nothing else was sent; PONG in reply. No frame for 120 s
means the connection is dead. (It was 30 s; a slow disk flushing 16 MiB on a busy
machine was seen to stall an ACK for longer than that, so the limit was raised.) Either side may close; the transfer is then
paused, not failed.

### Parallel connections (optional, off by default)

With `joinToken` in the OFFER and `maxConnections > 1` on both sides, the
sender may open up to 3 more TLS connections and send `JOIN` as their first
frame after HELLO. Each connection carries DATA for a disjoint set of chunks;
ACK/NACK go back on the connection the chunk came from. FILE_END and DONE go
on the first connection only. Apps only turn this on where measurement shows a
gain (see `TESTING.md`).

## 6. Resume and the range map

The receiver keeps, next to the part file `<name>.wlpart`, a map file
`<name>.wlpart.map` (JSON), rewritten atomically (write temp file, fsync,
rename) at every ACK:

```json
{"v":1,"transferId":"…","peer":"fingerprint hex","name":"movie.mkv",
 "size":21474836480,"modified":1766500000,"chunkSize":1048576,
 "done":"base64 bitmap, bit i (MSB first) = chunk i is durable",
 "crc":"base64 of uint32 CRC32C per chunk, 0 if not received"}
```

- Only chunks flushed to disk before the map was written are marked done, so
  after a crash, power loss, app restart or reboot the map never claims data
  that is not on disk.
- A sender reconnecting with the same `transferId`, `peer`, `name`, `size` and
  `modified` gets only the missing ranges in OFFER_RESP.
- Senders keep a small record of unfinished outgoing transfers
  (`transferId`, source path or URI, peer, size, modified) so they can offer
  the same `transferId` after a restart.
- Part files nobody resumes are deleted after 7 days.
- Vectors: `test-vectors/rangemap.json`.

## 7. Staying fast and awake

During a transfer: Mac holds an `IOPMAssertion`
(`PreventUserIdleSystemSleep`); Android runs a foreground service with a
`WifiLock` (`WIFI_MODE_FULL_LOW_LATENCY` on Android 10+, else
`WIFI_MODE_FULL_HIGH_PERF`) and a partial `WakeLock`; Windows calls
`SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED)`. All released
when the transfer ends or pauses.

Apps warn when the Wi-Fi link is on 2.4 GHz, and when two devices that can see
each other in discovery cannot connect (a sign of a guest or client-isolated
network).

## 8. Privacy

Implementations never log file names, file contents, IP addresses or
fingerprints. Errors are logged by code only.
