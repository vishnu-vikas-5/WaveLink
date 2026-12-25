import XCTest
import Darwin
@testable import Wavelink

/// Address choice for the browser page's QR code (same rules as Windows and Android).
final class BrowserHostTests: XCTestCase {
    func testPrivateV4() {
        XCTAssertTrue(LocalIPAddress.isPrivateV4("172.20.10.2"))
        XCTAssertTrue(LocalIPAddress.isPrivateV4("192.168.1.4"))
        XCTAssertFalse(LocalIPAddress.isPrivateV4("192.0.0.2"))   // iOS 18 hotspot client address
    }

    func testV6Kinds() {
        XCTAssertEqual(LocalIPAddress.v6Kind("2401:4900:1:2::5"), 1)
        XCTAssertEqual(LocalIPAddress.v6Kind("fd00::1"), 2)
        XCTAssertEqual(LocalIPAddress.v6Kind("fe80::1%en0"), 0)
    }

    func testDualStackServerAcceptsIPv4() throws {
        // The real server listens on IPv6 with IPv4 mapped in; an IPv4 client must still get the page.
        let s = V2WebServer(deviceName: "Test", dir: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), hooks: nil)
        let port = try s.start(port: 0, bindAll: true)
        defer { s.stop() }
        XCTAssertGreaterThan(port, 0)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        a.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        XCTAssertEqual(r, 0)
    }
}
