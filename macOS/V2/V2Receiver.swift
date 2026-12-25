import Foundation
import Network

public protocol V2ReceiverHooks: AnyObject {
    func currentPin() -> String
    /// Blocking: show the code, return true if the user says it matches the other screen.
    func confirmPairing(peerName: String, code: String) -> Bool
    /// Blocking: accept this transfer?
    func acceptOffer(peerName: String, files: Int, totalBytes: UInt64) -> Bool
    func onProgress(transferId: String, received: UInt64, total: UInt64)
    func onFileSaved(transferId: String, url: URL)
    func onProblem(transferId: String, message: String)
    func onBusy(_ busy: Bool)
    /// Polled while receiving; return true to stop. The sender is told (CANCEL) and the partial files are deleted.
    func shouldCancel(transferId: String) -> Bool
}

public extension V2ReceiverHooks {
    func shouldCancel(transferId: String) -> Bool { false }
}

/// v2 receiver on port 52343 (protocol-v2.md). One worker thread per connection.
public final class V2Receiver {
    public static let port: UInt16 = 52343
    static let ackInterval: UInt64 = 16 * 1024 * 1024

    let dir: URL
    let me: [String: Any]
    let identity: V2Identity
    let trust: V2TrustStore
    weak var hooks: V2ReceiverHooks?
    private var listener: NWListener?

    public init(dir: URL, me: [String: Any], identity: V2Identity, trust: V2TrustStore, hooks: V2ReceiverHooks) {
        self.dir = dir; self.me = me; self.identity = identity; self.trust = trust; self.hooks = hooks
    }

