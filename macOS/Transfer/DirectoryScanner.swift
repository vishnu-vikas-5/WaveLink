import Foundation

public struct ScannedFileItem {
    public let url: URL
    public let relativePath: String
    public let totalSizeBytes: Int64
    public let isDirectory: Bool
}

public final class DirectoryScanner {
    public static func scan(urls: [URL]) -> [ScannedFileItem] {
        var items: [ScannedFileItem] = []
        let fileManager = FileManager.default

        for rootURL in urls {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDir) else { continue }

            if isDir.boolValue {
                let enumerator = fileManager.enumerator(at: rootURL, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [.skipsHiddenFiles])
                let baseFolder = rootURL.lastPathComponent

                while let fileURL = enumerator?.nextObject() as? URL {
                    let relative = baseFolder + "/" + fileURL.path.replacingOccurrences(of: rootURL.path + "/", with: "")
                    var subIsDir: ObjCBool = false
                    fileManager.fileExists(atPath: fileURL.path, isDirectory: &subIsDir)

                    let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    items.append(ScannedFileItem(
                        url: fileURL,
                        relativePath: relative,
                        totalSizeBytes: Int64(size),
                        isDirectory: subIsDir.boolValue
                    ))
                }
            } else {
                let size = (try? rootURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                items.append(ScannedFileItem(
                    url: rootURL,
                    relativePath: rootURL.lastPathComponent,
                    totalSizeBytes: Int64(size),
                    isDirectory: false
                ))
            }
        }
        return items
    }
}
