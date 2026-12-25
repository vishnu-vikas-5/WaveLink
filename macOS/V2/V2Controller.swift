import Foundation
import AppKit
import IOKit.pwr_mgt
import Darwin

/// Mac glue for protocol v2: identity, trust, receiver on 52343, sender with v1 fallback,
/// pairing prompts, and a power assertion so the Mac stays awake during transfers.
@MainActor
public final class V2Controller: ObservableObject {
    public static let shared = V2Controller()
    nonisolated public static let v2Port: UInt16 = 52343

    @Published public private(set) var pin: String = V2Controller.newPin()
    @Published public private(set) var trusted: [V2TrustStore.Device] = []
    @Published public var notice: String? = nil
    @Published public private(set) var ready = false

    /// State used from worker threads lives here, outside the main actor.
    final class Core {
        let trust: V2TrustStore
        var identity: V2Identity?
        var me: [String: Any] = [:]
        init(trust: V2TrustStore) { self.trust = trust }
    }
    nonisolated let core: Core
    private var receiver: V2Receiver?
    private let hooks = Hooks()
    private var assertion: IOPMAssertionID = 0
    private var busyCount = 0

    let deviceId: String
    let deviceName: String

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Wavelink/v2", isDirectory: true)
        core = Core(trust: V2TrustStore(url: support.appendingPathComponent("trusted.json")))
        let idFile = support.appendingPathComponent("device-id")
        if let s = try? String(contentsOf: idFile).trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            deviceId = s
        } else {
            deviceId = V2Sender.newTransferId()
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try? deviceId.write(to: idFile, atomically: true, encoding: .utf8)
        }
        deviceName = Host.current().localizedName ?? "Mac"
        trusted = core.trust.all
        core.me = me
    }

    static func newPin() -> String {
        var b = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &b)
        let n = (UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])) % 1_000_000
        return String(format: "%06u", n)
    }

    public func newPairingPin() { pin = V2Controller.newPin(); hooks.pin = pin }

    var me: [String: Any] {
        ["deviceId": deviceId, "deviceName": deviceName, "deviceType": "mac", "protocolVersion": 2,
         "capabilities": ["resume"], "maxChunk": 4 << 20, "maxConnections": 1]
    }

    var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!.appendingPathComponent("Wavelink", isDirectory: true)
    }

    public func start() {
        guard receiver == nil else { return }
        hooks.pin = pin
        hooks.controller = self
        do {
            let id = try V2Identity.loadOrCreate(deviceName: deviceName)
            core.identity = id
            let r = V2Receiver(dir: downloads, me: me, identity: id, trust: core.trust, hooks: hooks)
            try r.start()
            receiver = r
            ready = true
        } catch {
            notice = "WaveLink could not start its secure receiver, so this Mac can only use the older, unencrypted mode."
        }
    }

    // MARK: - Browser page (iPhone or any browser), port 52345, plain HTTP

    @Published public private(set) var webShared: [String] = []
    private var web: V2WebServer?
    private let webHooks = WebHooks()

    final class WebHooks: V2WebHooks {
        weak var controller: V2Controller?
        func approveBrowser(_ what: String) -> Bool {
            V2Controller.ask(title: "Let a browser connect?",
                             text: "A \(what) scanned your WaveLink code and wants to see the files you shared and send files to this Mac. Only allow it if that is you or someone you trust.",
                             yes: "Allow", no: "Don't Allow")
        }
        func onUploadProgress(name: String, received: UInt64, total: UInt64) {
            Task { @MainActor in
                self.controller?.webUploadActivity()
                MacTransferManager.shared.serverDidProgressTransfer(transferId: "web-\(name)", fileName: name, bytesTransferred: Int64(received), totalBytes: Int64(total), speed: 0)
            }
        }
        func onUploadSaved(_ url: URL) {
            Task { @MainActor in
                self.controller?.webUploadActivity(ended: true)
                MacTransferManager.shared.serverDidCompleteTransfer(transferId: "web-\(url.lastPathComponent)", fileName: url.lastPathComponent, filePath: url.path, totalBytes: 0)
            }
        }
        func onProblem(_ message: String) { Task { @MainActor in self.controller?.notice = message } }
    }

    private func startWeb() -> V2WebServer? {
        if let w = web { return w }
        webHooks.controller = self
        let w = V2WebServer(deviceName: deviceName, dir: downloads, hooks: webHooks)
        do {
            try w.start()
            web = w
            return w
        } catch {
            notice = "WaveLink could not start the browser page. Another app may be using port \(V2WebServer.port)."
            return nil
        }
    }

    /// A new one-time link for the QR code (10 minutes, one browser), or nil if the page could not start.
    public func newBrowserLink() -> String? {
        guard let ip = LocalIPAddress.browserHost(), let w = startWeb() else {
            if LocalIPAddress.browserHost() == nil { notice = "This Mac is not on a Wi-Fi or local network." }
            return nil
        }
        return w.newToken(lanIP: ip)
    }

    /// Stops an iPhone (browser) upload from the Mac; the page is told on its next request.
    public func cancelWebUpload(name: String) {
        guard let w = web else { return }
        DispatchQueue.global(qos: .userInitiated).async { w.cancelUpload(named: name) }
        webUploadActivity(ended: true)
    }

    public func shareWithBrowser(_ urls: [URL]) {
        guard let w = startWeb() else { return }
        w.share(urls)
        webShared = w.shared.map(\.name)
    }

    public func stopBrowserSharing() {
        web?.stopSharing()
        webShared = []
    }

    public func forget(_ d: V2TrustStore.Device) { core.trust.remove(fingerprint: d.fingerprint); trusted = core.trust.all }
    func refreshTrusted() { trusted = core.trust.all }

    func setBusy(_ on: Bool) {
        busyCount = max(0, busyCount + (on ? 1 : -1))
        if on && busyCount == 1 {
            IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn), "WaveLink transfer" as CFString, &assertion)
            // Also keep macOS from slowing WaveLink down (App Nap) while it is in the background.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "WaveLink transfer")
        } else if !on && busyCount == 0 {
            if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
            if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        }
    }
    private var activity: NSObjectProtocol?

    /// Browser uploads had no keep-awake at all, so a long iPhone upload could be slowed by App Nap
    /// or stopped by sleep. Each piece keeps the Mac awake for two more minutes.
    private var webBusy = false
    private var webIdle: DispatchWorkItem?
    func webUploadActivity(ended: Bool = false) {
        webIdle?.cancel()
        if ended {
            if webBusy { webBusy = false; setBusy(false) }
            return
        }
        if !webBusy { webBusy = true; setBusy(true) }
        let item = DispatchWorkItem { [weak self] in self?.webUploadActivity(ended: true) }
        webIdle = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: item)
    }

    /// Asks the user on the main thread; safe to call from worker threads.
    nonisolated static func ask(title: String, text: String, yes: String, no: String) -> Bool {
        var result = false
        DispatchQueue.main.sync { MainActor.assumeIsolated {
            let a = NSAlert()
            a.messageText = title
            a.informativeText = text
            a.addButton(withTitle: yes)
            a.addButton(withTitle: no)
            NSApp.activate(ignoringOtherApps: true)
            result = a.runModal() == .alertFirstButtonReturn
        } }
        return result
    }

    nonisolated static func askPin(peer: String) -> String? {
        var result: String?
        DispatchQueue.main.sync { MainActor.assumeIsolated {
            let a = NSAlert()
            a.messageText = "Pair with \(peer)"
            a.informativeText = "Open WaveLink on \(peer), choose \"Pair a device\", and type the 6-digit PIN it shows."
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
            field.placeholderString = "123456"
            a.accessoryView = field
            a.addButton(withTitle: "Pair")
            a.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if a.runModal() == .alertFirstButtonReturn {
                result = field.stringValue.filter(\.isNumber)
            }
        } }
        return result
    }

    final class Hooks: V2ReceiverHooks, V2SenderHooks {
        var pin = ""
        weak var controller: V2Controller?
        var onProgressUI: ((String, UInt64, UInt64) -> Void)?

        func currentPin() -> String { pin }
        func confirmPairing(peerName: String, code: String) -> Bool {
            V2Controller.ask(title: "Do the codes match?",
                             text: "Check that \(peerName) shows this same code:\n\n\(V2SAS.display(code))\n\nIf the codes differ, someone else may be on the network.",
                             yes: "Codes match", no: "No")
        }
        func acceptOffer(peerName: String, files: Int, totalBytes: UInt64) -> Bool {
            V2Controller.ask(title: "Receive from \(peerName)?",
                             text: String(format: "%d file(s), %.2f GB. Keep WaveLink open until it finishes.", files, Double(totalBytes) / 1e9),
                             yes: "Accept", no: "Decline")
        }
        func onProgress(transferId: String, received: UInt64, total: UInt64) {
            Task { @MainActor in
                MacTransferManager.shared.serverDidProgressTransfer(transferId: transferId, fileName: "Incoming transfer", bytesTransferred: Int64(received), totalBytes: Int64(total), speed: 0)
            }
        }
        func onFileSaved(transferId: String, url: URL) {
            Task { @MainActor in
                MacTransferManager.shared.serverDidCompleteTransfer(transferId: transferId, fileName: url.lastPathComponent, filePath: url.path, totalBytes: 0)
                NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                self.controller?.refreshTrusted()
            }
        }
        func onProblem(transferId: String, message: String) {
            Task { @MainActor in
                if message == "The other device cancelled the transfer." {
                    MacTransferManager.shared.serverDidCancelTransfer(transferId: transferId, byOther: true)
                } else {
                    MacTransferManager.shared.serverDidEndTransfer(transferId: transferId, message: message)
                }
                self.controller?.notice = message
            }
        }
        func onBusy(_ busy: Bool) { Task { @MainActor in self.controller?.setBusy(busy) } }
        func shouldCancel(transferId: String) -> Bool {
            guard V2Cancels.shared.contains(transferId) else { return false }
            Task { @MainActor in MacTransferManager.shared.serverDidCancelTransfer(transferId: transferId, byOther: false) }
            return true
        }
        func onProgress(durable: UInt64, total: UInt64) {}
    }

    /// Sends `urls` with v2 if the peer speaks it. Returns false if the peer is an old v1 app.
    /// Call from a background thread.
    nonisolated func trySendV2(urls: [URL], host: String, cancelId: String? = nil, progress: @escaping (UInt64, UInt64) -> Void) -> Result<Bool, Error> {
        guard let identity = core.identity else { return .success(false) }
        if WiFiLinkInfo.current().band == "2.4 GHz" {
            Task { @MainActor in
                V2Controller.shared.notice = "This Mac is on 2.4 GHz Wi-Fi, which is usually too slow for big files. Switch to a 5 GHz network if you can."
            }
        }
        let me = core.me
        let trust = core.trust
        guard let port = V1Probe.probe(host: host, me: me) else { return .success(false) }
        let sources: [V2Source]
        do { sources = try urls.map { try V2FileSource(url: $0) } } catch { return .failure(error) }
        let sender = V2Sender(identity: identity, trust: trust, me: me)
        if let cid = cancelId { sender.shouldCancel = { V2Cancels.shared.contains(cid) } }
        let tid = V2Sender.newTransferId()
        final class TxHooks: V2SenderHooks {
            let progress: (UInt64, UInt64) -> Void
            init(_ p: @escaping (UInt64, UInt64) -> Void) { progress = p }
            func confirmPairing(peerName: String, code: String) -> Bool {
                V2Controller.ask(title: "Do the codes match?",
                                 text: "Check that \(peerName) shows this same code:\n\n\(V2SAS.display(code))",
                                 yes: "Codes match", no: "No")
            }
            func onProgress(durable: UInt64, total: UInt64) { progress(durable, total) }
        }
        let tx = TxHooks(progress)
        Task { @MainActor in self.setBusy(true) }
        defer { Task { @MainActor in self.setBusy(false); self.refreshTrusted() } }
        var pin: String? = nil
        var attempt = 0
        while true {
            do {
                try sender.send(host: host, port: port, sources: sources, transferId: tid, pin: pin, hooks: tx)
                return .success(true)
            } catch let need as V2Sender.PinNeeded {
                guard pin == nil, let typed = V2Controller.askPin(peer: need.peerName), typed.count == 6 else {
                    return .failure(V2Error.pairing("Pairing cancelled."))
                }
                pin = typed
            } catch V2Error.closed, V2Error.timeout, V2Error.io {
                // Wi-Fi dropped or the other app restarted: resume with the same transfer ID.
                attempt += 1
                if attempt >= 30 { return .failure(V2Error.io("The connection kept dropping. Send again to continue where it stopped.")) }
                Thread.sleep(forTimeInterval: 2)
            } catch {
                return .failure(error)
            }
        }
    }
}

