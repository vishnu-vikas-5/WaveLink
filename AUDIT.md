# WaveLink audit (Phase 0)

Audited commit: `979951c` (main, before any v2 work). This compares
`/protocol/protocol.md` with what the Mac (`/macOS`) and Android (`/Android`)
code actually does on the wire, and lists what limits speed, integrity and
security for a 20 GB transfer.

Nothing here was measured on real devices. Code paths were read by hand; the
Swift and Kotlin code could not be compiled in the audit environment (no Swift
toolchain, no Android SDK).

## 1. Spec versus code

| Topic | protocol.md says | Mac code does | Android code does |
| :--- | :--- | :--- | :--- |
| Transport security | "TCP with TLS 1.3" | Plain TCP. `NWParameters.tcp` in `MacTransferServer.swift` and `MacTransferClient.swift`, no `NWProtocolTLS` anywhere. | Plain `ServerSocket` / `Socket` in `AndroidTransferServer.kt` and `AndroidTransferClient.kt`. No `SSLSocket`. |
| Chunk size | 1 MiB (`chunkSize: 1048576`) | 32 KiB (`FileChunker.defaultChunkSize = 32_768`) | Sender uses 64,512 bytes (hard-coded in `AndroidTransferManager.kt`); `FileChunker.DEFAULT_CHUNK_SIZE` is 32 KiB but is not used by the sender. |
| Frame length field | UInt16, "or binary payload for chunks" | UInt16. A chunk frame's payload is the raw chunk; there is no chunk header. | UInt16. `Frame.create` silently clamps the length to 65,535 (`coerceAtMost(0xFFFF)`) while still writing the whole payload, so any payload over 64 KiB corrupts the stream. |
| `FILE_CHUNK` contents | JSON chunk header (index, offset, SHA-256) + binary | Raw bytes only, no index, offset or checksum. | Raw bytes only. |
| `HELLO` handshake | Both sides exchange HELLO | Client never sends HELLO. Server ignores HELLO (`default: break`). | Client never sends HELLO. Server answers HELLO with its own HELLO (`protocolVersion: 1`). |
| Pairing (`PAIR_REQ` / `PAIR_RESP`) | PIN challenge before transfer | Never sent or checked. `SecurityManager` only generates and string-compares a 6-digit PIN; nothing calls it. | Same. Nothing calls `verifyPairingPin`. |
| Accept / decline | Receiver accepts or declines | Server auto-accepts every `TRANSFER_REQ` before asking the user (`acceptHandler` is a no-op). | Same: replies `accepted = true`, then tells the UI. |
| `CHUNK_ACK`, `RESUME_REQ/RESP` | Used for acks and resume | Not implemented. | Not implemented. |
| Whole-file SHA-256 | Sent in `FILE_META` | Sender reads the whole file once to hash it before sending (a full extra read; for 20 GB that is minutes of disk time), then the receiver never checks it. | Sender sends an empty hash. Receiver never checks. |
| Frame version byte | `0x01` | Written, never checked on decode. | Written, never checked on decode. |
| Message type `0x0E` | Not in the spec | `TRANSFER_DONE_ACK` | `TRANSFER_DONE_ACK` |
| Ports | 52341 | TCP server 52341. `MacHttpServer` also defaults to 52341 but is never started (dead code), so there is no live clash today; starting it would fail to bind. UDP beacon listener 52342. | TCP server 52341. `AndroidHttpServer` also defaults to 52341 and is never started. UDP beacon sender 52342. |
| Banner | Not in the spec | Client tolerates it by accident (it only reads one frame at the end and ignores the result). | Server writes a plain-text line `AETHERLINK_NAME:<name>\n` the moment a client connects, before any frame. Used by the Mac subnet probe. |
| Service type | `_vtransfer._tcp` (or `_aetherlink._tcp`) | `_vtransfer._tcp` | `_vtransfer._tcp` |

## 2. Data integrity (will a 20 GB file arrive intact?)

These are the issues that can corrupt or lose data today, most serious first.

1. **No integrity check at all.** Neither receiver verifies anything. A file that
   stops early is reported as "File Received". `TRANSFER_DONE` closes the file
   whatever its size.
2. **Android `Frame.create` length clamp.** A payload over 65,535 bytes gets a
   wrong length in its header but is written in full, so the receiver misparses
   everything after it. Chunks today are 64,512 bytes, just under the limit, so
   this is latent, but any larger JSON or chunk breaks the stream.
