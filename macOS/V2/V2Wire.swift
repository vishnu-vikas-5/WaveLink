import Foundation
import CryptoKit

/// Protocol v2 framing, CRC32C, verification code, names and range map
/// (see /protocol/protocol-v2.md). Mirrors the Rust reference and the shared test vectors.
public enum V2Wire {
    public static let magic: UInt32 = 0x4145_5448
    public static let version: UInt8 = 2
    public static let headerLen = 12
    public static let maxPayload = 8 * 1024 * 1024
    public static let dataHeaderLen = 16

    public static let hello: UInt8 = 0x01, pairReq: UInt8 = 0x02, pairResp: UInt8 = 0x03
    public static let offer: UInt8 = 0x04, offerResp: UInt8 = 0x05, data: UInt8 = 0x07
    public static let ack: UInt8 = 0x08, nack: UInt8 = 0x09, fileEnd: UInt8 = 0x0A, fileResult: UInt8 = 0x0B
    public static let cancel: UInt8 = 0x0C, error: UInt8 = 0x0D, done: UInt8 = 0x0E
    public static let ping: UInt8 = 0x0F, pong: UInt8 = 0x10, join: UInt8 = 0x11

    public static func header(type: UInt8, length: Int) -> Data {
        var d = Data(capacity: headerLen)
        d.append(contentsOf: be32(magic))
        d.append(version)
        d.append(type)
        d.append(contentsOf: [0, 0])
        d.append(contentsOf: be32(UInt32(length)))
        return d
    }

    public static func encode(type: UInt8, payload: Data) -> Data { header(type: type, length: payload.count) + payload }

    public enum WireError: Error { case badMagic, badVersion, tooLarge, short, protocolError(String) }

    public static func decodeHeader(_ b: Data) throws -> (type: UInt8, length: Int) {
        let a = [UInt8](b.prefix(headerLen))
        guard a.count == headerLen else { throw WireError.short }
        guard readBE32(a, 0) == magic else { throw WireError.badMagic }
        guard a[4] == version else { throw WireError.badVersion }
        let len = Int(readBE32(a, 8))
        guard len <= maxPayload else { throw WireError.tooLarge }
        return (a[5], len)
    }

    public static func dataHeader(file: UInt32, offset: UInt64, crc: UInt32) -> Data {
        var d = Data(capacity: dataHeaderLen)
        d.append(contentsOf: be32(file))
        d.append(contentsOf: be64(offset))
        d.append(contentsOf: be32(crc))
        return d
    }

    public static func decodeDataHeader(_ p: Data) throws -> (file: UInt32, offset: UInt64, crc: UInt32) {
        let a = [UInt8](p.prefix(dataHeaderLen))
        guard a.count == dataHeaderLen else { throw WireError.short }
        return (readBE32(a, 0), readBE64(a, 4), readBE32(a, 12))
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    static func be64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8(v >> (56 - 8 * UInt64($0)) & 0xff) } }
    static func readBE32(_ a: [UInt8], _ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(a[o + $1]) } }
    static func readBE64(_ a: [UInt8], _ o: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(a[o + $1]) } }

    public static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    public static func unhex(_ s: String) -> Data {
        var d = Data(); var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            d.append(UInt8(s[i..<j], radix: 16) ?? 0)
            i = j
        }
        return d
    }
}