/// Version negotiation on the v1 port (protocol-v2.md section 2). Returns the v2 port or nil.
enum V1Probe {
    static func probe(host: String, me: [String: Any]) -> UInt16? {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "52341", &hints, &info) == 0, let ai = info else { return nil }
        defer { freeaddrinfo(info) }
        let fd = socket(ai.pointee.ai_family, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setTimeout(fd, ms: 4000)
        guard connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 else { return nil }
        var pending = [UInt8]()
        setTimeout(fd, ms: 300)
        pending += readSome(fd)
        let banner = Array("AETHERLINK_NAME:".utf8)
        if !pending.isEmpty && Array(banner.prefix(min(pending.count, banner.count))) == Array(pending.prefix(banner.count)) {
            while !pending.contains(UInt8(ascii: "\n")) && pending.count < 256 {
                let more = readSome(fd); if more.isEmpty { break }; pending += more
            }
            if let nl = pending.firstIndex(of: UInt8(ascii: "\n")) { pending.removeSubrange(0...nl) }
        }
        var hello = me
        hello["protocolVersion"] = 2
        hello["v2Port"] = Int(V2Controller.v2Port)
        guard let body = try? JSONSerialization.data(withJSONObject: hello) else { return nil }
        var frame: [UInt8] = V2Wire.be32(0x4145_5448) + [1, 0x01, UInt8(body.count >> 8 & 0xff), UInt8(body.count & 0xff)]
        frame += [UInt8](body)
        _ = frame.withUnsafeBytes { send(fd, $0.baseAddress!, frame.count, 0) }
        let deadline = Date().addingTimeInterval(2)
        setTimeout(fd, ms: 200)
        while Date() < deadline {
            if pending.count >= 8 {
                guard V2Wire.readBE32(pending, 0) == 0x4145_5448 else { return nil }
                let len = Int(pending[6]) << 8 | Int(pending[7])
                if pending.count >= 8 + len {
                    guard pending[5] == 0x01, let o = try? JSONSerialization.jsonObject(with: Data(pending[8..<8 + len])) as? [String: Any] else { return nil }
                    if int(o["protocolVersion"]) >= 2, let p = o["v2Port"] as? NSNumber { return p.uint16Value }
                    return nil
                }
            }
            let more = readSome(fd)
            if more.isEmpty && errno != EAGAIN && errno != EWOULDBLOCK { return nil }
            pending += more
        }
        return nil // old Mac apps ignore HELLO
    }

    private static func setTimeout(_ fd: Int32, ms: Int) {
        var tv = timeval(tv_sec: ms / 1000, tv_usec: Int32((ms % 1000) * 1000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func readSome(_ fd: Int32) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress!, 4096, 0) }
        return n > 0 ? Array(buf[0..<n]) : []
    }
}

/// Transfers the user asked to stop, by id. Read from transfer threads, so it is locked.
final class V2Cancels: @unchecked Sendable {
    static let shared = V2Cancels()
    private var ids = Set<String>()
    private let lock = NSLock()
    func add(_ id: String) { lock.lock(); ids.insert(id); lock.unlock() }
    func remove(_ id: String) { lock.lock(); ids.remove(id); lock.unlock() }
    func contains(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(id) }
}
