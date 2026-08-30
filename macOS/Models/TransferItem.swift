import Foundation

public enum TransferDirection: String, Codable {
    case sending
    case receiving
}

public enum TransferItemState: String, Codable {
    case inProgress
    case completed
    case failed
}

public struct TransferItem: Identifiable, Codable {
    public let id: String
    public var fileName: String
    public var direction: TransferDirection
    public var peerName: String
    public var totalBytes: Int64
    public var transferredBytes: Int64
    public var state: TransferItemState
    public var speedBytesPerSec: Double
    public var timestamp: Date

    public init(
        id: String = UUID().uuidString,
        fileName: String,
        direction: TransferDirection,
        peerName: String,
        totalBytes: Int64,
        transferredBytes: Int64,
        state: TransferItemState,
        speedBytesPerSec: Double = 0,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.direction = direction
        self.peerName = peerName
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.state = state
        self.speedBytesPerSec = speedBytesPerSec
        self.timestamp = timestamp
    }

    public var fractionComplete: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(transferredBytes) / Double(totalBytes)
    }
}