3. **Android `FileChunker.readChunk` (used for content URIs) does a single
   `read()`**, which may return fewer bytes than asked; the next chunk is then
   read from `index * chunkSize`, so a short read silently drops data. It also
   opens and skips the stream from the start for every chunk (quadratic: about
   655,000 re-opens for 20 GB). The current sender does not call it, but it is
   a trap.
4. **Mac receiver** (`MacTransferServer.processBuffer`): if a header does not
   decode it drops one byte and keeps scanning, which can resynchronise onto
   file data that happens to contain `AETH` and write garbage. All work, including
   `FileHandle.write`, runs on the main queue, and a progress callback is posted
   to the main queue for every 32 KiB frame.
5. **Path traversal.** Both receivers build the output path from the sender's
   `name` field (`downloadsDirectory.appendingPathComponent(meta.name)`,
   `File(downloadsDir, meta.name)`). A name like `../../Library/LaunchAgents/x.plist`
   writes outside Downloads/Wavelink. Same in both unused HTTP servers
   (`X-File-Name`). Existing files with the same name are silently overwritten.
6. **No resume.** A dropped connection loses the whole transfer; the partial
   file stays in Downloads looking like a finished one.
7. **No free-space check** before accepting.
8. **Android sender waits for `TRANSFER_RESP` but ignores whether it was
   accepted** and marks the transfer "completed" even if the final ack never
   arrives (`if (ackFrame == null) delay(500)` and then success).

## 3. Speed limits found in the code

These cap throughput before Wi-Fi does. Figures are arithmetic from the code,
not measurements.

- **Mac sender sleeps 1.5 ms after every 32 KiB chunk** (`usleep(1500)` in
  `MacTransferManager.sendFiles`). That alone caps Mac to Android at about
  32,768 B / 1.5 ms = 21.8 MB/s, before any network time is added, and in
  practice lower. At 21.8 MB/s, 20 GB needs at least 15.3 minutes; any real
  overhead pushes it toward or past the 20-minute target.
- **Mac sender re-opens the file and seeks for every 32 KiB chunk** (`FileHandle`
  per chunk), about 610,000 opens for 20 GB, and computes a SHA-256 of every
  chunk that it then throws away.
- **Mac sender hashes the whole file first**, so a 20 GB send spends one full
  extra disk read before the first byte goes out.
- **Android sender switches to the main thread for every 64 KB chunk**
  (`withContext(Dispatchers.Main)` per chunk) and calls `flush()` per frame,
  which stalls the pipeline about 310,000 times for 20 GB.
- **Mac receiver** copies its buffer with `Data.removeFirst` per frame and does
  everything on the main queue (see 2.4).
- `tcpNoDelay = true` on bulk data streams (Android) adds small-packet overhead
  with no latency benefit for bulk transfer.
- No Wi-Fi lock, wake lock or power assertion on any platform, so phones and
  laptops may drop to power-save mode mid-transfer. The Android foreground
  service exists but only shows notifications; it does not hold a `WifiLock`
  or `WakeLock`.

## 4. Security

- **No encryption.** Files cross the Wi-Fi in clear text; anyone on the same
  network can read them.
- **No authentication.** Any device on the network can connect to port 52341
  and write files into Downloads/Wavelink with no prompt (auto-accept), and
  combined with 2.5 it can write anywhere the user can write.
- **PIN pairing exists only as unused helpers.** `SecurityManager` on both
  platforms generates a 6-digit PIN and compares strings. Nothing calls it.
- **Mac "remote relay" (`RemoteRelayClient.swift`)** subscribes to the public
  topic `https://ntfy.sh/aetherlink_room_<6 digits>/json` and downloads any
  attachment URL posted there into `~/Downloads/AetherLink`. ntfy.sh topics are
  public: anyone can subscribe (and read file links) or publish (and push files),
  and a 6-digit space (900,000 codes) can be enumerated. The download URL is
  arbitrary (any host), and the file name from the message is used as a path
  (traversal again). **Current status: dead code.** `RemoteRelayClient.shared`
  is never referenced, so it never starts. It should be deleted or kept off;
  this work does not touch it (the brief says not to rewrite existing files).
  Android's relay client is already an empty stub.
- **QR "pairing" on Mac** (`AppState.parseScannedQr`) trusts any string with a
  dot as a host, marks the pairing as connected without any check, and starts
  sending staged files to it straight away.
