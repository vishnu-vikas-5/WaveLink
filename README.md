# Wavelink ⚡

> **Ultra-Fast Local P2P File Transfer Between macOS & Android**

Wavelink is a high-performance, zero-cloud peer-to-peer (P2P) file transfer application built natively for **macOS** and **Android**. It enables instant, uncompressed file sharing directly over your local Wi-Fi network at speeds up to **100 MB/s**, without third-party servers, accounts, or file size limits.

---

## 🚀 Key Features

- **⚡ 100 MB/s Local Network Speeds**: Direct device-to-device TCP socket transport over Wi-Fi.
- **🔍 Automatic Device Discovery**: Powered by mDNS & Bonjour (`_vtransfer._tcp`) for instant scanning.
- **🖱️ macOS Finder Right-Click Integration**: Right-click any file in Finder → **"Send with Wavelink"** to dispatch directly to nearby mobile devices.
- **🔔 Native OS System Notifications**: Instant banner alerts, sound chimes, and haptic vibration feedback on completion.
- **🛡️ 100% Private & Secure**: Files stay strictly within your local LAN. Zero cloud storage and zero telemetry.
- **📂 Unlimited File Sizes**: Transfer photos, 4K video footage, or multi-gigabyte archives without compression loss.
- **🎨 Monochrome Aesthetic**: Clean dark charcoal design system.

---

## 📦 Downloads & Releases

| Platform | File | Compatibility | Description |
| :--- | :--- | :--- | :--- |
| **macOS** | [`Wavelink.dmg`](./Wavelink.dmg) | macOS 12.0+ (Universal M1-M4 & Intel) | Native macOS app with Finder menu & menu bar extra. |
| **Android** | [`Wavelink.apk`](./Wavelink.apk) | Android 8.0+ (Oreo or newer) | Native Android APK with foreground transfer service. |

---

## 🏗️ System Architecture

Wavelink is architected for maximum throughput, low latency, and end-to-end data integrity over local area networks (LAN). It consists of an internal modular component architecture and an external binary framing protocol.

### 1. External Network Protocol & Framing

Communication occurs over a direct TCP socket connection on port **52341**. All network frames utilize a deterministic **8-byte binary header**:

```text
+-------------------+--------------------+-----------------------+-------------------------+
| Magic (4 bytes)   | Version (1 byte)   | Message Type (1 byte) | Payload Length (2 bytes)|
| 0x41455448 ("AETH")| 0x01               | 0x01..0x06            | 0x0000..0xFFFF          |
+-------------------+--------------------+-----------------------+-------------------------+
|                                    Payload (Variable Length)                             |
+------------------------------------------------------------------------------------------+
```

#### Protocol Message Types
1. **`TRANSFER_REQ` (`0x01`)**: Sender initiates transfer request (`transferId`, `totalFiles`, `totalSizeBytes`).
2. **`TRANSFER_RESP` (`0x02`)**: Receiver accepts/declines (`transferId`, `accepted: true`).
3. **`FILE_META` (`0x03`)**: File metadata (`transferId`, `fileId`, `name`, `totalSizeBytes`, `chunkSize`, `totalChunks`).
4. **`FILE_CHUNK` (`0x04`)**: Raw binary payload (64 KB chunks).
5. **`TRANSFER_DONE` (`0x05`)**: Sender flags completion of stream.
6. **`TRANSFER_DONE_ACK` (`0x06`)**: Receiver confirms disk write completion & buffer flush.

---

### 2. End-to-End Transfer Flow Diagram

```mermaid
sequenceDiagram
    autonumber
    participant Sender as Sender (Android / Mac)
    participant Receiver as Receiver (Mac / Android)

    Note over Sender,Receiver: 1. Discovery Phase (mDNS / Bonjour)
    Receiver->>Sender: Advertise _vtransfer._tcp service (Port 52341)
    Sender->>Receiver: Discover nearby peer & resolve Local IP

    Note over Sender,Receiver: 2. Request & Handshake Phase
    Sender->>Receiver: TCP Connect (Port 52341)
    Sender->>Receiver: TRANSFER_REQ (totalFiles, totalSizeBytes)
    Receiver->>Sender: TRANSFER_RESP (accepted: true)

    Note over Sender,Receiver: 3. Streaming Chunks Phase
    Sender->>Receiver: FILE_META (name, size, totalChunks)
    loop For each 64KB chunk
        Sender->>Receiver: FILE_CHUNK (raw binary bytes)
        Receiver->>Receiver: Append chunk & update progress
    end
    Sender->>Receiver: TRANSFER_DONE

    Note over Sender,Receiver: 4. Verification & Completion Phase
    Receiver->>Receiver: Close FileHandle & Flush Disk Buffers
    Receiver->>Sender: TRANSFER_DONE_ACK
    Receiver->>Receiver: Trigger Native OS Banner Alert & Reveal File
    Sender->>Receiver: Close TCP Socket (SO_LINGER queue protection)
```

---

### 3. Internal Component Architecture

