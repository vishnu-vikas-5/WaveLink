import Foundation
import Darwin
import CoreWLAN

/// WaveLink speed test (see /protocol/speedtest.md).
/// Sends generated data (no disk read) to a peer on port 52344; the peer discards it
/// and reports what arrived. Logs no addresses or file names.
public struct SpeedTestResult: Equatable {
    public let bytesReceived: UInt64
    public let microseconds: UInt64

    public var megabytesPerSecond: Double {
        guard microseconds > 0 else { return 0 }
        return Double(bytesReceived) / (Double(microseconds) / 1_000_000) / 1_000_000
    }

    /// Minutes to move 20 GB (20 x 10^9 bytes) at this speed.
    public var minutesFor20GB: Double {
        let mbps = megabytesPerSecond
        guard mbps > 0 else { return .infinity }
        return 20e9 / (mbps * 1_000_000) / 60
    }

    public var passes20MinuteTarget: Bool { minutesFor20GB <= 20 }
    public var meets10MinuteGoal: Bool { minutesFor20GB <= 10 }

    public var verdict: String {
        guard megabytesPerSecond > 0 else { return "No data arrived. Target 20 min: FAIL." }
        return String(format: "At this speed, 20 GB takes %.1f minutes. Target 20 min: %@.",
                      minutesFor20GB, passes20MinuteTarget ? "PASS" : "FAIL")
    }
}

public struct WiFiLinkInfo: Equatable {
    public let band: String?        // "2.4 GHz", "5 GHz", "6 GHz"
    public let linkRateMbps: Double? // transmit rate the OS reports

    public static func current() -> WiFiLinkInfo {
        guard let iface = CWWiFiClient.shared().interface() else {
            return WiFiLinkInfo(band: nil, linkRateMbps: nil)
        }
        var band: String? = nil
        if let channel = iface.wlanChannel() {
            switch channel.channelBand {
            case .band2GHz: band = "2.4 GHz"
            case .band5GHz: band = "5 GHz"
            case .band6GHz: band = "6 GHz"
            default: band = nil
            }
        }
        let rate = iface.transmitRate()
        return WiFiLinkInfo(band: band, linkRateMbps: rate > 0 ? rate : nil)
    }

    public var summary: String {
        var parts: [String] = []
        if let band = band { parts.append("Wi-Fi band: \(band)") }
        if let rate = linkRateMbps { parts.append(String(format: "link rate: %.0f Mbps", rate)) }
        if band == "2.4 GHz" { parts.append("2.4 GHz is usually too slow for 20 GB in 20 minutes; use 5 GHz if you can") }
        return parts.isEmpty ? "Wi-Fi band and link rate not available" : parts.joined(separator: ", ")
    }
}

public enum SpeedTestError: Error, LocalizedError {
    case connectFailed
    case peerNotReady
    case io

    public var errorDescription: String? {
        switch self {
        case .connectFailed: return "Could not reach the other device's speed test. Make sure WaveLink is open and up to date on both devices."
        case .peerNotReady: return "The other device does not support the speed test yet. Update WaveLink on it."
        case .io: return "The connection dropped during the test."
        }
    }
}

public final class SpeedTest {
    public static let port: UInt16 = 52344
    static let magic: [UInt8] = Array("WLSPEED1".utf8)
    public static let maxSeconds: UInt32 = 60

    // MARK: - Receiver

    private var listenFd: Int32 = -1
    private let listenQueue = DispatchQueue(label: "wavelink.speedtest.listen", qos: .utility)
    private let testLock = NSLock()
    private var running = false

    public init() {}

