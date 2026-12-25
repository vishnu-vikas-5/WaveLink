import Foundation
import CryptoKit
import Darwin

/// What the app shows or decides for the browser page. Called from server threads.
protocol V2WebHooks: AnyObject {
    /// Blocking: may this browser connect? `what` is like "iPhone (Safari)".
    func approveBrowser(_ what: String) -> Bool
    func onUploadProgress(name: String, received: UInt64, total: UInt64)
    func onUploadSaved(_ url: URL)
    func onProblem(_ message: String)
}

/// Browser page server on port 52345 (see /protocol/web-page.md). Plain HTTP: the page is NOT
/// encrypted on the Wi-Fi and says so. Same behaviour as the Rust reference (Windows/core/src/web.rs)
/// and the Android server; blocking BSD sockets, one thread per connection.
final class V2WebServer: @unchecked Sendable {
    static let port: UInt16 = 52345
    static let tokenTTL: TimeInterval = 10 * 60
    static let sessionTTL: TimeInterval = 12 * 3600
    static let maxPiece = 32 * 1024 * 1024 + 1024
    static let pieceSize = 16 << 20
    /// The page may send this many pieces at once on separate connections (more streams fill a
    /// Wi-Fi or hotspot link better than one). They are still written in order: a piece that
    /// arrives early waits for the one before it.
    static let parallel = 3
    static let aheadLimit = UInt64((parallel + 1) * 2 * pieceSize)
    static let waitForTurn: TimeInterval = 120

    struct SharedFile { let id: String; let url: URL; let name: String; let size: UInt64 }

    final class Upload {
        let name: String, size: UInt64, part: URL, meta: URL, fd: Int32
        var received: UInt64
        var hasher: SHA256?
        /// Set by the app's Cancel button; a piece still waiting for the lock then stops.
        var cancelled = false
        /// Goes up each time the page (re)starts the upload, so pieces left waiting from a
        /// dropped attempt give up instead of writing.
        var generation: UInt64 = 0
        let lock = NSCondition()
        init(name: String, size: UInt64, received: UInt64, part: URL, meta: URL, fd: Int32, hasher: SHA256?) {
            self.name = name; self.size = size; self.received = received; self.part = part; self.meta = meta; self.fd = fd; self.hasher = hasher
        }
    }

    let deviceName: String
    let dir: URL
    weak var hooks: V2WebHooks?
    private let asset: (String) -> Data?

    private let lock = NSLock()
    private var files: [SharedFile] = []
    private var tokens: [String: Date] = [:]
    private var requests: [String: String] = [:] // "pending" | "denied" | session id
    private var sessions: [String: Date] = [:]
    private var uploads: [String: Upload] = [:]
    /// Uploads stopped from this app's Cancel button, so the page's retries get 410 and stop.
    private var cancelled: [String: Date] = [:]
    private var listenFd: Int32 = -1

    init(deviceName: String, dir: URL, hooks: V2WebHooks?, asset: @escaping (String) -> Data? = V2WebAssets.data) {
        self.deviceName = deviceName; self.dir = dir; self.hooks = hooks; self.asset = asset
    }

    static func randHex() -> String {
        var b = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        return b.map { String(format: "%02x", $0) }.joined()
    }

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    // MARK: - Lifecycle

