import XCTest
@testable import Wavelink

/// Protocol v2 against the shared vectors in /protocol/test-vectors.
final class V2VectorTests: XCTestCase {
    private func load(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/test-vectors/\(name)")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }

    func testCRC32C() throws {
        for v in try load("crc32c.json")["vectors"] as! [[String: Any]] {
            let data = (v["ascii"] as? String).map { Data($0.utf8) } ?? V2Wire.unhex(v["hex"] as! String)
            XCTAssertEqual(UInt64(CRC32C.compute(data)), (v["crc32c"] as! NSNumber).uint64Value)
        }
    }

    func testFrames() throws {
        let f = try load("frames.json")
        for v in f["vectors"] as! [[String: Any]] {
            let payload = V2Wire.unhex(v["payloadHex"] as! String)
            let type = UInt8((v["type"] as! NSNumber).intValue)
            let enc = V2Wire.encode(type: type, payload: payload)
            XCTAssertEqual(V2Wire.hex(enc), v["frameHex"] as! String)
            let h = try V2Wire.decodeHeader(enc)
            XCTAssertEqual(h.type, type)
            XCTAssertEqual(h.length, payload.count)
            if type == V2Wire.data {
                let d = try V2Wire.decodeDataHeader(payload)
                XCTAssertEqual(UInt64(d.file), (v["fileIndex"] as! NSNumber).uint64Value)
                XCTAssertEqual(d.offset, (v["offset"] as! NSNumber).uint64Value)
                XCTAssertEqual(UInt64(d.crc), (v["crc32c"] as! NSNumber).uint64Value)
            }
        }
        for v in f["invalid"] as! [[String: Any]] {
            XCTAssertThrowsError(try V2Wire.decodeHeader(V2Wire.unhex(v["frameHex"] as! String)))
        }
    }

    func testSAS() throws {
        for v in try load("sas.json")["vectors"] as! [[String: Any]] {
            XCTAssertEqual(V2SAS.code(V2Wire.unhex(v["a"] as! String), V2Wire.unhex(v["b"] as! String)), v["code"] as! String)
        }
    }

    func testRangeMap() throws {
        for v in try load("rangemap.json")["vectors"] as! [[String: Any]] {
            var m = V2RangeMap(size: (v["size"] as! NSNumber).uint64Value, chunkSize: UInt32((v["chunkSize"] as! NSNumber).intValue))
            XCTAssertEqual(m.chunks, (v["chunks"] as! NSNumber).uint64Value)
            for d in v["done"] as! [NSNumber] { m.setDone(d.uint64Value, crc: 7) }
            XCTAssertEqual(m.bitmapB64, v["bitmap"] as! String)
            let want = (v["missing"] as! [[NSNumber]]).map { $0.map(\.uint64Value) }
            XCTAssertEqual(m.missing, want)
            XCTAssertEqual(V2RangeMap.from(size: m.size, chunkSize: m.chunkSize, bitmap: m.bitmapB64, crc: m.crcB64), m)
        }
    }

    func testNames() throws {
        for v in try load("names.json")["vectors"] as! [[String: Any]] {
            XCTAssertEqual(V2Names.sanitize(v["input"] as! String), v["output"] as! String)
        }
    }

    func testSelfSignedCertificateLayout() throws {
        // Fake signer: checks the TBS is DER and the result is a parseable certificate.
        let point = Data([0x04] + [UInt8](repeating: 1, count: 64))
        let der = try V2Identity.buildSelfSignedCert(publicPoint: point, commonName: "WaveLink Test") { _ in
            Data([0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01])
        }
        XCTAssertEqual(der.first, 0x30)
        XCTAssertNotNil(SecCertificateCreateWithData(nil, der as CFData))
    }
}
