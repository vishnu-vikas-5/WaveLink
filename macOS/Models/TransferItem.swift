import Foundation

public enum TransferDirection: String, Codable {
    case sending
    case receiving
}

public enum TransferItemState: String, Codable {
    case inProgress
    case completed
    case failed
    case cancelled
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
    /// When this run started, and once it ends, how long it took (for the timer and "took m:ss").
    public var startedAt: Date?
    public var tookSecs: Double?
    /// Why it stopped, when it did not finish.
    public var message: String?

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

    /// Elapsed time while running, or the total time once it ended.
    public var elapsedSecs: Double {
        if let t = tookSecs { return t }
        guard let s = startedAt else { return 0 }
        return Date().timeIntervalSince(s)
    }

    /// Estimated time left at the current speed, if it can be told.
    public var secsLeft: Double? {
        guard state == .inProgress, speedBytesPerSec > 0, transferredBytes < totalBytes else { return nil }
        return Double(totalBytes - transferredBytes) / speedBytesPerSec
    }

    public var fractionComplete: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(transferredBytes) / Double(totalBytes)
    }
}

/// "4:12" or "1:02:05".
public func clockText(_ secs: Double) -> String {
    let t = max(0, Int(secs.rounded()))
    let h = t / 3600, m = (t % 3600) / 60, s = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}
