import XCTest
import CryptoKit
@testable import Wavelink

/// Swift v2 against the Rust reference CLI, both directions, over real TLS on loopback.
/// CI sets WAVELINK_RUST_CLI; locally: cargo build --release -p wavelink-core in /Windows.
final class V2InteropTests: XCTestCase {
    final class TxHooks: V2SenderHooks {
        func confirmPairing(peerName: String, code: String) -> Bool { true }
        func onProgress(durable: UInt64, total: UInt64) {}
    }

    final class RxHooks: V2ReceiverHooks {
        var saved: URL?
        var problems: [String] = []
        func currentPin() -> String { "111222" }
        func confirmPairing(peerName: String, code: String) -> Bool { true }
        func acceptOffer(peerName: String, files: Int, totalBytes: UInt64) -> Bool { true }
        func onProgress(transferId: String, received: UInt64, total: UInt64) {}
        func onFileSaved(transferId: String, url: URL) { saved = url }
        func onProblem(transferId: String, message: String) { problems.append(message) }
        func onBusy(_ busy: Bool) {}
    }

    private func cli() throws -> String {
        guard let p = ProcessInfo.processInfo.environment["WAVELINK_RUST_CLI"] else { throw XCTSkip("WAVELINK_RUST_CLI not set") }
        return p
    }

    private func tmpDir() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("wl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private func sha(_ url: URL) throws -> String {
        V2Wire.hex(Data(SHA256.hash(data: try Data(contentsOf: url))))
    }

    func testSwiftSenderToRustReceiver() throws {
        let cli = try cli()
        let tmp = tmpDir()
        let inDir = tmp.appendingPathComponent("in")
        let rx = Process()
        rx.executableURL = URL(fileURLWithPath: cli)
        rx.arguments = ["receive", "--dir", inDir.path, "--state", tmp.appendingPathComponent("st").path, "--port", "53999", "--pin", "111222"]
        try rx.run()
        defer { rx.terminate() }
        Thread.sleep(forTimeInterval: 1)

        var bytes = [UInt8](repeating: 0, count: 40 * 1024 * 1024 + 123)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let src = tmp.appendingPathComponent("swift-to-rust.bin")
        try Data(bytes).write(to: src)

        let id = try V2Identity.loadOrCreate(deviceName: "CI Mac")
        let trust = V2TrustStore(url: tmp.appendingPathComponent("trust.json"))
        let sender = V2Sender(identity: id, trust: trust, me: ["deviceId": "ci-mac", "deviceName": "CI Mac", "deviceType": "mac"])
        try sender.send(host: "127.0.0.1", port: 53999, sources: [try V2FileSource(url: src)], transferId: V2Sender.newTransferId(),
                        pin: "111222", hooks: TxHooks())
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(try sha(inDir.appendingPathComponent("swift-to-rust.bin")), try sha(src))
    }