    /// Starts listening. Returns the port (useful with 0 in tests).
    @discardableResult
    func start(port: UInt16 = V2WebServer.port, bindAll: Bool = true) throws -> UInt16 {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // bindAll: one dual-stack socket (IPv6 with IPv4-mapped addresses), because on iOS 18+ an iPhone
        // reaches a Mac on its Personal Hotspot only over IPv6. Tests bind IPv4 loopback.
        let fd = socket(bindAll ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw V2Error.io("socket failed") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var boundPort: UInt16 = 0
        if bindAll {
            var no: Int32 = 0
            setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            addr.sin6_addr = in6addr_any
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            }
            guard bound == 0, listen(fd, 16) == 0 else { close(fd); throw V2Error.io("port \(port) is in use") }
            var got = sockaddr_in6()
            var len = socklen_t(MemoryLayout<sockaddr_in6>.size)
            _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            boundPort = UInt16(bigEndian: got.sin6_port)
        } else {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0, listen(fd, 16) == 0 else { close(fd); throw V2Error.io("port \(port) is in use") }
            var got = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &got) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
            boundPort = UInt16(bigEndian: got.sin_port)
        }
        locked { listenFd = fd }
        let t = Thread { [weak self] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 {
                    if errno == EINTR { continue }
                    break
                }
                var one: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                var tv = timeval(tv_sec: 60, tv_usec: 0)
                setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                guard let self = self else { close(c); break }
                let ct = Thread { self.connection(c); V2WebServer.gracefulClose(c) }
                ct.start()
            }
        }
        t.start()
        return boundPort
    }

    /// Send FIN, then read until the browser closes (or 2 s pass). Closing with unread input makes
    /// the system send a reset, which can throw away the response the browser has not read yet.
    static func gracefulClose(_ fd: Int32) {
        shutdown(fd, SHUT_WR)
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        var left = 4 * 1024 * 1024
        while left > 0 {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress!, $0.count, 0) }
            if n <= 0 { break }
            left -= n
        }
        close(fd)
    }

    func stop() {
        let fd = locked { () -> Int32 in let f = listenFd; listenFd = -1; return f }
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
    }

    /// A one-time link for the QR code: valid 10 minutes, for one browser.
    func newToken(lanIP: String) -> String {
        let t = V2WebServer.randHex()
        locked {
            let now = Date()
            tokens = tokens.filter { now.timeIntervalSince($0.value) < V2WebServer.tokenTTL }
            tokens[t] = now
        }
        return "http://\(lanIP):\(V2WebServer.port)/?t=\(t)"
    }

    func share(_ urls: [URL]) {
        let add: [SharedFile] = urls.compactMap { u in
            guard let a = try? FileManager.default.attributesOfItem(atPath: u.path),
                  (a[.type] as? FileAttributeType) == .typeRegular,
                  let size = (a[.size] as? NSNumber)?.uint64Value else { return nil }
            return SharedFile(id: String(V2WebServer.randHex().prefix(16)), url: u, name: V2Names.sanitize(u.lastPathComponent), size: size)
        }
        locked { files += add }
    }

    var shared: [SharedFile] { locked { files } }

    /// Stops offering files and signs out every browser.
    /// Cancel button in the app: stop the browser upload with this file name and delete what
    /// arrived. The page is told (410) on its next request and stops.
    @discardableResult
    func cancelUpload(named name: String) -> Bool {
        let found: [(String, Upload)] = locked {
            let hits = uploads.filter { $0.value.name == name }
            for (id, _) in hits { uploads.removeValue(forKey: id); cancelled[id] = Date() }
            return hits.map { ($0.key, $0.value) }
        }
        for (_, u) in found {
            u.lock.withLock {
                u.cancelled = true
                u.lock.broadcast()
                close(u.fd)
                try? FileManager.default.removeItem(at: u.part)
                try? FileManager.default.removeItem(at: u.meta)
            }
        }
        return !found.isEmpty
    }

    private func wasCancelled(_ id: String) -> Bool {
        locked {
            cancelled = cancelled.filter { Date().timeIntervalSince($0.value) < 180 }
            return cancelled[id] != nil
        }
    }

    func stopSharing() { locked { files.removeAll(); tokens.removeAll(); sessions.removeAll(); requests.removeAll() } }

    private func validSession(_ s: String) -> Bool {
        locked {
            let now = Date()
            sessions = sessions.filter { now.timeIntervalSince($0.value) < V2WebServer.sessionTTL }
            return !s.isEmpty && sessions[s] != nil
        }
    }

    // MARK: - HTTP plumbing

    final class Reader {
        let fd: Int32
        private var buf = [UInt8](repeating: 0, count: 256 * 1024)
        private var start = 0, end = 0
        init(_ fd: Int32) { self.fd = fd }

        private func fill() -> Bool {
            if start < end { return true }
            start = 0
            while true {
                let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress!, $0.count, 0) }
                if n > 0 { end = n; return true }
                if n < 0 && errno == EINTR { continue }
                end = 0
                return false
            }
        }

        func readByte() -> UInt8? {
            guard fill() else { return nil }
            let b = buf[start]; start += 1
            return b
        }

        func readExact(_ count: Int) -> Data? {
            var out = Data(capacity: count)
            while out.count < count {
                guard fill() else { return nil }
                let n = min(end - start, count - out.count)
                out.append(contentsOf: buf[start..<(start + n)])
                start += n
            }
            return out
        }

        func drain(_ count: Int) {
            var left = count
            while left > 0 {
                guard fill() else { return }
                let n = min(end - start, left)
                start += n; left -= n
            }
        }
    }

    struct Req {
        let method: String, path: String, query: [String: String], headers: [String: String]
        func h(_ n: String) -> String { headers[n] ?? "" }
    }

    private static func readLine(_ r: Reader, _ limit: inout Int) -> String? {
        var bytes: [UInt8] = []
        while true {
            guard let b = r.readByte() else { return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self) }
            limit -= 1
            if limit < 0 { return nil }
            if b == 0x0A {
                if bytes.last == 0x0D { bytes.removeLast() }
                return String(decoding: bytes, as: UTF8.self)
            }
            bytes.append(b)
        }
    }

    private static func decode(_ s: String) -> String { s.removingPercentEncoding ?? s }

    private static func readRequest(_ r: Reader) -> Req? {
        var limit = 16 * 1024
        guard let line = readLine(r, &limit) else { return nil }
        let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        let target = parts[1]
        var path = target, query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            for kv in target[target.index(after: q)...].split(separator: "&") {
                if let e = kv.firstIndex(of: "=") { query[String(kv[..<e])] = decode(String(kv[kv.index(after: e)...])) }
            }
        }
        var headers: [String: String] = [:]
        while true {
            guard let h = readLine(r, &limit) else { return nil }
            if h.isEmpty { break }
            if let c = h.firstIndex(of: ":") {
                headers[h[..<c].trimmingCharacters(in: .whitespaces).lowercased()] = h[h.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return Req(method: parts[0], path: decode(path), query: query, headers: headers)
    }

    private func connection(_ fd: Int32) {
        let r = Reader(fd)
        // One keep-alive connection can carry hundreds of 16 MiB pieces; drain Foundation's
        // temporary objects after each request instead of only when the connection ends.
        while true {
            let more: Bool = autoreleasepool {
                guard let req = V2WebServer.readRequest(r) else { return false }
                guard route(req, r, fd) else { return false }
                return req.h("connection").lowercased() != "close"
            }
            if !more { return }
        }
    }

    private static func writeAll(_ fd: Int32, _ d: Data) -> Bool {
        d.withUnsafeBytes { raw -> Bool in
            var off = 0
            while off < raw.count {
                let n = send(fd, raw.baseAddress! + off, raw.count - off, 0)
                if n > 0 { off += n } else if n < 0 && errno == EINTR { continue } else { return false }
            }
            return true
        }
    }

    private static func statusText(_ c: Int) -> String {
        switch c {
        case 200: return "OK"; case 206: return "Partial Content"; case 400: return "Bad Request"
        case 401: return "Unauthorized"; case 403: return "Forbidden"; case 404: return "Not Found"
        case 409: return "Conflict"; case 410: return "Gone"; case 416: return "Range Not Satisfiable"; case 422: return "Unprocessable Entity"
        case 507: return "Insufficient Storage"; default: return "Error"
        }
    }

    @discardableResult
    private func respond(_ fd: Int32, _ code: Int, _ type: String, _ body: Data) -> Bool {
        let head = "HTTP/1.1 \(code) \(V2WebServer.statusText(code))\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n" +
            "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n"
        return V2WebServer.writeAll(fd, Data(head.utf8) + body)
    }

    @discardableResult
    private func json(_ fd: Int32, _ code: Int, _ obj: [String: Any]) -> Bool {
        respond(fd, code, "application/json", (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8))
    }

    /// Returns false when the connection should close.
    private func route(_ req: Req, _ r: Reader, _ fd: Int32) -> Bool {
        let len = Int(req.h("content-length")) ?? 0
        let session = req.h("x-wavelink-session").isEmpty ? (req.query["s"] ?? "") : req.h("x-wavelink-session")
        func small() -> [String: Any] {
            guard len > 0, len <= 64 * 1024, let d = r.readExact(len) else { if len > 64 * 1024 { r.drain(len) }; return [:] }
            return ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:]
        }
        let p = req.path
        let m = req.method

        if m == "GET" && (p == "/" || p == "/index.html") {
            return respond(fd, 200, "text/html; charset=utf-8", asset("index.html") ?? Data())
        }
        if m == "GET" && p == "/hash.js" {
            return respond(fd, 200, "text/javascript; charset=utf-8", asset("hash.js") ?? Data())
        }
        if m == "GET" && ["/icon.png", "/apple-touch-icon.png", "/apple-touch-icon-precomposed.png", "/favicon.ico"].contains(p) {
            r.drain(len)
            return respond(fd, 200, "image/png", asset("icon.png") ?? Data())
        }
        if m == "POST" && p == "/api/session" {
            let token = small()["token"] as? String ?? ""
            let ok = locked { () -> Bool in
                guard let at = tokens.removeValue(forKey: token) else { return false }
                return Date().timeIntervalSince(at) < V2WebServer.tokenTTL
            }
            guard ok else {
                return json(fd, 403, ["message": "This QR code has expired or was already used. Show a new one in WaveLink."])
            }
            let id = V2WebServer.randHex()
            locked { requests[id] = "pending" }
            let what = V2WebServer.describeAgent(req.h("user-agent"))
            Thread { [weak self] in
                guard let self = self else { return }
                let allowed = self.hooks?.approveBrowser(what) ?? false
                self.locked {
                    if allowed {
                        let s = V2WebServer.randHex()
                        self.sessions[s] = Date()
                        self.requests[id] = s
                    } else {
                        self.requests[id] = "denied"
                    }
                }
            }.start()
            return json(fd, 200, ["request": id])
        }
        if m == "GET" && p.hasPrefix("/api/session/") {
            let st = locked { requests[String(p.dropFirst("/api/session/".count))] }
            switch st {
            case nil: return json(fd, 200, ["state": "unknown"])
            case "pending"?, "denied"?: return json(fd, 200, ["state": st!])
            default: return json(fd, 200, ["state": "approved", "session": st!])
            }
        }
        guard validSession(session) else {
            r.drain(len)
            return json(fd, 401, ["message": "Not connected. Scan the QR code in WaveLink again."])
        }
        if m == "GET" && p == "/api/files" {
            let list = shared.map { ["id": $0.id, "name": $0.name, "size": $0.size] as [String: Any] }
            return json(fd, 200, ["deviceName": deviceName, "files": list])
        }
        if m == "GET" && p.hasPrefix("/d/") {
            let id = String(p.dropFirst(3).prefix { $0 != "/" })
            guard let f = shared.first(where: { $0.id == id }) else {
                return json(fd, 404, ["message": "That file is no longer shared."])
            }
            return sendFile(fd, f, req.h("range"))
        }
        if m == "POST" && p == "/api/speed" {
            // Speed check from the page: read the body and throw it away. Nothing is saved.
            r.drain(len)
            if len > V2WebServer.maxPiece { return json(fd, 400, ["message": "too large"]) }
            return json(fd, 200, ["ok": true, "received": len])
        }
        if m == "POST" && p == "/api/upload" { return uploadStart(fd, small()) }
        if m == "PUT" && p.hasPrefix("/api/upload/") {
            guard len > 0, len <= V2WebServer.maxPiece else {
                r.drain(len)
                return json(fd, 400, ["message": "piece size must be 1 byte to 32 MiB"])
            }
            guard let body = r.readExact(len) else { return false }
            let offset = req.query["offset"].flatMap { UInt64($0) }
            let crc = UInt32(req.h("x-chunk-crc32c"))
            return uploadPiece(fd, String(p.dropFirst("/api/upload/".count)), offset, crc, body)
        }
        if m == "DELETE" && p.hasPrefix("/api/upload/") {
            // Cancel from the browser: forget the upload and delete what arrived so far.
            r.drain(len)
            let id = String(p.dropFirst("/api/upload/".count))
            if let u = locked({ uploads.removeValue(forKey: id) }) {
                u.lock.withLock {
                    u.cancelled = true
                    u.lock.broadcast()
                    close(u.fd)
                    try? FileManager.default.removeItem(at: u.part)
                    try? FileManager.default.removeItem(at: u.meta)
                }
            }
            return json(fd, 200, ["ok": true])
        }
        if m == "POST" && p.hasPrefix("/api/upload/") && p.hasSuffix("/finish") {
            let id = String(p.dropFirst("/api/upload/".count).dropLast("/finish".count))
            return uploadFinish(fd, id, small()["sha256"] as? String ?? "")
        }
        if m == "GET" && p.hasPrefix("/api/upload/") {
            guard let u = locked({ uploads[String(p.dropFirst("/api/upload/".count))] }) else {
                return json(fd, 404, ["message": "unknown upload"])
            }
            return json(fd, 200, ["received": u.lock.withLock { u.received }])
        }
        r.drain(len)
        return json(fd, 404, ["message": "not found"])
    }

    // MARK: - Downloads

    /// Single `bytes=` range. nil = whole file, (-1,-1) = unsatisfiable.
    static func parseRange(_ h: String, size: UInt64) -> (Int64, Int64)? {
        let t = h.trimmingCharacters(in: .whitespaces)
        guard t.hasPrefix("bytes=") else { return nil }
        let spec = String(t.dropFirst(6))
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return nil }
        let a = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let b = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        let sz = Int64(size)
        if a.isEmpty {
            guard let n = Int64(b) else { return nil }
            if n == 0 || sz == 0 { return (-1, -1) }
            return (sz - min(n, sz), sz - 1)
        }
        guard let s = Int64(a) else { return nil }
        var e = sz - 1
        if !b.isEmpty {
            guard let be = Int64(b) else { return nil }
            e = min(be, sz - 1)
        }
        if s >= sz || s > e { return (-1, -1) }
        return (s, e)
    }

    private func sendFile(_ fd: Int32, _ f: SharedFile, _ range: String) -> Bool {
        let in_ = open(f.url.path, O_RDONLY)
        guard in_ >= 0 else { return json(fd, 404, ["message": "That file is gone."]) }
        defer { close(in_) }
        let size = f.size
        let r = range.isEmpty ? nil : V2WebServer.parseRange(range, size: size)
        if let r = r, r.0 < 0 {
            return V2WebServer.writeAll(fd, Data("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)\r\nContent-Length: 0\r\n\r\n".utf8))
        }
        let (start, end) = r ?? (0, Int64(size) - 1)
        let len = size == 0 ? 0 : end - start + 1
        let safe = f.name.replacingOccurrences(of: "\"", with: "_").replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\r", with: "_").replacingOccurrences(of: "\n", with: "_")
        let enc = f.name.utf8.map { c -> String in
            let ch = Character(UnicodeScalar(c))
            return (ch.isASCII && (ch.isLetter || ch.isNumber || "-._~".contains(ch))) ? String(ch) : String(format: "%%%02X", c)
        }.joined()
        var head = "HTTP/1.1 \(r != nil ? "206 Partial Content" : "200 OK")\r\nContent-Type: application/octet-stream\r\n"
        head += "Content-Disposition: attachment; filename=\"\(safe)\"; filename*=UTF-8''\(enc)\r\n"
        head += "Accept-Ranges: bytes\r\nETag: \"\(String(size, radix: 16))-\(f.id)\"\r\nContent-Length: \(len)\r\nCache-Control: no-store\r\n"
        if r != nil { head += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        head += "\r\n"
        guard V2WebServer.writeAll(fd, Data(head.utf8)) else { return false }
        var buf = [UInt8](repeating: 0, count: 1 << 20)
        var off = start, left = len
        while left > 0 {
            let want = Int(min(left, Int64(buf.count)))
            let n = buf.withUnsafeMutableBytes { pread(in_, $0.baseAddress!, want, off_t(off)) }
            if n <= 0 { return false }
            let ok = buf.withUnsafeBytes { raw -> Bool in
                var sent = 0
                while sent < n {
                    let w = send(fd, raw.baseAddress! + sent, n - sent, 0)
                    if w > 0 { sent += w } else if w < 0 && errno == EINTR { continue } else { return false }
                }
                return true
            }
            if !ok { return false }
            off += Int64(n); left -= Int64(n)
        }
        return true
    }

    // MARK: - Uploads

    private static func preallocate(_ fd: Int32, _ size: UInt64) -> Bool {
        if size == 0 { return ftruncate(fd, 0) == 0 }
        var store = fstore_t(fst_flags: UInt32(F_ALLOCATECONTIG | F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: off_t(size), fst_bytesalloc: 0)
        var r = fcntl(fd, F_PREALLOCATE, &store)
        if r == -1 { store.fst_flags = UInt32(F_ALLOCATEALL); r = fcntl(fd, F_PREALLOCATE, &store) }
        return r != -1 && ftruncate(fd, off_t(size)) == 0
    }

    private static func noSpaceMessage(needed: UInt64, free: UInt64) -> String {
        V2Error.noSpace(needed: needed, free: free).localizedDescription
    }

    private func saveMeta(_ u: Upload) {
        let obj: [String: Any] = ["name": u.name, "size": u.size, "received": u.received]
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let tmp = URL(fileURLWithPath: u.meta.path + ".tmp")
        if (try? d.write(to: tmp)) != nil { _ = rename(tmp.path, u.meta.path) }
    }

    private func uploadStart(_ fd: Int32, _ b: [String: Any]) -> Bool {
        let name = V2Names.sanitize(b["name"] as? String ?? "file")
        guard let sizeN = b["size"] as? NSNumber else { return json(fd, 400, ["message": "missing size"]) }
        let size = sizeN.uint64Value
        let lm = (b["lastModified"] as? NSNumber)?.int64Value ?? 0
        let digest = SHA256.hash(data: Data("\(name)|\(size)|\(lm)".utf8))
        let id = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        if wasCancelled(id) { return json(fd, 410, ["message": "Cancelled on the other device."]) }
        if let u = locked({ uploads[id] }) {
            let got: UInt64 = u.lock.withLock { u.generation += 1; u.lock.broadcast(); return u.received }
            return json(fd, 200, ["id": id, "received": got, "pieceSize": V2WebServer.pieceSize, "parallel": V2WebServer.parallel])
        }
        let part = dir.appendingPathComponent("\(name).\(id.prefix(8)).wlup")
        let meta = dir.appendingPathComponent("\(name).\(id.prefix(8)).wlup.json")
        var received: UInt64 = 0
        if let d = try? Data(contentsOf: meta), let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
           (m["size"] as? NSNumber)?.uint64Value == size,
           let partSize = (try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? NSNumber, partSize.uint64Value == size {
            received = min((m["received"] as? NSNumber)?.uint64Value ?? 0, size)
        }
        let pfd = open(part.path, O_RDWR | O_CREAT, 0o644)
        guard pfd >= 0 else { return json(fd, 507, ["message": "Could not create the file in Downloads."]) }
        if received == 0 {
            let needed = size + V2Space.margin(dir)
            let free = V2Space.free(dir)
            if free < needed {
                close(pfd); try? FileManager.default.removeItem(at: part)
                let msg = V2WebServer.noSpaceMessage(needed: needed, free: free)
                hooks?.onProblem(msg)
                return json(fd, 507, ["message": msg])
            }
            _ = ftruncate(pfd, 0)
            guard V2WebServer.preallocate(pfd, size) else {
                close(pfd); try? FileManager.default.removeItem(at: part)
                return json(fd, 507, ["message": V2WebServer.noSpaceMessage(needed: size, free: V2Space.free(dir))])
            }
        }
        let u = Upload(name: name, size: size, received: received, part: part, meta: meta, fd: pfd, hasher: received == 0 ? SHA256() : nil)
        saveMeta(u)
        locked { uploads[id] = u }
        return json(fd, 200, ["id": id, "received": received, "pieceSize": V2WebServer.pieceSize, "parallel": V2WebServer.parallel])
    }

    private func uploadPiece(_ fd: Int32, _ id: String, _ offset: UInt64?, _ crc: UInt32?, _ body: Data) -> Bool {
        guard let u = locked({ uploads[id] }) else {
            if wasCancelled(id) { return json(fd, 410, ["message": "Cancelled on the other device."]) }
            return json(fd, 404, ["message": "unknown upload; start again"])
        }
        u.lock.lock()
        defer { u.lock.unlock() }
        guard let offset = offset else { return json(fd, 409, ["received": u.received]) }
        // Wait for the pieces before this one, which are still arriving on other connections.
        let generation = u.generation
        let deadline = Date().addingTimeInterval(V2WebServer.waitForTurn)
        while true {
            if u.cancelled { return json(fd, 410, ["message": "Cancelled on the other device."]) }
            if offset + UInt64(body.count) > u.size { return json(fd, 409, ["received": u.received]) }
            if offset == u.received { break }
            if offset < u.received || offset - u.received > V2WebServer.aheadLimit || u.generation != generation || Date() >= deadline {
                return json(fd, 409, ["received": u.received])
            }
            _ = u.lock.wait(until: min(deadline, Date().addingTimeInterval(0.5)))
        }
        guard crc == CRC32C.compute(body) else {
            return json(fd, 422, ["message": "piece damaged in transit; send it again", "received": u.received])
        }
        let wrote = body.withUnsafeBytes { raw -> Bool in
            var done = 0
            while done < raw.count {
                let n = pwrite(u.fd, raw.baseAddress! + done, raw.count - done, off_t(offset) + off_t(done))
                if n > 0 { done += n } else if n < 0 && errno == EINTR { continue } else { return false }
            }
            return fsync(u.fd) == 0
        }
        guard wrote else { return json(fd, 507, ["message": "Could not write the file (the Mac may be out of space)."]) }
        u.hasher?.update(data: body)
        u.received += UInt64(body.count)
        u.lock.broadcast()
        saveMeta(u)
        hooks?.onUploadProgress(name: u.name, received: u.received, total: u.size)
        return json(fd, 200, ["received": u.received])
    }

    private func uploadFinish(_ fd: Int32, _ id: String, _ sha: String) -> Bool {
        guard let u = locked({ uploads[id] }) else {
            if wasCancelled(id) { return json(fd, 410, ["ok": false, "message": "Cancelled on the other device."]) }
            return json(fd, 404, ["ok": false, "message": "unknown upload"])
        }
        u.lock.lock()
        defer { u.lock.unlock() }
        if u.cancelled { return json(fd, 410, ["ok": false, "message": "Cancelled on the other device."]) }
        guard u.received == u.size else { return json(fd, 409, ["ok": false, "received": u.received]) }
        let got: String
        if let h = u.hasher {
            got = h.finalize().map { String(format: "%02x", $0) }.joined()
        } else {
            got = V2WebServer.hashFile(u.fd, u.size)
        }
        locked { _ = uploads.removeValue(forKey: id) }
        _ = fcntl(u.fd, F_FULLFSYNC)
        close(u.fd)
        guard got.lowercased() == sha.lowercased() else {
            try? FileManager.default.removeItem(at: u.part)
            try? FileManager.default.removeItem(at: u.meta)
            hooks?.onProblem("A file from the browser did not arrive intact and was deleted. Send it again.")
            return json(fd, 200, ["ok": false, "message": "The file did not arrive intact. Send it again."])
        }
        var target = dir.appendingPathComponent(u.name)
        let ext = (u.name as NSString).pathExtension
        let stem = (u.name as NSString).deletingPathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        guard rename(u.part.path, target.path) == 0 else { return json(fd, 500, ["ok": false]) }
        try? FileManager.default.removeItem(at: u.meta)
        hooks?.onUploadSaved(target)
        return json(fd, 200, ["ok": true])
    }

    private static func hashFile(_ fd: Int32, _ size: UInt64) -> String {
        var h = SHA256()
        var buf = [UInt8](repeating: 0, count: 4 << 20)
        var off: UInt64 = 0
        while off < size {
            let want = Int(min(size - off, UInt64(buf.count)))
            let n = buf.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, want, off_t(off)) }
            if n <= 0 { break }
            buf.withUnsafeBytes { h.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            off += UInt64(n)
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func describeAgent(_ ua: String) -> String {
        let dev = ua.contains("iPhone") ? "iPhone" : ua.contains("iPad") ? "iPad" : ua.contains("Android") ? "Android phone" : "computer"
        let br = (ua.contains("CriOS") || ua.contains("Chrome")) ? "Chrome" : (ua.contains("Firefox") || ua.contains("FxiOS")) ? "Firefox" : ua.contains("Safari") ? "Safari" : "browser"
        return "\(dev) (\(br))"
    }
}
