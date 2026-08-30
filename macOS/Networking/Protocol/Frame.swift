import Foundation

public struct MessageType: RawRepresentable, Equatable, Hashable, Codable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let hello           = MessageType(rawValue: 0x01)
    public static let pairReq         = MessageType(rawValue: 0x02)
    public static let pairResp        = MessageType(rawValue: 0x03)
    public static let transferReq     = MessageType(rawValue: 0x04)
    public static let transferResp    = MessageType(rawValue: 0x05)
    public static let fileMeta        = MessageType(rawValue: 0x06)
    public static let fileChunk       = MessageType(rawValue: 0x07)
    public static let chunkAck        = MessageType(rawValue: 0x08)
    public static let resumeReq       = MessageType(rawValue: 0x09)
    public static let resumeResp      = MessageType(rawValue: 0x0A)
    public static let transferDone    = MessageType(rawValue: 0x0B)
    public static let cancel          = MessageType(rawValue: 0x0C)
    public static let error           = MessageType(rawValue: 0x0D)
    public static let transferDoneAck = MessageType(rawValue: 0x0E)
}

public struct FrameHeader {
    public static let magic: UInt32 = 0x41455448 // "AETH"
    public static let currentVersion: UInt8 = 1
    public static let headerSize: Int = 8

    public let version: UInt8
    public let messageType: MessageType
    public let payloadLength: UInt16

    public init(version: UInt8 = currentVersion, messageType: MessageType, payloadLength: UInt16) {
        self.version = version
        self.messageType = messageType
        self.payloadLength = payloadLength
    }

    public func encode() -> Data {
        var data = Data(capacity: FrameHeader.headerSize)
        var bigMagic = FrameHeader.magic.bigEndian
        var ver = version
        var msgType = messageType.rawValue
        var bigLen = payloadLength.bigEndian

        data.append(Data(bytes: &bigMagic, count: 4))
        data.append(Data(bytes: &ver, count: 1))
        data.append(Data(bytes: &msgType, count: 1))
        data.append(Data(bytes: &bigLen, count: 2))
        return data
    }

    public static func decode(from data: Data) -> FrameHeader? {
        guard data.count >= headerSize else { return nil }

        let magic = data.subdata(in: 0..<4).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        guard magic == FrameHeader.magic else { return nil }

        let version = data[4]
        let msgType = MessageType(rawValue: data[5])
        let payloadLen = data.subdata(in: 6..<8).withUnsafeBytes { $0.load(as: UInt16.self).bigEndian }

        return FrameHeader(version: version, messageType: msgType, payloadLength: payloadLen)
    }
}

public struct Frame {
    public let header: FrameHeader
    public let payload: Data

    public init(messageType: MessageType, payload: Data) {
        self.header = FrameHeader(messageType: messageType, payloadLength: UInt16(payload.count))
        self.payload = payload
    }

    public func encode() -> Data {
        var data = header.encode()
        data.append(payload)
        return data
    }
}