- **UDP beacon** (port 52342) accepts any `AETHERLINK_BEACON:NAME=..:IP=..` packet
  and adds that IP as a device; anyone on the LAN can inject fake devices.
- **Mac subnet probe** connects to port 52341 on all 254 addresses of the /24
  every time it runs.

## 5. Logging and privacy

Against the rule "never log file names, contents or IPs":

- Mac: `MacTransferClient` prints `host:port` on timeout. `MacHttpServer` and
  the relay print errors. Bonjour code prints service names.
- Android: `AndroidNsdManager` logs service names (device names).
- No file contents are logged anywhere. No file names were found in log calls.

New v2 code logs none of these.

## 6. Repository hygiene

Committed binaries (about 125 MB of the 169 MB checkout). Not deleted; listed
as candidates to move to GitHub Releases, for you to decide:

| Path | Size | Note |
| :--- | ---: | :--- |
| `AetherLink.apk` | 80.4 MB | old name |
| `Wavelink.apk` | 13.6 MB | duplicate of `web/Wavelink.apk` |
| `web/Wavelink.apk` | 13.6 MB | |
| `AetherLink.dmg` | 4.6 MB | old name |
| `Wavelink.dmg` | 4.6 MB | duplicate of `web/Wavelink.dmg` |
| `web/Wavelink.dmg` | 4.6 MB | |
| `macOS/Wavelink.dmg`, `macOS/AetherLink.dmg`, `Android/Wavelink.dmg`, `Android/AetherLink.dmg` | 17 KB each | `file` reports these as zlib data, not disk images; probably broken leftovers |

## 7. What this means for the 20 GB target

- 20 GB in 20 min needs about 16.7 MB/s sustained (20,000 MB / 1,200 s);
  in 10 min about 33.3 MB/s. (MB = 10^6 bytes throughout.)
- Mac to Android today is capped below 21.8 MB/s by the sleep alone, so it can
  at best scrape the 20-minute target and cannot reach 10 minutes.
- Even at full speed, today's protocol cannot guarantee the file arrives intact,
  and a single Wi-Fi hiccup restarts the 20 GB from zero.
- The Wi-Fi link itself is unknown until measured. That is what the new Speed
  test mode is for.

## 8. Compatibility constraints for v2 (found during the audit)

These shape how v2 can sit alongside v1:

1. v1 frames are `AETH` + version + type + UInt16 length. Android's v1 decoder
   returns `null` for any message type it does not know and then drops the
   connection, and neither side checks the version byte. So v2 must not send
   new message types or 32-bit frames on the v1 port to an unknown peer.
2. A TLS ClientHello sent to a v1 receiver on 52341 would be dropped (Android)
   or scanned byte by byte forever (Mac). So TLS must not start on 52341.
3. Network.framework cannot upgrade an open plain TCP connection to TLS
   (no STARTTLS), so the Mac cannot negotiate and then switch on the same socket.
4. Old Android receivers send a text banner before any frame; a v2 client
   talking to 52341 must skip it.

Plan that satisfies all four (details in `protocol/protocol-v2.md`, Phase 1):
v2 runs TLS on its own port (52343), advertised in the mDNS TXT record as
`pv=2` and `p2=52343`. When the TXT record is missing, a v2 sender sends a v1
`HELLO` with `protocolVersion: 2` on 52341; a v2 receiver answers
`protocolVersion: 2` plus its v2 port, an old Android answers `1`, an old Mac
answers nothing (timeout, then v1). v1 stays exactly as it is.


## Found later (during v2 work)

- **Android QR codes were not real QR codes.** `security/QRCodeGenerator.kt` drew a checkerboard
  pattern from a hash of the text, so nothing could scan it. v2 replaces it with ZXing so the
  browser-page QR code works. (The Mac generator already used Core Image and was fine.)
- **Mac minimum version mismatch.** `Info.plist` says macOS 12.0, but `Package.swift` builds for
  macOS 14, so the app will not start on macOS 12 or 13. Left as is; the site says macOS 14.
- **Long resumes could time out.** After a resume of a very large file, the receiver hashed the
  whole already-received part before answering, and the other side gave up after 30 s of
  silence. Found from a CI failure; fixed in all three implementations (hash a little at a time,
  PING while finishing, idle limit 120 s).
