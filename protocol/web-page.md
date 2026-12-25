# WaveLink browser page (iPhone and any browser)

Each app (Mac, Windows, Android) runs a small HTTP server on **port 52345** that
serves one page (`/webpage/index.html` and `/webpage/hash.js`). An iPhone scans
the QR code the app shows and uses Safari; any other browser works the same way.

**Not encrypted.** It is plain HTTP on the local Wi-Fi. The page and the apps say
so. (End-to-end encryption with a key in the URL fragment is a planned, optional
mode; it is not built yet.)

## Pairing a browser

1. The app makes a one-time token: 128-bit random, 32 hex characters, valid for
   10 minutes, usable once. The QR code is `http://<LAN-IP>:52345/?t=<token>`.
2. The page sends `POST /api/session {"token":"…"}` → `{"request":"<id>"}` and the
   app asks its user: "Allow this browser (iPhone, Safari) to connect?"
3. The page polls `GET /api/session/<request>` → `{"state":"pending"|"approved"|"denied","session":"…"}`.
4. Every API call carries `X-WaveLink-Session: <session>`; download links carry
   `?s=<session>` because a plain link cannot set headers. Sessions end when the
   app stops sharing or after 12 hours.

## Receiving on the phone (downloads)

- `GET /api/files` → `{"deviceName":"…","files":[{"id":"…","name":"…","size":N}]}`
- `GET /d/<id>/<name>?s=<session>` streams the file from disk with
  `Content-Disposition: attachment`, `Content-Length`, `Accept-Ranges: bytes`,
  and correct `Range` handling (`206` with `Content-Range`, `416` when out of
  range), so Safari saves straight to disk and can resume.

## Sending from the phone (uploads, resumable)

- `POST /api/upload {"name","size","lastModified"}` → `{"id","received","pieceSize","parallel"}`.
  Each call (a resume included) starts a new attempt: pieces still waiting from
  an earlier attempt give up with `409`.
  The upload id depends only on name, size and lastModified, so reopening the
  page resumes. `507` with a message when there is not enough space
  (size + max(512 MiB, 2% of the volume)); the file is preallocated on accept.
- `PUT /api/upload/<id>?offset=<n>` with an 8 to 32 MiB body and
  `X-Chunk-CRC32C: <decimal>`. The server checks the CRC, writes at the offset,
  flushes to disk, then records the new `received`. The page may send up to
  `parallel` pieces (3) at once, each on its own connection. Pieces are written
  in order: a piece whose `offset` is ahead of `received` (by at most 8 pieces)
  waits up to 120 s for the ones before it. `409 {"received":n}` if `offset` is
  behind `received`, too far ahead, or the wait ran out; `422` if the CRC does
  not match (the page sends the piece again).
- `POST /api/speed` with up to 32 MiB of any bytes: read and thrown away, for the
  page's Check speed button. → `{"ok":true,"received":n}`. Needs the session.
- `GET /icon.png` (also `/apple-touch-icon.png`, `/favicon.ico`): WaveLink's
  icon, for the browser tab and the iPhone home screen. No session needed.
- `GET /api/upload/<id>` → `{"received":n}`.
- `POST /api/upload/<id>/finish {"sha256":"…"}`: the server compares the SHA-256
  of the whole file; on a match it renames the part file to its final name
  (atomic) and answers `{"ok":true}`; otherwise `{"ok":false}` and the part file
  is deleted.
- The page hashes with pure JavaScript (no `crypto.subtle` on plain HTTP) and
  keeps the screen awake with a tiny silent looping video (no Wake Lock API on
  plain HTTP). It asks the user to keep the screen on and turn off Auto-Lock.

## Limits

- iPhone to iPhone is not possible: an iPhone cannot serve this page.
- Folders are not supported, only files.

## Address in the QR code

Each app puts one address in the QR code, chosen the same way on Mac, Windows and Android:

1. A private IPv4 address (10/8, 172.16/12, 192.168/16) on a Wi-Fi, Ethernet or hotspot interface. Virtual,
   VPN and mobile-data interfaces are skipped. On Windows the default-route address is tried first.
2. Otherwise a global IPv6 address, then a unique-local one, written in brackets (`http://[2401:…]:52345/`).

Step 2 is for an iPhone's own Personal Hotspot on iOS 18 and later. There every client gets the same IPv4
address (192.0.0.2), which the iPhone cannot reach, and Apple says to use IPv6 between devices. So the servers
listen on IPv6 as well as IPv4: Mac with one dual-stack socket, Windows with a second listener on `[::]`,
Android's `ServerSocket` already listens on both.

When this device is itself the hotspot (an Android phone or a Windows PC sharing its connection), its hotspot
interface is a private IPv4 network and step 1 picks it.
