# WaveLink 2: what was tested, what was measured, and what still needs a real device

Last updated 2026-12-24 on branch `transfer-v2`.

Everything marked **PASS** below runs automatically in GitHub Actions on every push
(`.github/workflows/v2-ci.yml` and `windows.yml`). Everything marked **NOT RUN** needs real
hardware that the build machines do not have: two devices on the same Wi-Fi, an iPhone, a
Windows PC. No speed in this file was measured over Wi-Fi.

## 1. Required tests

| Test | Rust core (Windows app) | Kotlin core (Android app) | Swift (Mac app) |
| :--- | :--- | :--- | :--- |
| Kill the connection at 30%, 60%, 95%, then resume and check SHA-256 | **PASS** (`resume_after_disconnect_at_30_60_95_percent`, 256 MiB file) | **PASS** (`V2TransferTest.resumeAt30_60_95`) | **PASS** (`V2InteropTests`: Rust sender cuts the connection, Swift receiver resumes) |
| Kill and restart the receiving app mid-transfer | **PASS** (`receiver_app_killed_and_restarted_mid_transfer`) | covered by the same resume path, not a separate test | covered by interop test above |
| Corrupt one chunk: detected and sent again | **PASS** (`corrupted_chunk_is_detected_and_resent`) | **PASS** (`corruptChunkResent`) | **PASS** (interop: Rust sender flips a byte, Swift receiver NACKs it) |
| Not enough space: clear error up front, nothing left behind | **PASS** (`not_enough_space_is_refused_up_front_with_nothing_left_behind`, real 64 MiB tmpfs) | **PASS** (`noSpaceRefusedUpFront`, real tmpfs) | not automated (macOS runners cannot mount a small volume) |
| Disk fills up during the transfer: no damaged file, resumes after space is freed | **PASS** (`disk_filling_up_mid_transfer_leaves_no_bad_file_and_can_resume`) | NOT RUN | NOT RUN |
| Wrong PIN refused, right PIN remembered; changed identity refused | **PASS** | **PASS** (`fullTransferAndPairingMemory`) | vectors only |
| Same bytes on the wire as the other platforms (shared test vectors) | **PASS** (5 vector sets) | **PASS** (5) | **PASS** (6, incl. certificate layout) |
| Talks to the other implementations over real TLS | Rust ⇄ Kotlin **PASS**, Rust ⇄ Swift **PASS** | | |
| Version negotiation with old v1 apps (v1 HELLO, Android banner) | | **PASS** (`V1ProbeTest`, 4 cases) | |
| Browser page: one-time QR token, approval, Range downloads (206/416), resumable upload with CRC32C per piece and SHA-256 at the end, app restart mid-upload | **PASS** (`tests/web.rs`, 4 tests) | **PASS** (`V2WebTest`, 3 tests) | **PASS** (`V2WebTests`, 4 tests) |
| Cancel: the sender stops and the receiver deletes the partial files | **PASS** (`cancel_stops_the_sender_and_the_receiver_deletes_partial_files`, `receiver_cancel_stops_the_sender_and_leaves_nothing`) | **PASS** (`V2InteropTest.senderCancelDeletesPartialFiles`, `receiverCancelStopsSenderAndDeletesPartialFiles`) | **PASS** (`V2InteropTests`: Swift sender cancels to the Rust receiver, Rust sender cancels to the Swift receiver) |
| Browser page cancel deletes the partial upload | **PASS** (`cancel_deletes_the_partial_upload`) | **PASS** (`cancelDeletesThePartialUpload`) | **PASS** (`testCancelDeletesThePartialUpload`) |
| Browser page upload: the file arrives whole when the connection drops, and the phone hashes each byte once | **PASS** in Node (`webpage/tests/upload.test.js`, runs the page's own `upload()`). Before this fix, a 9.4 MB test file with a drop every third piece was hashed 30.4 MB worth, because each retry hashed again what had already arrived | | |
| Browser page upload stopped from the app (Cancel on the Mac, PC or Android): page told with 410, partial file deleted | **PASS** (`app_cancel_stops_the_page_and_deletes_the_partial_upload`) | **PASS** (`appCancelStopsThePageAndDeletesThePartialUpload`) | runs in CI (`testAppCancelStopsThePageAndDeletesThePartialUpload`) |
| Browser page sends three pieces at once: an early piece waits for the one before it, file and SHA-256 come out right; a piece left waiting from a dropped attempt does not write | **PASS** (`pieces_sent_at_once_are_written_in_order`, `a_waiting_piece_gives_up_when_the_page_restarts_the_upload`); page side **PASS** in Node (`upload.test.js`, three at once, with and without drops) | **PASS** (`piecesSentAtOnceAreWrittenInOrder`, `aWaitingPieceGivesUpWhenThePageRestartsTheUpload`) | runs in CI (`testPiecesSentAtOnceAreWrittenInOrder`) |
| Page's Check speed endpoint keeps nothing; WaveLink icon served for the iPhone home screen | **PASS** (`speed_check_reads_and_keeps_nothing`, `serves_the_wavelink_icon`) | **PASS** (`speedCheckReadsAndKeepsNothing`, `servesTheWaveLinkIcon`) | runs in CI (`testSpeedCheckAndIcon`) |
| Windows receive prompt shows the size and free space (it showed "NaN GB" until Dec 25: the app sent `total_bytes`, the window read `totalBytes`) | **PASS** (`accept_offer_prompt_uses_the_names_the_window_reads`, fails on the old code) | n/a (native dialog) | n/a (native dialog) |
| Browser page's own JavaScript SHA-256 and CRC32C | **PASS** in Node (`webpage/tests/hash.test.js`), not in a real browser | | |

What "resume" measured (Rust, 256 MiB file, CI run on 2026-12-24): cut at 30% → resumed with
33.5 MB already saved; 60% → 117.4 MB; 95% → 218.1 MB. The receiver only counts data as saved
after it is flushed to disk (every 16 MiB), so a resume restarts from the last flush, not from
the exact byte where the cut happened. Every resumed file matched its SHA-256.

## 2. Speed

### Measured (no Wi-Fi involved)

All on one Linux build machine (4 vCPU Xeon), sender and receiver on the same computer over
loopback, TLS 1.3 on, receiver writing to disk with fsync. This shows the app's own ceiling on
a fast computer. **It says nothing about your Wi-Fi.**

| What | Result |
| :--- | :--- |
| 20 GB of generated data, Rust CLI to Rust CLI | **69.74 s, 286.8 MB/s**, SHA-256 matched (`ec8baecf…71e4fe7`) |
| Chunk size, 4 GB each, two runs | 1 MiB: 297.8 / 280.9 MB/s · 2 MiB: 299.0 / 293.7 · 4 MiB: 299.8 / 288.1. No clear winner, so 1 MiB is the default (smaller resends after a damaged chunk). |
| Speed-test protocol, Kotlin and Python, loopback | about 1.4–1.6 GB/s (no disk, no TLS) |
| Browser page hashing in Node (not a phone) | SHA-256 43–94 MB/s, CRC32C 270–320 MB/s |

Parallel connections (2–4 at once) were **not built**. The spec asked for them only if a
benchmark showed a gain, and that can only be measured on Wi-Fi. On loopback one connection
already reaches about 290 MB/s, far above the 17 MB/s target.

### NOT RUN: real 20 GB transfer between two devices on Wi-Fi

This is the test that decides whether 20 GB fits in 20 minutes (needs about 17 MB/s) or 10
minutes (about 34 MB/s). Steps:

1. Put both devices on the same **5 GHz** Wi-Fi, in the same room as the router. Plug them in.
2. In both apps open the speed test (Settings on Mac and Android; the "Speed test" button next to the device on Windows)
   and run it from one device to the other. Write down MB/s, band and link speed, and the
   "20 GB takes X minutes … PASS/FAIL" line.
3. Real transfer with generated data (no real file needed), using the CLI from `Windows/core`
   (`cargo build --release -p wavelink-core`) on two computers:
   - receiver: `wavelink-cli receive --dir <empty folder> --state <folder> --pin 123456`
   - sender: `wavelink-cli send --host <receiver IP> --state <folder> --generate 20G --pin 123456`
   - The sender prints `MBps=` and `projected_20GB_minutes=`; check `wavelink-cli hash <received file>` against
     `wavelink-cli hash-generated 20G` on the sender.
4. With the apps instead: send a real 20 GB file from Mac to Android and the reverse, time it,
   and confirm the app says the file was verified.
5. Record: devices, Wi-Fi band and router, MB/s, minutes for 20 GB, PASS/FAIL against 20 and
   10 minutes.

## 2b. Browser page speed without a network (measured 2026-12-25)

`webpage/tests/upload.bench.js` runs the page's own upload code in Node against the real page
server (`cargo run --release --example web_bench`) on one Linux machine over loopback, so there
is no Wi-Fi at all. A 537 MB file took 9.74 s, **55.1 MB/s**. Of that time, the page's JavaScript
SHA-256 took 6.19 s and its CRC32C took 1.60 s; reading, sending and the server's writing overlap
with them. So the page code itself is not what limits an iPhone to 2 to 3 MB/s; the Wi-Fi path
is. iPhone JavaScript speed was not measured.

Three pieces at once (same machine, loopback, 537 MB, run twice each on 2026-12-25): one at a
time 61.9 and 60.8 MB/s; three at once 70.9 and 67.3 MB/s. Over loopback the computer is the
limit, so this only shows that sending three at once costs nothing. Whether it helps over an
iPhone hotspot or home Wi-Fi was **not measured**: the page's **Check speed** button measures one
connection against three on the real phone and network, and the page then uses the faster.

## 3. NOT RUN: iPhone browser page on a real iPhone

The server side is tested on all three platforms (above). The page in a real Safari was not.
Checklist:

- [ ] Mac, Android and Windows: "Share with an iPhone" shows a QR code; the iPhone camera opens the page.
- [ ] The app asks to allow the iPhone; "Don't allow" leaves the page saying it was refused.
- [ ] The same QR code does not work a second time; a code older than 10 minutes does not work.
- [ ] Download a 4 GB+ shared file: Safari asks where to save, the size is right, a paused/failed
      download can continue (Range), and the file opens.
- [ ] Upload a 4 GB+ video from Photos: progress moves, turning Wi-Fi off and on mid-way continues
      from where it stopped, and the app saves the file only after the SHA-256 check passes.
- [ ] Screen stays on during an upload (hidden looping video); with Auto-Lock on and the screen
      turned off by hand, the page says to keep it on and resumes when reopened.
- [ ] Page warns that it is not encrypted; iPhone-to-iPhone message is shown where it applies.
- [ ] Page works in Chrome and Firefox on iPhone too, and in a desktop browser.

## 4. NOT RUN: checks on each real device

**Mac** (CI builds it and runs 14 tests; nobody has clicked through the app):
- [ ] First launch asks for local network access; pairing PIN and matching code work with Android and Windows.
- [ ] Sending to an old v1 Android app still works (falls back to v1).
- [ ] Mac stays awake during a long transfer (screen may sleep).
- [ ] 2.4 GHz warning appears when sending on 2.4 GHz.
- [ ] Note: `Info.plist` says macOS 12, but the code needs macOS 14 (it was already so before v2).

**Android** (CI builds debug and minified release APKs; nobody has run them on a phone):
- [ ] Foreground notification while transferring; screen off for 30+ minutes does not stop a transfer.
- [ ] Receiving 20 GB with low free space shows the "not enough space" message before starting.
- [ ] The release (minified) APK still pairs and transfers (R8 could strip something only used at run time).
- [ ] QR code for the browser page scans (it is now a real QR code; the old generator drew a placeholder pattern).

**Windows** (CI builds the installer and runs the Rust tests on Windows; the app itself is UNTESTED):
- [ ] Installer runs; SmartScreen warning as expected for an unsigned app.
- [ ] First run asks to allow WaveLink through the firewall on private networks.
- [ ] Mac and Android find the PC (mDNS), pairing works both ways.
- [ ] Tray icon, drag and drop, Explorer "Send with WaveLink", notifications, auto-start, history.
- [ ] PC stays awake during a transfer; 2.4 GHz warning (read from `netsh wlan show interfaces`).

## 5. How to run the automated tests yourself

```bash
# Rust core (Windows app) – vectors, transfers, browser page. Full-disk tests need root for tmpfs.
cd Windows && cargo test --release -p wavelink-core

# Kotlin core (Android app) on a normal JVM, including Kotlin <-> Rust over TLS
cd Windows && cargo build --release -p wavelink-core && cd .. && gradle -p Android/jvm-tests test

# Swift (Mac app), including Swift <-> Rust over TLS
cd Windows && cargo build --release -p wavelink-core && cd ../macOS && \
  WAVELINK_RUST_CLI=$PWD/../Windows/target/release/wavelink-cli swift test

# Browser page hashing
node webpage/tests/hash.test.js

# After editing /webpage, re-embed it in the Mac app (CI checks this)
python3 tools/embed_webpage.py
```

## 6. Environment variables and secrets

- `WAVELINK_RUST_CLI`: path to the Rust test CLI, only for the Swift interop tests.
- JVM test system properties `wavelink.vectors`, `wavelink.webpage`, `wavelink.rustcli`: set by
  the test build itself.
- No secrets, API keys or accounts anywhere. The release workflow uses only the built-in
  `GITHUB_TOKEN` to create a **draft** release.

## iPhone Personal Hotspot (PARTLY RUN)

Result so far, 2026-12-25: tested by the owner on a real iPhone with a Mac joined to the iPhone's hotspot.
The iPhone page connects (steps 1 to 3, page opening). Not yet recorded: the iOS version, whether the code used
IPv6, a download and upload, the speed, and step 4 (Android as the hotspot).

Needs a real iPhone. Record the iOS version.

1. Turn on Personal Hotspot on the iPhone. Join it from the Mac (or Windows PC, or Android phone).
2. In WaveLink, choose Connect iPhone. Note whether the code shows a dotted address or one in brackets (IPv6).
3. Scan it with the same iPhone. Check that the page opens, a download works and an upload works.
4. Repeat with the Android phone as the hotspot and the iPhone joined to it.

Expected: on iOS 18 and later the code uses IPv6, because hotspot clients all get 192.0.0.2 there.
Not known yet: whether every carrier gives hotspot clients an IPv6 address. Without one, step 3 will fail and
the fix is the Android-as-hotspot setup, or a Wi-Fi router.
