import XCTest
import CryptoKit
import Darwin
@testable import Wavelink

/// The Mac browser-page server, same scenarios as Windows/core/tests/web.rs and the Android JVM tests.
final class V2WebTests: XCTestCase {
    final class Hooks: V2WebHooks {
        let allow: Bool
        init(_ allow: Bool) { self.allow = allow }
        func approveBrowser(_ what: String) -> Bool { allow }
        func onUploadProgress(name: String, received: UInt64, total: UInt64) {}
        func onUploadSaved(_ url: URL) {}
        func onProblem(_ message: String) {}
    }

    struct Resp {
        let code: Int, head: String, body: Data
        var json: [String: Any] { ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:] }
    }

    func http(_ port: UInt16, _ method: String, _ path: String, _ headers: [String: String] = [:], _ body: Data = Data()) throws -> Resp {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        XCTAssertEqual(r, 0)
        var req = "\(method) \(path) HTTP/1.1\r\nHost: x\r\nConnection: close\r\nContent-Length: \(body.count)\r\n"
        for (k, v) in headers { req += "\(k): \(v)\r\n" }
        req += "\r\n"
        let out = Data(req.utf8) + body
        _ = out.withUnsafeBytes { raw -> Int in
            var off = 0
            while off < raw.count { let n = send(fd, raw.baseAddress! + off, raw.count - off, 0); if n <= 0 { break }; off += n }
            return off
        }
        var all = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress!, $0.count, 0) }
            if n <= 0 { break }
            all.append(contentsOf: buf[0..<n])
        }
        guard let split = all.range(of: Data("\r\n\r\n".utf8)) else { throw V2Error.protocolError("no header end") }
        let head = String(decoding: all[..<split.lowerBound], as: UTF8.self)
        let code = Int(head.split(separator: " ")[1]) ?? 0
        return Resp(code: code, head: head, body: Data(all[split.upperBound...]))
    }

    func jsonBody(_ o: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: o) }

    func tmpDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("wlweb-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    var keep: [AnyObject] = []

    func server(_ dir: URL, allow: Bool) throws -> (V2WebServer, UInt16) {
        let h = Hooks(allow)
        keep.append(h)
        let s = V2WebServer(deviceName: "Test Mac", dir: dir, hooks: h)
        let port = try s.start(port: 0, bindAll: false)
        return (s, port)
    }

    func session(_ srv: V2WebServer, _ port: UInt16) throws -> String {
        let link = srv.newToken(lanIP: "127.0.0.1")
        let token = String(link[link.range(of: "t=")!.upperBound...])
        let r = try http(port, "POST", "/api/session", ["User-Agent": "iPhone Safari"], jsonBody(["token": token]))
        XCTAssertEqual(r.code, 200)
        XCTAssertEqual(try http(port, "POST", "/api/session", [:], jsonBody(["token": token])).code, 403)
        let reqId = r.json["request"] as! String
        for _ in 0..<200 {
            let p = try http(port, "GET", "/api/session/\(reqId)").json
            if p["state"] as? String == "approved" { return p["session"] as! String }
            if p["state"] as? String == "denied" { return "" }
            usleep(20_000)
        }
        XCTFail("no answer")
        return ""
    }

    func testApprovalAndPage() throws {
        let (srv, port) = try server(tmpDir(), allow: true)
        defer { srv.stop() }
        let page = try http(port, "GET", "/")
        XCTAssertEqual(page.code, 200)
        XCTAssertTrue(String(decoding: page.body, as: UTF8.self).contains("WaveLink"))
        XCTAssertEqual(try http(port, "GET", "/hash.js").code, 200)
        XCTAssertEqual(try http(port, "GET", "/api/files").code, 401)
        let s = try session(srv, port)
        XCTAssertEqual(try http(port, "GET", "/api/files", ["X-WaveLink-Session": s]).code, 200)
        srv.stopSharing()
        XCTAssertEqual(try http(port, "GET", "/api/files", ["X-WaveLink-Session": s]).code, 401)

        let (srv2, port2) = try server(tmpDir(), allow: false)
        defer { srv2.stop() }
        XCTAssertEqual(try session(srv2, port2), "")
    }

    func testRangedDownloads() throws {
        let dir = tmpDir()
        let f = dir.appendingPathComponent("clip.bin")
        let data = Data((0..<300_000).map { UInt8($0 % 251) })
        try data.write(to: f)
        let (srv, port) = try server(dir.appendingPathComponent("in"), allow: true)
        defer { srv.stop() }
        srv.share([f])
        let s = try session(srv, port)
        let files = try http(port, "GET", "/api/files", ["X-WaveLink-Session": s]).json["files"] as! [[String: Any]]
        let id = files[0]["id"] as! String
        let path = "/d/\(id)/clip.bin?s=\(s)"
        let full = try http(port, "GET", path)
        XCTAssertEqual(full.code, 200)
        XCTAssertEqual(full.body, data)
        XCTAssertTrue(full.head.contains("Accept-Ranges: bytes"))
        XCTAssertTrue(full.head.contains("Content-Disposition: attachment"))
        let r = try http(port, "GET", path, ["Range": "bytes=100-199"])
        XCTAssertEqual(r.code, 206)
        XCTAssertEqual(r.body, data.subdata(in: 100..<200))
        XCTAssertTrue(r.head.contains("Content-Range: bytes 100-199/300000"))
        XCTAssertEqual(try http(port, "GET", path, ["Range": "bytes=-5"]).body, data.subdata(in: 299_995..<300_000))
        XCTAssertEqual(try http(port, "GET", path, ["Range": "bytes=300000-"]).code, 416)
    }

    func testUploadsResumeAndVerify() throws {
        let dir = tmpDir()
        let (srv, port) = try server(dir, allow: true)
        let s = try session(srv, port)
        var data = Data(count: 5_000_000)
        for i in 0..<data.count { data[i] = UInt8(truncatingIfNeeded: (UInt64(i) &* 2654435761) >> 24) }
        let meta = jsonBody(["name": "../clip.mov", "size": data.count, "lastModified": 1234])
        let h = ["X-WaveLink-Session": s]
        let id = try http(port, "POST", "/api/upload", h, meta).json["id"] as! String
        let p = 2_000_000
        let piece = data.subdata(in: 0..<p)
        let crc = CRC32C.compute(piece)
        var bad = h; bad["X-Chunk-CRC32C"] = String(crc ^ 1)
        var good = h; good["X-Chunk-CRC32C"] = String(crc)
        XCTAssertEqual(try http(port, "PUT", "/api/upload/\(id)?offset=0", bad, piece).code, 422)
        XCTAssertEqual(try http(port, "PUT", "/api/upload/\(id)?offset=0", good, piece).code, 200)
        XCTAssertEqual(try http(port, "PUT", "/api/upload/\(id)?offset=0", good, piece).code, 409)
        // App restart: a new server on the same folder resumes from the saved progress.
        srv.stop()
        let (srv2, port2) = try server(dir, allow: true)
        defer { srv2.stop() }
        let s2 = try session(srv2, port2)
        let h2 = ["X-WaveLink-Session": s2]
        XCTAssertEqual((try http(port2, "POST", "/api/upload", h2, meta).json["received"] as? NSNumber)?.intValue, p)
        let rest = data.subdata(in: p..<data.count)
        var h3 = h2; h3["X-Chunk-CRC32C"] = String(CRC32C.compute(rest))
        XCTAssertEqual(try http(port2, "PUT", "/api/upload/\(id)?offset=\(p)", h3, rest).code, 200)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fin = try http(port2, "POST", "/api/upload/\(id)/finish", h2, jsonBody(["sha256": sha]))
        XCTAssertEqual(fin.json["ok"] as? Bool, true)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("clip.mov")), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["clip.mov"])
    }

    func testRangeParser() {
        XCTAssertNil(V2WebServer.parseRange("", size: 10))
        XCTAssertTrue(V2WebServer.parseRange("bytes=2-4", size: 10)! == (2, 4))
        XCTAssertTrue(V2WebServer.parseRange("bytes=8-", size: 10)! == (8, 9))
        XCTAssertTrue(V2WebServer.parseRange("bytes=-3", size: 10)! == (7, 9))
        XCTAssertTrue(V2WebServer.parseRange("bytes=5-100", size: 10)! == (5, 9))
        XCTAssertTrue(V2WebServer.parseRange("bytes=10-", size: 10)! == (-1, -1))
        XCTAssertNil(V2WebServer.parseRange("bytes=1-2,4-5", size: 10))
    }

    func testCancelDeletesThePartialUpload() throws {
        let dir = tmpDir()
        let (srv, port) = try server(dir, allow: true)
        let s = try session(srv, port)
        let h = ["X-WaveLink-Session": s]
        let meta = jsonBody(["name": "clip.mov", "size": 3_000_000, "lastModified": 9])
        let id = try http(port, "POST", "/api/upload", h, meta).json["id"] as! String
        let piece = Data(repeating: 7, count: 1_000_000)
        var good = h; good["X-Chunk-CRC32C"] = String(CRC32C.compute(piece))
        XCTAssertEqual(try http(port, "PUT", "/api/upload/\(id)?offset=0", good, piece).code, 200)
        XCTAssertEqual(try http(port, "DELETE", "/api/upload/\(id)", h).code, 200)
        XCTAssertEqual(try http(port, "GET", "/api/upload/\(id)", h).code, 404)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(left.count, 0)
        XCTAssertEqual((try http(port, "POST", "/api/upload", h, meta).json["received"] as? NSNumber)?.intValue, 0)
    }

    func testAppCancelStopsThePageAndDeletesThePartialUpload() throws {
        let dir = tmpDir()
        let (srv, port) = try server(dir, allow: true)
        let s = try session(srv, port)
        let h = ["X-WaveLink-Session": s]
        let meta = jsonBody(["name": "movie.mkv", "size": 3_000_000, "lastModified": 5])
        let id = try http(port, "POST", "/api/upload", h, meta).json["id"] as! String
        let piece = Data(repeating: 7, count: 1_000_000)
        var good = h; good["X-Chunk-CRC32C"] = String(CRC32C.compute(piece))
        XCTAssertEqual(try http(port, "PUT", "/api/upload/\(id)?offset=0", good, piece).code, 200)
        XCTAssertTrue(srv.cancelUpload(named: "movie.mkv"))
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        XCTAssertEqual(left.count, 0)
        XCTAssertEqual(try http(port, "PUT", "/api/upload/\(id)?offset=1000000", good, piece).code, 410)
        XCTAssertEqual(try http(port, "POST", "/api/upload", h, meta).code, 410)
    }

    func testPiecesSentAtOnceAreWrittenInOrder() throws {
        let dir = tmpDir()
        let (srv, port) = try server(dir, allow: true)
        let s = try session(srv, port)
        let h = ["X-WaveLink-Session": s]
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: (UInt64($0) &* 2246822519) >> 23) })
        let st = try http(port, "POST", "/api/upload", h, jsonBody(["name": "par.bin", "size": data.count, "lastModified": 7])).json
        XCTAssertEqual(st["parallel"] as? Int, 3)
        let id = st["id"] as! String
        let p = 1_000_000
        var codes = [Int](repeating: 0, count: 3)
        let lock = NSLock()
        let group = DispatchGroup()
        // Last piece first, then the middle one, then the first.
        for (k, delay) in [(2, 0.0), (1, 0.15), (0, 0.3)] {
            group.enter()
            DispatchQueue.global().async {
                Thread.sleep(forTimeInterval: delay)
                let piece = data.subdata(in: k * p..<(k + 1) * p)
                var hh = h; hh["X-Chunk-CRC32C"] = String(CRC32C.compute(piece))
                let code = (try? self.http(port, "PUT", "/api/upload/\(id)?offset=\(k * p)", hh, piece).code) ?? -1
                lock.withLock { codes[k] = code }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        XCTAssertEqual(codes, [200, 200, 200])
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(try http(port, "POST", "/api/upload/\(id)/finish", h, jsonBody(["sha256": sha])).json["ok"] as? Bool, true)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("par.bin")), data)
    }

    func testSpeedCheckAndIcon() throws {
        let dir = tmpDir()
        let (srv, port) = try server(dir, allow: true)
        let s = try session(srv, port)
        XCTAssertEqual(try http(port, "POST", "/api/speed", [:], Data(count: 1000)).code, 401)
        let r = try http(port, "POST", "/api/speed", ["X-WaveLink-Session": s], Data(count: 4_000_000))
        XCTAssertEqual(r.code, 200)
        XCTAssertEqual(r.json["received"] as? Int, 4_000_000)
        XCTAssertEqual(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).count, 0)
        let icon = try http(port, "GET", "/apple-touch-icon.png")
        XCTAssertEqual(icon.code, 200)
        XCTAssertGreaterThan(icon.body.count, 1000)
    }
}
