import Foundation
import CryptoKit

public protocol V2Source {
    var name: String { get }
    var size: UInt64 { get }
    var modified: Int64 { get }
    func read(at offset: UInt64, count: Int) throws -> Data
}

public final class V2FileSource: V2Source {
    public let name: String
    public let size: UInt64
    public let modified: Int64
    private let fd: Int32

    public init(url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { throw V2Error.io("Could not open the file.") }
        var st = stat()
        fstat(fd, &st)
        self.fd = fd
        name = url.lastPathComponent
        size = UInt64(st.st_size)
        modified = Int64(st.st_mtimespec.tv_sec)
        // Large sequential reads: let the OS read ahead.
        _ = fcntl(fd, F_RDAHEAD, 1)
    }

    deinit { close(fd) }

    public func read(at offset: UInt64, count: Int) throws -> Data {
        var d = Data(count: count)
        try d.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            var got = 0
            while got < count {
                let n = pread(fd, raw.baseAddress!.advanced(by: got), count - got, off_t(offset) + off_t(got))
                if n <= 0 { if n < 0 && errno == EINTR { continue }; throw V2Error.io("Could not read the file.") }
                got += n
            }
        }
        return d
    }
}

public protocol V2SenderHooks: AnyObject {
    /// Blocking: show the code; true when the user confirms it matches.
    func confirmPairing(peerName: String, code: String) -> Bool
    func onProgress(durable: UInt64, total: UInt64)
}

/// v2 sender (protocol-v2.md). Blocking: call from a background thread.
public final class V2Sender {
    static let window: UInt64 = 64 * 1024 * 1024
    let identity: V2Identity
    let trust: V2TrustStore
    let me: [String: Any]

    /// Polled while sending; return true to stop. The receiver is told (CANCEL) and deletes the partial files.
    public var shouldCancel: (() -> Bool)?
    private var currentTransferId = ""

    public init(identity: V2Identity, trust: V2TrustStore, me: [String: Any]) {
        self.identity = identity; self.trust = trust; self.me = me
    }