```text
                                WAVELINK SYSTEM ARCHITECTURE
                                
       macOS Client / Server                            Android Client / Server
 +-------------------------------+                +-------------------------------+
 |  WavelinkApp (SwiftUI / App)  |                |   MainActivity / Compose UI   |
 +---------------+---------------+                +---------------+---------------+
                 |                                                |
                 v                                                v
 +---------------+---------------+                +---------------+---------------+
 |  AppState / TransferManager   |                |  AppViewModel / TransferMgr   |
 +---------------+---------------+                +---------------+---------------+
                 |                                                |
        +--------+--------+                              +--------+--------+
        |                 |                              |                 |
        v                 v                              v                 v
 +--------------+  +--------------+               +--------------+  +--------------+
 | NWBrowser /  |  | NWListener / |               | NSD Manager /|  | ServerSocket |
 | NWConnection |  | Server Engine|               | Client Engine|  | Engine       |
 +--------------+  +--------------+               +--------------+  +--------------+
        |                 |                              |                 |
        +--------+--------+                              +--------+--------+
                 |                                                |
                 +================== Wi-Fi LAN ===================+
                              Direct TCP Socket (Port 52341)
```

#### macOS Internal Architecture (Swift / Network.framework)
- **`WavelinkApp.swift`**: App entry point, menu bar extra, `AppDelegate` for Finder Services (`NSServices` & `application(_:openFiles:)`), and `UNUserNotificationCenterDelegate`.
- **`AppState.swift`**: `@MainActor` state store managing discovered peers, staged files, active progress, and persistent history.
- **`BonjourDiscoveryManager.swift`**: Uses `NWBrowser` to discover `_vtransfer._tcp` services, implementing IP deduplication and serial subnet probing.
- **`MacTransferServer.swift`**: TCP socket listener utilizing continuous stream buffering (`readStream` / `processBuffer`) and per-connection session isolation (`activeDownloads[ObjectIdentifier(connection)]`).
- **`MacTransferClient.swift`**: TCP client handling binary frame encoding, chunk pacing, and acknowledgment callbacks.

#### Android Internal Architecture (Kotlin / Jetpack Compose / Coroutines)
- **`MainActivity.kt`**: Jetpack Compose UI container and runtime permission handling (`POST_NOTIFICATIONS`).
- **`AppViewModel.kt`**: State holder for nearby devices, transfer progress, and persistent session storage.
- **`AndroidNsdManager.kt` & `AndroidUdpBeacon.kt`**: Network Service Discovery & UDP broadcast beaconing for instant mobile-to-desktop discovery.
- **`TransferForegroundService.kt`**: Android foreground service preventing OS task killing during transfers, managing heads-up alerts, sound chimes, and haptics.
- **`AndroidTransferClient.kt` & `AndroidTransferManager.kt`**: Client socket engine featuring `SO_LINGER` (15s kernel packet protection) and bidirectional `receiveFrame` handshake.

---

## 🛠️ Building from Source

### Prerequisites
- **macOS**: Xcode Command Line Tools (`swift build`) & macOS 12.0+
- **Android**: JDK 17 & Android SDK (`./gradlew assembleDebug`)

### 1. macOS Application
```bash
cd macOS
swift build
```
To bundle into `.app` and generate `.dmg`:
```bash
mkdir -p Wavelink.app/Contents/MacOS Wavelink.app/Contents/Resources
cp macOS/.build/debug/Wavelink Wavelink.app/Contents/MacOS/Wavelink
cp macOS/Info.plist Wavelink.app/Contents/Info.plist
cp macOS/Resources/AppIcon.icns Wavelink.app/Contents/Resources/AppIcon.icns
chmod +x Wavelink.app/Contents/MacOS/Wavelink
codesign --force --deep --sign - Wavelink.app
hdiutil create -volname "Wavelink" -srcfolder Wavelink.app -ov -format UDZO Wavelink.dmg
```

### 2. Android Application
```bash
cd Android
./gradlew assembleDebug
```
The output APK will be placed in `Android/app/build/outputs/apk/debug/app-debug.apk`.

### 3. Web Landing Page
```bash
cd web
python3 -m http.server 8080
```
Open `http://localhost:8080/landing.html` in your browser.

---

## 📤 How to Push to GitHub & Create a Release

### Step 1: Initialize Git and Commit Code
```bash
cd /Users/vishnuvikas/Downloads/transfer-app

# 1. Initialize git repo
git init

# 2. Add files to git tracking
git add .

# 3. Create initial commit
git commit -m "Initial commit: Wavelink macOS, Android & Web P2P app"
```

### Step 2: Link Remote Repository & Push
Replace `YOUR_USERNAME` with your GitHub username:

```bash
# 4. Set main branch
git branch -M main

# 5. Add remote GitHub URL
git remote add origin https://github.com/YOUR_USERNAME/Wavelink.git

# 6. Push code to GitHub
git push -u origin main
```

### Step 3: Create GitHub Release with `.dmg` and `.apk`
1. Go to your repository on GitHub: `https://github.com/YOUR_USERNAME/Wavelink`
2. Click **Releases** → **Draft a new release**.
3. Set Tag version: `v1.0.0`
4. Set Release title: `Wavelink v1.0.0 Official Release`
5. Drag & drop the following files into the **Attach binaries** box:
   - `Wavelink.dmg` (macOS Installer)
   - `Wavelink.apk` (Android Package)
6. Click **Publish release**!

---

## 📜 License

MIT License © 2026 Wavelink. Direct Local P2P File Transfer.