    func testRustSenderToSwiftReceiverWithResume() throws {
        let cli = try cli()
        let tmp = tmpDir()
        let inDir = tmp.appendingPathComponent("in")
        let id = try V2Identity.loadOrCreate(deviceName: "CI Mac")
        let hooks = RxHooks()
        let receiver = V2Receiver(dir: inDir, me: ["deviceId": "ci-mac-rx", "deviceName": "CI Mac", "deviceType": "mac", "protocolVersion": 2],
                                  identity: id, trust: V2TrustStore(url: tmp.appendingPathComponent("trust.json")), hooks: hooks)
        try receiver.start()
        defer { receiver.stop() }
        Thread.sleep(forTimeInterval: 0.5)

        let tx = Process()
        tx.executableURL = URL(fileURLWithPath: cli)
        tx.arguments = ["send", "--host", "127.0.0.1", "--port", "52343", "--state", tmp.appendingPathComponent("txst").path,
                        "--generate", "60000000", "--pin", "111222", "--abort-after", "30000000", "--retries", "8", "--corrupt-chunk", "3"]
        let out = Pipe()
        tx.standardOutput = out
        try tx.run()
        tx.waitUntilExit()
        let log = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(tx.terminationStatus, 0, log)
        XCTAssertTrue(log.contains("skipped="), log)

        let h = Process()
        h.executableURL = URL(fileURLWithPath: cli)
        h.arguments = ["hash-generated", "60000000"]
        let hp = Pipe()
        h.standardOutput = hp
        try h.run()
        h.waitUntilExit()
        let want = String(decoding: hp.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(try sha(inDir.appendingPathComponent("generated.bin")), want)
    }

    private func files(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    func testSwiftSenderCancelLeavesNothingOnRustReceiver() throws {
        let cli = try cli()
        let tmp = tmpDir()
        let inDir = tmp.appendingPathComponent("in")
        let rx = Process()
        rx.executableURL = URL(fileURLWithPath: cli)
        rx.arguments = ["receive", "--dir", inDir.path, "--state", tmp.appendingPathComponent("st").path, "--port", "53997", "--pin", "111222"]
        try rx.run()
        defer { rx.terminate() }
        Thread.sleep(forTimeInterval: 1)

        let src = tmp.appendingPathComponent("cancel-me.bin")
        try Data(count: 200 * 1024 * 1024).write(to: src)
        final class CancelAfter: V2SenderHooks {
            var acked: UInt64 = 0
            func confirmPairing(peerName: String, code: String) -> Bool { true }
            func onProgress(durable: UInt64, total: UInt64) { acked = durable }
        }
        let hooks = CancelAfter()
        let id = try V2Identity.loadOrCreate(deviceName: "CI Mac")
        let sender = V2Sender(identity: id, trust: V2TrustStore(url: tmp.appendingPathComponent("trust.json")),
                              me: ["deviceId": "ci-mac", "deviceName": "CI Mac", "deviceType": "mac"])
        sender.shouldCancel = { hooks.acked >= 32 * 1024 * 1024 }
        XCTAssertThrowsError(try sender.send(host: "127.0.0.1", port: 53997, sources: [try V2FileSource(url: src)],
                                             transferId: V2Sender.newTransferId(), pin: "111222", hooks: hooks)) { e in
            XCTAssertEqual(e as? V2Error, .cancelled)
        }
        for _ in 0..<50 where !files(inDir).isEmpty { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(files(inDir), [], "the receiver deletes what arrived")
    }

    func testRustSenderCancelLeavesNothingOnSwiftReceiver() throws {
        let cli = try cli()
        let tmp = tmpDir()
        let inDir = tmp.appendingPathComponent("in")
        let id = try V2Identity.loadOrCreate(deviceName: "CI Mac")
        let hooks = RxHooks()
        let receiver = V2Receiver(dir: inDir, me: ["deviceId": "ci-mac-rx", "deviceName": "CI Mac", "deviceType": "mac", "protocolVersion": 2],
                                  identity: id, trust: V2TrustStore(url: tmp.appendingPathComponent("trust.json")), hooks: hooks)
        try receiver.start()
        defer { receiver.stop() }
        Thread.sleep(forTimeInterval: 0.5)

        let tx = Process()
        tx.executableURL = URL(fileURLWithPath: cli)
        tx.arguments = ["send", "--host", "127.0.0.1", "--port", "52343", "--state", tmp.appendingPathComponent("txst").path,
                        "--generate", "200000000", "--pin", "111222", "--cancel-after", "32000000"]
        let out = Pipe()
        tx.standardOutput = out
        try tx.run()
        tx.waitUntilExit()
        let log = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(log.contains("error: cancelled"), log)
        for _ in 0..<50 where !files(inDir).isEmpty { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertEqual(files(inDir), [], "partial files are deleted")
        XCTAssertTrue(hooks.problems.contains("The other device cancelled the transfer."), "\(hooks.problems)")
    }
}