    public func start() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let l = try NWListener(using: V2TLS.parameters(identity: identity), on: NWEndpoint.Port(rawValue: V2Receiver.port)!)
        l.newConnectionHandler = { [weak self] nw in
            guard let self = self else { nw.cancel(); return }
            Thread.detachNewThread {
                let c = V2Conn(connection: nw, peerCert: nil)
                do {
                    try c.startAndWait(timeout: 10)
                    try self.handle(c)
                } catch {}
                c.close()
            }
        }
        l.start(queue: DispatchQueue(label: "wavelink.v2.listener"))
        listener = l
    }

    public func stop() { listener?.cancel(); listener = nil }

    private func handle(_ c: V2Conn) throws {
        let h = try c.recv(timeout: 10)
        guard h.type == V2Wire.hello else { throw V2Error.protocolError("expected HELLO") }
        let hello = try jsonObject(h.payload)
        let peerId = hello["deviceId"] as? String ?? ""
        let peerName = hello["deviceName"] as? String ?? "Device"
        let fp = c.peerFingerprintHex
        let state = trust.check(deviceId: peerId, fingerprint: fp)
        if state == .identityChanged {
            c.error("identity_changed", "this device's identity changed since pairing")
            hooks?.onProblem(transferId: "", message: "A device you paired with now has a different identity. It was refused. Remove it from trusted devices and pair again if this is expected.")
            return
        }
        var mine = me
        mine["paired"] = state == .trusted
        try c.sendJSON(V2Wire.hello, mine)
        var trusted = state == .trusted
        var attempts = 0
        while true {
            let f = try c.recv(timeout: 120)
            switch f.type {
            case V2Wire.pairReq:
                attempts += 1
                let pin = (try jsonObject(f.payload)["pin"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard let hooks = hooks, constantTimeEqual(pin, hooks.currentPin()) else {
                    try c.sendJSON(V2Wire.pairResp, ["accepted": false, "reason": "bad_pin"])
                    if attempts >= 3 { return }
                    continue
                }
                let code = V2SAS.code(identity.fingerprint, c.peerFingerprint)
                if hooks.confirmPairing(peerName: peerName, code: code) {
                    trust.add(.init(deviceId: peerId, deviceName: peerName, fingerprint: fp))
                    trusted = true
                    try c.sendJSON(V2Wire.pairResp, ["accepted": true])
                } else {
                    try c.sendJSON(V2Wire.pairResp, ["accepted": false, "reason": "not_confirmed"])
                    return
                }
            case V2Wire.offer:
                guard trusted else { try c.sendJSON(V2Wire.offerResp, ["transferId": "", "accepted": false, "reason": "not_paired"]); return }
                try runTransfer(c, peerName: peerName, fp: fp, offer: try jsonObject(f.payload))
                return
            case V2Wire.ping: try c.send(V2Wire.pong)
            case V2Wire.join: c.error("unsupported", "parallel connections are not enabled on this device"); return
            default: c.error("protocol", "unexpected message"); return
            }
        }
    }

    private func runTransfer(_ c: V2Conn, peerName: String, fp: String, offer: [String: Any]) throws {
        let tid = offer["transferId"] as? String ?? ""
        let cs = UInt32(int(offer["chunkSize"]))
        let files = (offer["files"] as? [[String: Any]]) ?? []
        let total = u64(offer["totalSize"])
        let tidOK = tid.count == 32 && tid.allSatisfy { $0.isHexDigit }
        guard (1 << 20 ... 4 << 20).contains(cs), cs.nonzeroBitCount == 1, tidOK, !files.isEmpty else { c.error("protocol", "bad offer"); return }
        guard hooks?.acceptOffer(peerName: peerName, files: files.count, totalBytes: total) == true else {
            try c.sendJSON(V2Wire.offerResp, ["transferId": tid, "accepted": false, "reason": "declined"]); return
        }
        func meta(_ f: [String: Any]) -> (Int, String, UInt64, Int64) {
            (int(f["index"]), f["name"] as? String ?? "file", u64(f["size"]), (f["modified"] as? NSNumber)?.int64Value ?? 0)
        }
        let remaining = files.reduce(UInt64(0)) { acc, f in
            let (_, n, s, m) = meta(f)
            return acc + V2PartFile.remainingIfOpened(dir: dir, tid: tid, peer: fp, name: n, size: s, modified: m, chunk: cs)
        }
        let needed = remaining + V2Space.margin(dir)
        let free = V2Space.free(dir)
        if free < needed {
            try c.sendJSON(V2Wire.offerResp, ["transferId": tid, "accepted": false, "reason": "no_space", "neededBytes": needed, "freeBytes": free])
            hooks?.onProblem(transferId: tid, message: V2Error.noSpace(needed: needed, free: free).localizedDescription)
            return
        }
        var parts: [V2PartFile?] = []
        var indexOf: [Int: Int] = [:]
        do {
            for f in files {
                let (i, n, s, m) = meta(f)
                indexOf[i] = parts.count
                parts.append(try V2PartFile.open(dir: dir, tid: tid, peer: fp, name: n, size: s, modified: m, chunk: cs))
            }
        } catch V2Error.noSpace {
            parts.compactMap { $0 }.forEach { $0.resumed ? $0.closeFile() : $0.discard() }
            let f2 = V2Space.free(dir)
            try c.sendJSON(V2Wire.offerResp, ["transferId": tid, "accepted": false, "reason": "no_space", "neededBytes": needed, "freeBytes": f2])
            hooks?.onProblem(transferId: tid, message: V2Error.noSpace(needed: needed, free: f2).localizedDescription)
            return
        }
        let missing: [[String: Any]] = files.enumerated().map { (k, f) in ["index": meta(f).0, "missing": parts[k]!.map.missing] }
        try c.sendJSON(V2Wire.offerResp, ["transferId": tid, "accepted": true, "files": missing])

        hooks?.onBusy(true)
        defer {
            for p in parts.compactMap({ $0 }) { try? p.flush(); p.closeFile() }
            hooks?.onBusy(false)
        }
        do {
            try receiveLoop(c, tid: tid, total: total, parts: &parts, indexOf: indexOf)
        } catch V2Error.noSpace {
            let msg = "The receiving device ran out of space during the transfer. Free up space and send again; it will continue where it stopped."
            hooks?.onProblem(transferId: tid, message: msg)
            c.error("no_space", msg)
        } catch {
            // Connection dropped: progress is on disk; the sender resumes.
        }
    }

    private func receiveLoop(_ c: V2Conn, tid: String, total: UInt64, parts: inout [V2PartFile?], indexOf: [Int: Int]) throws {
        var sinceFlush = [UInt64](repeating: 0, count: parts.count)
        var connBytes: UInt64 = 0, unflushed: UInt64 = 0, now: UInt64 = 0
        let base = parts.compactMap { $0 }.reduce(UInt64(0)) { $0 + $1.map.doneBytes }
        var lastProgress = Date.distantPast
        while true {
            let f = try c.recv(timeout: 120)
            switch f.type {
            case V2Wire.data:
                if hooks?.shouldCancel(transferId: tid) == true {
                    try? c.sendJSON(V2Wire.cancel, ["transferId": tid, "reason": "cancelled"])
                    for k in parts.indices { parts[k]?.discard(); parts[k] = nil }
                    // Keep reading until the sender hangs up, so it reads CANCEL before we close.
                    let until = Date().addingTimeInterval(5)
                    while Date() < until, (try? c.recv(timeout: until.timeIntervalSinceNow)) != nil {}
                    throw V2Error.cancelled
                }
                let (file, offset, crc) = try V2Wire.decodeDataHeader(f.payload)
                guard let i = indexOf[Int(file)] else { throw V2Error.protocolError("unknown file") }
                guard let part = parts[i] else { continue }
                let len = UInt64(f.payload.count - V2Wire.dataHeaderLen)
                if CRC32C.compute(f.payload.subdata(in: V2Wire.dataHeaderLen..<f.payload.count)) != crc {
                    try c.sendJSON(V2Wire.nack, ["file": file, "offset": offset, "length": len, "reason": "crc"])
                    continue
                }
                try part.writeChunk(offset: offset, payload: f.payload, crc: crc)
                try part.advanceHash()
                sinceFlush[i] += len; unflushed += len; now += len
                if sinceFlush[i] >= V2Receiver.ackInterval {
                    try part.flush()
                    sinceFlush[i] = 0; connBytes += unflushed; unflushed = 0
                    try c.sendJSON(V2Wire.ack, ["file": file, "durable": part.map.doneBytes, "conn": connBytes])
                }
                if Date().timeIntervalSince(lastProgress) > 0.25 {
                    lastProgress = Date()
                    hooks?.onProgress(transferId: tid, received: base + now, total: total)
                }
            case V2Wire.fileEnd:
                let o = try jsonObject(f.payload)
                let file = int(o["file"])
                guard let i = indexOf[file] else { throw V2Error.protocolError("unknown file") }
                guard let part = parts[i] else { try c.sendJSON(V2Wire.fileResult, ["file": file, "ok": true]); continue }
                try part.flush()
                sinceFlush[i] = 0; connBytes += unflushed; unflushed = 0
                try c.sendJSON(V2Wire.ack, ["file": file, "durable": part.map.doneBytes, "conn": connBytes])
                if !part.map.complete {
                    try c.sendJSON(V2Wire.fileResult, ["file": file, "ok": false, "missing": part.map.missing]); continue
                }
                if try part.hashHex(tick: { try c.send(V2Wire.ping) }).caseInsensitiveCompare(o["sha256"] as? String ?? "") == .orderedSame {
                    let url = try part.finish()
                    parts[i] = nil
                    hooks?.onFileSaved(transferId: tid, url: url)
                    try c.sendJSON(V2Wire.fileResult, ["file": file, "ok": true])
                } else if try part.recheckCRCs().isEmpty {
                    part.discard(); parts[i] = nil
                    hooks?.onProblem(transferId: tid, message: "The file changed on the other device while it was being sent. Send it again.")
                    try c.sendJSON(V2Wire.fileResult, ["file": file, "ok": false, "reason": "source_changed"])
                } else {
                    try c.sendJSON(V2Wire.fileResult, ["file": file, "ok": false, "missing": part.map.missing])
                }
            case V2Wire.done: hooks?.onProgress(transferId: tid, received: total, total: total); return
            case V2Wire.cancel:
                // The sender stopped on purpose: delete what arrived, so nothing half-done is left.
                for k in parts.indices { parts[k]?.discard(); parts[k] = nil }
                hooks?.onProblem(transferId: tid, message: "The other device cancelled the transfer.")
                return
            case V2Wire.error: return
            case V2Wire.ping: try c.send(V2Wire.pong)
            case V2Wire.pong: break
            default: c.error("protocol", "unexpected message"); return
            }
        }
    }
}

func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
}
