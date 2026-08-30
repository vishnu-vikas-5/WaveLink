import Foundation

public enum DeviceKind: String, Codable {
    case mac
    case android
}

public enum DeviceStatus: String {
    case available
    case busy
    case offline
}

public struct Device: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public var name: String
    public var kind: DeviceKind
    public var protocolVersion: Int
    public var capabilities: [String]
    public var status: DeviceStatus = .available
    public var isTrusted: Bool = false
    public var lastConnected: Date?
    public var host: String?
    public var port: Int?

    public enum CodingKeys: String, CodingKey {
        case id, name, kind, protocolVersion, capabilities, host, port
    }

    public init(id: String, name: String, kind: DeviceKind, protocolVersion: Int = 1, capabilities: [String] = ["file-transfer", "folder-transfer", "resume"], status: DeviceStatus = .available, isTrusted: Bool = false, lastConnected: Date? = nil, host: String? = nil, port: Int? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
        self.status = status
        self.isTrusted = isTrusted
        self.lastConnected = lastConnected
        self.host = host
        self.port = port
    }

    public var symbolName: String {
        switch kind {
        case .mac: return "laptopcomputer"
        case .android: return "candybarphone"
        }
    }
}

extension Device {
    public static let previewMocks: [Device] = [
        Device(id: "preview-android-1", name: "Vishnu's S23", kind: .android,
               protocolVersion: 1, capabilities: ["file-transfer", "folder-transfer", "resume"],
               status: .available, host: "192.168.1.100", port: 52341)
    ]
}
