import Foundation
import CryptoKit

public final class FileAssembler {
    public static func writeChunk(data: Data, to destinationURL: URL, offset: Int64, checksum: String) throws -> Bool {
        let actualChecksum = SHA256.hash(data: data).map { String(format: "%02hhx", $0) }.joined()
        guard actualChecksum == checksum else {
            print("Checksum mismatch! Expected \(checksum), got \(actualChecksum)")
            return false
        }

        let fileManager = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parentDir.path) {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: nil)
        }

        if !fileManager.fileExists(atPath: destinationURL.path) {
            fileManager.createFile(atPath: destinationURL.path, contents: nil, attributes: nil)
        }

        let handle = try FileHandle(forWritingTo: destinationURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
        return true
    }

    public static func verifyFile(at destinationURL: URL, expectedSHA256: String) throws -> Bool {
        let actualSHA256 = try FileChunker.calculateSHA256(for: destinationURL)
        return actualSHA256 == expectedSHA256
    }
}
