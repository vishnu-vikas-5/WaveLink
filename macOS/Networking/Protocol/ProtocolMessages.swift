import Foundation

public struct DeviceInfoPayload: Codable, Equatable {
    public let deviceId: String
    public let deviceName: String
    public let deviceType: String // "mac" or "android"
    public let protocolVersion: Int
    public let capabilities: [String]

    public init(deviceId: String, deviceName: String, deviceType: String, protocolVersion: Int = 1, capabilities: [String] = ["file-transfer", "folder-transfer", "resume"]) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.protocolVersion = protocolVersion
        self.capabilities = capabilities
    }
}

public struct PairRequestPayload: Codable, Equatable {
    public let deviceId: String
    public let pairingPin: String
    public let publicKeyPem: String?

    public init(deviceId: String, pairingPin: String, publicKeyPem: String? = nil) {
        self.deviceId = deviceId
        self.pairingPin = pairingPin
        self.publicKeyPem = publicKeyPem
    }
}

public struct PairResponsePayload: Codable, Equatable {
    public let accepted: Bool
    public let reason: String?

    public init(accepted: Bool, reason: String? = nil) {
        self.accepted = accepted
        self.reason = reason
    }
}

public struct TransferRequestPayload: Codable, Equatable {
    public let transferId: String
    public let totalFiles: Int
    public let totalSizeBytes: Int64

    public init(transferId: String, totalFiles: Int, totalSizeBytes: Int64) {
        self.transferId = transferId
        self.totalFiles = totalFiles
        self.totalSizeBytes = totalSizeBytes
    }
}

public struct TransferResponsePayload: Codable, Equatable {
    public let transferId: String
    public let accepted: Bool
    public let reason: String?

    public init(transferId: String, accepted: Bool, reason: String? = nil) {
        self.transferId = transferId
        self.accepted = accepted
        self.reason = reason
    }
}

public struct FileMetadataPayload: Codable, Equatable {
    public let transferId: String
    public let fileId: String
    public let name: String
    public let relativePath: String
    public let totalSizeBytes: Int64
    public let chunkSize: Int
    public let totalChunks: Int
    public let sha256Hash: String
    public let isFolder: Bool

    public init(transferId: String, fileId: String, name: String, relativePath: String, totalSizeBytes: Int64, chunkSize: Int = 1_048_576, totalChunks: Int, sha256Hash: String, isFolder: Bool = false) {
        self.transferId = transferId
        self.fileId = fileId
        self.name = name
        self.relativePath = relativePath
        self.totalSizeBytes = totalSizeBytes
        self.chunkSize = chunkSize
        self.totalChunks = totalChunks
        self.sha256Hash = sha256Hash
        self.isFolder = isFolder
    }
}

public struct FileChunkHeaderPayload: Codable, Equatable {
    public let transferId: String
    public let fileId: String
    public let chunkIndex: Int
    public let offset: Int64
    public let chunkSizeBytes: Int
    public let sha256Checksum: String

    public init(transferId: String, fileId: String, chunkIndex: Int, offset: Int64, chunkSizeBytes: Int, sha256Checksum: String) {
        self.transferId = transferId
        self.fileId = fileId
        self.chunkIndex = chunkIndex
        self.offset = offset
        self.chunkSizeBytes = chunkSizeBytes
        self.sha256Checksum = sha256Checksum
    }
}

public struct ChunkAckPayload: Codable, Equatable {
    public let transferId: String
    public let fileId: String
    public let chunkIndex: Int

    public init(transferId: String, fileId: String, chunkIndex: Int) {
        self.transferId = transferId
        self.fileId = fileId
        self.chunkIndex = chunkIndex
    }
}

public struct ResumeRequestPayload: Codable, Equatable {
    public let transferId: String
    public let fileId: String
    public let receivedChunks: [Int]

    public init(transferId: String, fileId: String, receivedChunks: [Int]) {
        self.transferId = transferId
        self.fileId = fileId
        self.receivedChunks = receivedChunks
    }
}

public struct ResumeResponsePayload: Codable, Equatable {
    public let transferId: String
    public let fileId: String
    public let missingChunks: [Int]

    public init(transferId: String, fileId: String, missingChunks: [Int]) {
        self.transferId = transferId
        self.fileId = fileId
        self.missingChunks = missingChunks
    }
}

public struct CancelPayload: Codable, Equatable {
    public let transferId: String
    public let reason: String

    public init(transferId: String, reason: String = "User cancelled") {
        self.transferId = transferId
        self.reason = reason
    }
}
