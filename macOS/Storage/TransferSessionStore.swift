import Foundation

public struct PersistedTransferSession: Codable {
    public let transferId: String
    public let fileId: String
    public let name: String
    public let relativePath: String
    public let totalSizeBytes: Int64
    public let totalChunks: Int
    public let sha256Hash: String
    public var completedChunks: Set<Int>
    public var lastUpdated: Date

    public var isComplete: Bool {
        return completedChunks.count == totalChunks
    }
}

public final class TransferSessionStore {
    public static let shared = TransferSessionStore()
    private let fileManager = FileManager.default
    private let storageURL: URL

    public init() {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.storageURL = appSupport.appendingPathComponent("AetherLink/sessions", isDirectory: true)
        try? fileManager.createDirectory(at: storageURL, withIntermediateDirectories: true, attributes: nil)
    }

    private func fileURL(for transferId: String, fileId: String) -> URL {
        return storageURL.appendingPathComponent("\(transferId)_\(fileId).json")
    }

    public func saveSession(_ session: PersistedTransferSession) {
        let url = fileURL(for: session.transferId, fileId: session.fileId)
        if let data = try? JSONEncoder().encode(session) {
            try? data.write(to: url)
        }
    }

    public func loadSession(transferId: String, fileId: String) -> PersistedTransferSession? {
        let url = fileURL(for: transferId, fileId: fileId)
        guard let data = try? Data(contentsOf: url),
              let session = try? JSONDecoder().decode(PersistedTransferSession.self, from: data) else {
            return nil
        }
        return session
    }

    public func markChunkCompleted(transferId: String, fileId: String, chunkIndex: Int, totalChunks: Int, name: String, relativePath: String, totalSizeBytes: Int64, sha256Hash: String) {
        var session = loadSession(transferId: transferId, fileId: fileId) ?? PersistedTransferSession(
            transferId: transferId,
            fileId: fileId,
            name: name,
            relativePath: relativePath,
            totalSizeBytes: totalSizeBytes,
            totalChunks: totalChunks,
            sha256Hash: sha256Hash,
            completedChunks: [],
            lastUpdated: Date()
        )
        session.completedChunks.insert(chunkIndex)
        session.lastUpdated = Date()
        saveSession(session)
    }

    public func getMissingChunks(transferId: String, fileId: String, totalChunks: Int) -> [Int] {
        guard let session = loadSession(transferId: transferId, fileId: fileId) else {
            return Array(0..<totalChunks)
        }
        return (0..<totalChunks).filter { !session.completedChunks.contains($0) }
    }

    public func removeSession(transferId: String, fileId: String) {
        let url = fileURL(for: transferId, fileId: fileId)
        try? fileManager.removeItem(at: url)
    }
}
