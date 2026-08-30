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
Run the following commands in terminal:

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
Replace `YOUR_USERNAME` and `Wavelink` with your GitHub details:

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
