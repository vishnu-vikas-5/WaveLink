import XCTest
@testable import Wavelink

final class ProtocolTests: XCTestCase {
    func testFrameHeaderEncodeDecode() {
        let header = FrameHeader(version: 1, messageType: .fileChunk, payloadLength: 2048)
        let encoded = header.encode()
        XCTAssertEqual(encoded.count, FrameHeader.headerSize)

        let decoded = FrameHeader.decode(from: encoded)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.version, 1)
        XCTAssertEqual(decoded?.messageType, .fileChunk)
        XCTAssertEqual(decoded?.payloadLength, 2048)
    }

    func testDeviceInfoJsonSerialization() throws {
        let info = DeviceInfoPayload(deviceId: "mac-123", deviceName: "Vishnu's Mac", deviceType: "mac")
        let encoder = JSONEncoder()
        let data = try encoder.encode(info)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(DeviceInfoPayload.self, from: data)

        XCTAssertEqual(decoded, info)
    }
}
