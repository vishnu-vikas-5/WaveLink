import Foundation
import Network
import AppKit
import Combine

struct NtfyAttachment: Codable {
    let name: String?
    let size: Int64?
    let url: String?
}

struct NtfyMessage: Codable {
    let id: String?
    let event: String?
    let title: String?
    let message: String?
    let attachment: NtfyAttachment?
}

@MainActor
public final class RemoteRelayClient: NSObject, ObservableObject, URLSessionDownloadDelegate {
    public static let shared = RemoteRelayClient()

    @Published public private(set) var remoteCode: String = ""
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var statusMessage: String = "Ready for Remote Pairing"

    private var streamTask: Task<Void, Never>?
    private var downloadTasks: [URLSessionDownloadTask: (fileName: String, totalSize: Int64, startTime: Date)] = [:]

    private lazy var downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        return URLSession(configuration: config, delegate: self, delegateQueue: OperationQueue.main)
    }()

    public override init() {
        super.init()
        let initialCode = generateRemoteCode()
        self.remoteCode = initialCode
        self.connectToRelayRoom(code: initialCode)
    }

    public func generateRemoteCode() -> String {
        let number = Int.random(in: 100_000...999_999)
        let str = "\(number)"
        return "\(str.prefix(3))-\(str.suffix(3))"
    }

    public func connectToRelayRoom(code: String) {
        let cleanCode = code.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
        guard cleanCode.count == 6 else { return }

        self.remoteCode = code
        streamTask?.cancel()

        let jsonStreamURLString = "https://ntfy.sh/aetherlink_room_\(cleanCode)/json"
        guard let url = URL(string: jsonStreamURLString) else { return }

        self.isConnected = true
        self.statusMessage = "Connected to Remote Tunnel (\(code))"

        streamTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let (asyncBytes, response) = try await URLSession.shared.bytes(from: url)
                    if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                        for try await line in asyncBytes.lines {
                            if Task.isCancelled { break }
                            let cleanLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cleanLine.isEmpty, let data = cleanLine.data(using: .utf8) {
                                if let ntfyMsg = try? JSONDecoder().decode(NtfyMessage.self, from: data) {
                                    await self?.handleNtfyMessage(ntfyMsg)
                                }
                            }
                        }
                    }
                } catch {
                    print("Remote Relay JSON stream error: \(error.localizedDescription)")
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func handleNtfyMessage(_ msg: NtfyMessage) async {
        guard let attachment = msg.attachment, let urlString = attachment.url, let downloadURL = URL(string: urlString) else { return }

        let fileName = attachment.name ?? "Remote_File"
        let totalSize = attachment.size ?? 1024

        MacTransferManager.shared.serverDidReceiveTransferRequest(
            from: "Remote Device (\(remoteCode))",
            transferId: msg.id ?? UUID().uuidString,
            totalFiles: 1,
            totalSizeBytes: totalSize
        ) { _ in }

        MacTransferManager.shared.serverDidProgressTransfer(
            transferId: "remote_rx",
            fileName: fileName,
            bytesTransferred: 0,
            totalBytes: max(totalSize, 1024),
            speed: 0
        )

        let task = downloadSession.downloadTask(with: downloadURL)
        downloadTasks[task] = (fileName, totalSize, Date())
        task.resume()
    }

    // MARK: - URLSessionDownloadDelegate
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let info = downloadTasks[downloadTask] else { return }

        let elapsed = Date().timeIntervalSince(info.startTime)
        let speed = elapsed > 0 ? Double(totalBytesWritten) / elapsed : 0

        MacTransferManager.shared.serverDidProgressTransfer(
            transferId: "remote_rx",
            fileName: info.fileName,
            bytesTransferred: totalBytesWritten,
            totalBytes: max(info.totalSize, totalBytesWritten),
            speed: speed
        )
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let info = downloadTasks[downloadTask] else { return }
        downloadTasks.removeValue(forKey: downloadTask)

        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!.appendingPathComponent("AetherLink")
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true, attributes: nil)
        let destinationURL = downloadsDir.appendingPathComponent(info.fileName)

        try? FileManager.default.removeItem(at: destinationURL)
        try? FileManager.default.moveItem(at: location, to: destinationURL)

        MacTransferManager.shared.serverDidCompleteTransfer(
            transferId: "remote_rx",
            fileName: info.fileName,
            filePath: destinationURL.path,
            totalBytes: info.totalSize
        )
        NSWorkspace.shared.selectFile(destinationURL.path, inFileViewerRootedAtPath: "")
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error, let downloadTask = task as? URLSessionDownloadTask, let info = downloadTasks[downloadTask] {
            downloadTasks.removeValue(forKey: downloadTask)
            MacTransferManager.shared.serverDidFailTransfer(
                transferId: "remote_rx",
                error: error.localizedDescription
            )
        }
    }
}
