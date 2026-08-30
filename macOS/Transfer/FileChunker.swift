import Foundation
import CryptoKit

public struct FileChunk {
    public let chunkIndex: Int
    public let offset: Int64
    public let data: Data
    public let sha256Checksum: String
}

public final class FileChunker {
    public static let defaultChunkSize: Int = 32_768 // 32 KiB chunk safely within UInt16 frame payload header limit

    public static func calculateSHA256(for fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: defaultChunkSize) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02hhx", $0) }.joined()
    }

    public static func readChunk(from fileURL: URL, chunkIndex: Int, chunkSize: Int = defaultChunkSize) throws -> FileChunk? {
        let offset = Int64(chunkIndex) * Int64(chunkSize)
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: chunkSize), !data.isEmpty else {
            return nil
        }

        let checksum = SHA256.hash(data: data).map { String(format: "%02hhx", $0) }.joined()
        return FileChunk(chunkIndex: chunkIndex, offset: offset, data: data, sha256Checksum: checksum)
    }
}