    /// Start the receiver. One test at a time; results are reported on the main queue.
    public func startReceiver(onResult: @escaping (SpeedTestResult) -> Void) {
        guard listenFd < 0 else { return }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = SpeedTest.port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 2) == 0 else { close(fd); return }
        listenFd = fd
        listenQueue.async { [weak self] in
            while let self = self, self.listenFd >= 0 {
                let conn = accept(fd, nil, nil)
                if conn < 0 { if self.listenFd < 0 { break } else { continue } }
                self.testLock.lock()
                let busy = self.running
                if !busy { self.running = true }
                self.testLock.unlock()
                if busy { close(conn); continue }
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = SpeedTest.serve(conn)
                    close(conn)
                    self.testLock.lock(); self.running = false; self.testLock.unlock()
                    if let result = result {
                        DispatchQueue.main.async { onResult(result) }
                    }
                }
            }
        }
    }

    public func stopReceiver() {
        let fd = listenFd
        listenFd = -1
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
    }

    private static func serve(_ fd: Int32) -> SpeedTestResult? {
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        setTimeout(fd, seconds: 15)
        var header = [UInt8](repeating: 0, count: 16)
        guard readExact(fd, &header, 16), Array(header[0..<8]) == magic else { return nil }
        let seconds = UInt32(header[8]) << 24 | UInt32(header[9]) << 16 | UInt32(header[10]) << 8 | UInt32(header[11])
        guard seconds >= 1, seconds <= maxSeconds else { return nil }
        guard writeAll(fd, magic) else { return nil }

        let deadline = Date().addingTimeInterval(Double(seconds) + 10)
        let bufSize = 4 * 1024 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        var total: UInt64 = 0
        var first: UInt64 = 0
        var last: UInt64 = 0
        while true {
            if Date() > deadline { return nil }
            let n = recv(fd, buf, bufSize, 0)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if first == 0 { first = now }
            last = now
            total += UInt64(n)
        }
        let micros = first == 0 ? 0 : (last - first) / 1000
        var reply = [UInt8]()
        reply.append(contentsOf: be64(total))
        reply.append(contentsOf: be64(micros))
        _ = writeAll(fd, reply)
        return SpeedTestResult(bytesReceived: total, microseconds: micros)
    }

    // MARK: - Sender

    /// Run a test against `host` for `seconds`. `progress` gets sender-side MB/s once a second.
    /// Blocks; call it off the main thread.
    public static func run(host: String, seconds: UInt32 = 30,
                           progress: ((Double, Double) -> Void)? = nil) throws -> SpeedTestResult {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM,
                             ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>? = nil
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let ai = info else { throw SpeedTestError.connectFailed }
        defer { freeaddrinfo(info) }
        let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else { throw SpeedTestError.connectFailed }
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        setTimeout(fd, seconds: 10)
        guard connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0 else { throw SpeedTestError.connectFailed }

        let secs = min(max(seconds, 1), maxSeconds)
        var header = magic
        header.append(contentsOf: be32(secs))
        header.append(contentsOf: be32(0))
        guard writeAll(fd, header) else { throw SpeedTestError.io }
        var ready = [UInt8](repeating: 0, count: 8)
        guard readExact(fd, &ready, 8), ready == magic else { throw SpeedTestError.peerNotReady }
        setTimeout(fd, seconds: 30)

        // 1 MiB of random bytes, generated once. No disk involved.
        var payload = [UInt8](repeating: 0, count: 1 << 20)
        arc4random_buf(&payload, payload.count)

        let start = Date()
        let end = start.addingTimeInterval(Double(secs))
        var sent: UInt64 = 0
        var nextReport = start.addingTimeInterval(1)
        while Date() < end {
            guard writeAll(fd, payload) else { throw SpeedTestError.io }
            sent += UInt64(payload.count)
            let now = Date()
            if now >= nextReport {
                let elapsed = now.timeIntervalSince(start)
                progress?(elapsed, Double(sent) / elapsed / 1_000_000)
                nextReport = nextReport.addingTimeInterval(1)
            }
        }
        shutdown(fd, SHUT_WR)
        var reply = [UInt8](repeating: 0, count: 16)
        guard readExact(fd, &reply, 16) else { throw SpeedTestError.io }
        return SpeedTestResult(bytesReceived: readBE64(reply, 0), microseconds: readBE64(reply, 8))
    }

    // MARK: - Helpers

    private static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func readExact(_ fd: Int32, _ buf: inout [UInt8], _ count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = buf.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + got, count - got, 0) }
            if n > 0 { got += n } else if n < 0 && errno == EINTR { continue } else { return false }
        }
        return true
    }

    private static func writeAll(_ fd: Int32, _ bytes: [UInt8]) -> Bool {
        var off = 0
        while off < bytes.count {
            let n = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + off, bytes.count - off, 0) }
            if n > 0 { off += n } else if n < 0 && errno == EINTR { continue } else { return false }
        }
        return true
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    static func be64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xff) } }
    static func readBE64(_ b: [UInt8], _ off: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(b[off + $1]) } }
}