    public static func newTransferId() -> String {
        var b = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &b)
        return V2Wire.hex(Data(b))
    }

    /// Thrown when the receiver needs a PIN first.
    public struct PinNeeded: Error { public let peerName: String }

    public func send(host: String, port: UInt16, sources: [V2Source], transferId: String, chunkSize: UInt32 = 1 << 20,
                     pin: String?, hooks: V2SenderHooks) throws {
        currentTransferId = transferId
        let c = try V2Conn.connect(host: host, port: port, identity: identity)
        defer { c.close() }
        var hello = me; hello["protocolVersion"] = 2
        try c.sendJSON(V2Wire.hello, hello)
        let hf = try c.recv(timeout: 10)
        if hf.type == V2Wire.error { throw refused(hf.payload) }
        guard hf.type == V2Wire.hello else { throw V2Error.protocolError("expected HELLO") }
        let peer = try jsonObject(hf.payload)
        let peerName = peer["deviceName"] as? String ?? "Device"
        let fp = c.peerFingerprintHex
        let view = trust.check(deviceId: peer["deviceId"] as? String ?? "", fingerprint: fp)
        if view == .identityChanged { throw V2Error.pairing("This device's identity changed since you paired. It may be a different device.") }
        if !(view == .trusted && (peer["paired"] as? Bool) == true) {
            guard let pin = pin else { throw PinNeeded(peerName: peerName) }
            try c.sendJSON(V2Wire.pairReq, ["pin": pin])
            let ok = hooks.confirmPairing(peerName: peerName, code: V2SAS.code(identity.fingerprint, c.peerFingerprint))
            let pr = try c.recv(timeout: 120)
            guard pr.type == V2Wire.pairResp, (try jsonObject(pr.payload))["accepted"] as? Bool == true, ok else {
                throw V2Error.pairing("Pairing was not confirmed.")
            }
            trust.add(.init(deviceId: peer["deviceId"] as? String ?? "", deviceName: peerName, fingerprint: fp))
        }
        let files: [[String: Any]] = sources.enumerated().map { ["index": $0.offset, "name": $0.element.name, "size": $0.element.size, "modified": $0.element.modified] }
        let total = sources.reduce(UInt64(0)) { $0 + $1.size }
        try c.sendJSON(V2Wire.offer, ["transferId": transferId, "chunkSize": chunkSize, "files": files, "totalSize": total])
        let rf = try c.recv(timeout: 300)
        if rf.type == V2Wire.error { throw refused(rf.payload) }
        let resp = try jsonObject(rf.payload)
        guard resp["accepted"] as? Bool == true else {
            let reason = resp["reason"] as? String ?? "declined"
            if reason == "no_space" { throw V2Error.noSpace(needed: u64(resp["neededBytes"]), free: u64(resp["freeBytes"])) }
            throw V2Error.refused(code: reason, message: "The other device declined (\(reason)).")
        }
        let missingByIndex = Dictionary(uniqueKeysWithValues: ((resp["files"] as? [[String: Any]]) ?? []).map { (int($0["index"]), ranges($0["missing"])) })

        // Incoming ACK/NACK/FILE_RESULT arrive on a reader thread.
        let events = EventQueue()
        Thread.detachNewThread {
            while true {
                do { events.push(try c.recv(timeout: 600)) } catch { events.push((0xFF, Data())); return }
            }
        }
        var w = WindowState(total: total, files: sources.count)
        for (i, src) in sources.enumerated() {
            try sendFile(c, file: UInt32(i), src: src, cs: chunkSize, missing: missingByIndex[i] ?? [], events: events, w: &w, hooks: hooks)
        }
        try c.sendJSON(V2Wire.done, ["transferId": transferId])
        _ = events.pop(timeout: 5)
    }

    struct WindowState {
        var sent: UInt64 = 0, acked: UInt64 = 0
        let total: UInt64
        var durable: [UInt64]
        init(total: UInt64, files: Int) { self.total = total; durable = [UInt64](repeating: 0, count: files) }
    }

    private func refused(_ p: Data) -> Error {
        let o = (try? jsonObject(p)) ?? [:]
        return V2Error.refused(code: o["code"] as? String ?? "error", message: o["message"] as? String ?? "The other device stopped the transfer.")
    }

    /// Returns a FILE_RESULT if that is what the event was.
    private func handle(_ e: (type: UInt8, payload: Data), file: UInt32, resend: inout [UInt64: UInt64], w: inout WindowState, hooks: V2SenderHooks, c: V2Conn) throws -> [String: Any]? {
        switch e.type {
        case V2Wire.ack:
            let a = try jsonObject(e.payload)
            w.acked = max(w.acked, u64(a["conn"]))
            let fi = int(a["file"])
            if fi < w.durable.count { w.durable[fi] = max(w.durable[fi], u64(a["durable"])) }
            hooks.onProgress(durable: w.durable.reduce(0, +), total: w.total)
        case V2Wire.nack:
            let n = try jsonObject(e.payload)
            if UInt32(int(n["file"])) == file { resend[u64(n["offset"])] = u64(n["length"]) }
            w.acked += u64(n["length"])
        case V2Wire.fileResult: return try jsonObject(e.payload)
        case V2Wire.ping: try c.send(V2Wire.pong)
        case V2Wire.pong: break
        case V2Wire.error: throw refused(e.payload)
        case V2Wire.cancel: throw V2Error.cancelled
        case 0xFF: throw V2Error.closed
        default: throw V2Error.protocolError("unexpected message while sending")
        }
        return nil
    }

    private func sendFile(_ c: V2Conn, file: UInt32, src: V2Source, cs: UInt32, missing: [[UInt64]], events: EventQueue,
                          w: inout WindowState, hooks: V2SenderHooks) throws {
        let full = missing.count == 1 && missing[0] == [0, src.size]
        var resend: [UInt64: UInt64] = [:]
        // Hash: inline while sending the whole file, otherwise a separate full read.
        var hasher = SHA256()
        var hashed: UInt64 = 0
        var backgroundHash: String?
        let hashDone = DispatchSemaphore(value: 0)
        if !full {
            DispatchQueue.global(qos: .utility).async {
                var h = SHA256(); var off: UInt64 = 0
                while off < src.size {
                    let n = Int(min(UInt64(4 << 20), src.size - off))
                    guard let d = try? src.read(at: off, count: n) else { break }
                    h.update(data: d); off += UInt64(n)
                }
                backgroundHash = off == src.size ? V2Wire.hex(Data(h.finalize())) : "error"
                hashDone.signal()
            }
        }
        func sendChunk(_ off: UInt64, _ data: Data) throws {
            if shouldCancel?() == true {
                try? c.sendJSON(V2Wire.cancel, ["transferId": currentTransferId, "reason": "cancelled"])
                // Wait for the receiver to hang up, so closing does not reset the connection before it reads CANCEL.
                let until = Date().addingTimeInterval(5)
                while Date() < until, let e = events.pop(timeout: until.timeIntervalSinceNow), e.type != 0xFF {}
                throw V2Error.cancelled
            }
            try c.send(V2Wire.data, [V2Wire.dataHeader(file: file, offset: off, crc: CRC32C.compute(data)), data])
            w.sent += UInt64(data.count)
        }
        func drainResends() throws {
            for (off, len) in resend.sorted(by: { $0.key < $1.key }) {
                try sendChunk(off, try src.read(at: off, count: Int(len)))
            }
            resend.removeAll()
        }
        for r in missing {
            var off = r[0]
            while off < r[1] {
                let len = Int(min(UInt64(cs), r[1] - off))
                let data = try src.read(at: off, count: len)
                if full && off == hashed { hasher.update(data: data); hashed += UInt64(len) }
                while w.sent - min(w.acked, w.sent) >= V2Sender.window {
                    guard let e = events.pop(timeout: 120) else { throw V2Error.timeout }
                    if try handle(e, file: file, resend: &resend, w: &w, hooks: hooks, c: c) != nil { throw V2Error.protocolError("early FILE_RESULT") }
                }
                while let e = events.pop(timeout: 0) { _ = try handle(e, file: file, resend: &resend, w: &w, hooks: hooks, c: c) }
                try drainResends()
                try sendChunk(off, data)
                off += UInt64(len)
            }
        }
        let sha: String
        if full {
            sha = V2Wire.hex(Data(hasher.finalize()))
        } else {
            while hashDone.wait(timeout: .now() + 5) == .timedOut { try c.send(V2Wire.ping) }
            sha = backgroundHash ?? "error"
            if sha == "error" { throw V2Error.io("Could not read the file.") }
        }
        while true {
            try drainResends()
            try c.sendJSON(V2Wire.fileEnd, ["file": file, "sha256": sha])
            var result: [String: Any]?
            while result == nil {
                guard let e = events.pop(timeout: 600) else { throw V2Error.timeout }
                result = try handle(e, file: file, resend: &resend, w: &w, hooks: hooks, c: c)
            }
            if result!["ok"] as? Bool == true { return }
            if result!["reason"] as? String == "source_changed" { throw V2Error.refused(code: "source_changed", message: "The file changed while it was being sent. Send it again.") }
            for r in ranges(result!["missing"]) {
                var off = r[0]
                while off < r[1] { let len = min(UInt64(cs), r[1] - off); resend[off] = len; off += len }
            }
            if resend.isEmpty { throw V2Error.protocolError("receiver rejected the file") }
        }
    }
}

/// Minimal blocking queue for frames from the reader thread.
final class EventQueue {
    private var items: [(type: UInt8, payload: Data)] = []
    private let cond = NSCondition()
    func push(_ e: (type: UInt8, payload: Data)) { cond.lock(); items.append(e); cond.signal(); cond.unlock() }
    func pop(timeout: TimeInterval) -> (type: UInt8, payload: Data)? {
        cond.lock(); defer { cond.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while items.isEmpty {
            if timeout <= 0 || !cond.wait(until: deadline) { return nil }
        }
        return items.removeFirst()
    }
}