/// CRC-32C (Castagnoli), table-driven.
public enum CRC32C {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0x82F6_3B78 : c >> 1 }
        return c
    }

    public static func compute(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for b in raw { crc = (crc >> 8) ^ table[Int((crc ^ UInt32(b)) & 0xff)] }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

public enum V2SAS {
    /// 6-digit verification code from two 32-byte certificate fingerprints.
    public static func code(_ a: Data, _ b: Data) -> String {
        let (lo, hi) = a.lexicographicallyPrecedes(b) || a == b ? (a, b) : (b, a)
        var h = SHA256()
        h.update(data: Data("WaveLink-SAS-v1".utf8))
        h.update(data: lo)
        h.update(data: hi)
        let d = [UInt8](h.finalize())
        let n = (UInt32(d[0]) << 24 | UInt32(d[1]) << 16 | UInt32(d[2]) << 8 | UInt32(d[3])) % 1_000_000
        return String(format: "%06u", n)
    }

    public static func display(_ c: String) -> String { c.count == 6 ? "\(c.prefix(3)) \(c.suffix(3))" : c }
}

public enum V2Names {
    /// Safe bare file name from a sender-supplied name (no path traversal).
    public static func sanitize(_ name: String) -> String {
        let base = name.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/").last ?? ""
        let cleaned = String(String.UnicodeScalarView(base.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." { return "file" }
        var bytes = Array(cleaned.utf8)
        if bytes.count <= 255 { return cleaned }
        var end = 255
        while end > 0 && (bytes[end] & 0xC0) == 0x80 { end -= 1 }
        bytes = Array(bytes[0..<end])
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Which chunks of a part file are durable, plus each chunk's CRC32C.
public struct V2RangeMap: Equatable {
    public let size: UInt64
    public let chunkSize: UInt32
    private(set) var done: [UInt8]
    private(set) var crcs: [UInt32]

    public init(size: UInt64, chunkSize: UInt32) {
        self.size = size
        self.chunkSize = chunkSize
        let n = Int(V2RangeMap.chunkCount(size, chunkSize))
        done = [UInt8](repeating: 0, count: (n + 7) / 8)
        crcs = [UInt32](repeating: 0, count: n)
    }

    public static func chunkCount(_ size: UInt64, _ cs: UInt32) -> UInt64 { (size + UInt64(cs) - 1) / UInt64(cs) }
    public var chunks: UInt64 { V2RangeMap.chunkCount(size, chunkSize) }
    public func chunkLen(_ i: UInt64) -> UInt64 { min(UInt64(chunkSize), size - i * UInt64(chunkSize)) }
    public func isDone(_ i: UInt64) -> Bool { done[Int(i / 8)] & (0x80 >> UInt8(i % 8)) != 0 }
    public mutating func setDone(_ i: UInt64, crc: UInt32) { done[Int(i / 8)] |= 0x80 >> UInt8(i % 8); crcs[Int(i)] = crc }
    public mutating func clear(_ i: UInt64) { done[Int(i / 8)] &= ~(0x80 >> UInt8(i % 8)); crcs[Int(i)] = 0 }
    public func crc(_ i: UInt64) -> UInt32 { crcs[Int(i)] }
    public var doneBytes: UInt64 { (0..<chunks).filter { isDone($0) }.reduce(0) { $0 + chunkLen($1) } }
    public var complete: Bool { (0..<chunks).allSatisfy { isDone($0) } }

    public var missing: [[UInt64]] {
        var out: [[UInt64]] = []
        for i in 0..<chunks where !isDone(i) {
            let s = i * UInt64(chunkSize), e = s + chunkLen(i)
            if let last = out.last, last[1] == s { out[out.count - 1][1] = e } else { out.append([s, e]) }
        }
        return out
    }

    public var bitmapB64: String { Data(done).base64EncodedString() }
    public var crcB64: String { Data(crcs.flatMap { V2Wire.be32($0) }).base64EncodedString() }

    public static func from(size: UInt64, chunkSize: UInt32, bitmap: String, crc: String) -> V2RangeMap? {
        var m = V2RangeMap(size: size, chunkSize: chunkSize)
        guard let d = Data(base64Encoded: bitmap), d.count == m.done.count,
              let c = Data(base64Encoded: crc), c.count == m.crcs.count * 4 else { return nil }
        m.done = [UInt8](d)
        let a = [UInt8](c)
        for i in 0..<m.crcs.count { m.crcs[i] = V2Wire.readBE32(a, i * 4) }
        return m
    }
}
