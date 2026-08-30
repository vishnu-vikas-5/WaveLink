import Foundation
import Combine
import UserNotifications

public protocol MacTransferManagerDelegate: AnyObject {
    func transferManagerDidUpdateTransfers(active: [TransferItem], history: [TransferItem])
    func transferManagerDidFailTransfer(item: TransferItem, error: String)
}

@MainActor
public final class MacTransferManager: ObservableObject, MacTransferServerDelegate {
    public static let shared = MacTransferManager()

    @Published public private(set) var activeTransfers: [TransferItem] = []
    @Published public private(set) var transferHistory: [TransferItem] = []

    public weak var delegate: MacTransferManagerDelegate?

    private let client = MacTransferClient()
    private var cancellables = Set<AnyCancellable>()

    private init() {
        MacTransferServer.shared.delegate = self
    }

    // MARK: - Server Delegate Methods
    public func serverDidReceiveTransferRequest(from deviceName: String, transferId: String, totalFiles: Int, totalSizeBytes: Int64, acceptHandler: @escaping (Bool) -> Void) {
        acceptHandler(true)
        let item = TransferItem(
            id: transferId,
            fileName: "Incoming Transfer (\(totalFiles) files)",
            direction: .receiving,
            peerName: deviceName,
            totalBytes: max(totalSizeBytes, 1024),
            transferredBytes: 0,
            state: .inProgress,
            speedBytesPerSec: 0
        )
        updateActiveTransfer(item)
    }

    public func serverDidProgressTransfer(transferId: String, fileName: String, bytesTransferred: Int64, totalBytes: Int64, speed: Double) {
        let item = TransferItem(
            id: transferId,
            fileName: fileName,
            direction: .receiving,
            peerName: "Android Device",
            totalBytes: max(totalBytes, 1024),
            transferredBytes: bytesTransferred,
            state: .inProgress,
            speedBytesPerSec: speed
        )
        updateActiveTransfer(item)
    }

    public func serverDidCompleteTransfer(transferId: String, fileName: String, filePath: String, totalBytes: Int64) {
        let item = TransferItem(
            id: transferId,
            fileName: fileName,
            direction: .receiving,
            peerName: "Android Device",
            totalBytes: max(totalBytes, 1024),
            transferredBytes: max(totalBytes, 1024),
            state: .completed,
            speedBytesPerSec: 0
        )
        completeActiveTransfer(item)
        sendNotification(title: "File Received", body: "Received \(fileName) in Downloads/Wavelink")
    }

    public func serverDidFailTransfer(transferId: String, error: String) {
        let item = TransferItem(
            id: transferId,
            fileName: "Transfer Failed",
            direction: .receiving,
            peerName: "Android Device",
            totalBytes: 1024,
            transferredBytes: 0,
            state: .failed,
            speedBytesPerSec: 0
        )
        delegate?.transferManagerDidFailTransfer(item: item, error: error)
        sendNotification(title: "Transfer Failed", body: error)
    }

    // MARK: - Client Sending Methods
    public func sendFiles(urls: [URL], to host: String, port: Int) {
        let device = Device(
            id: "target_\(host)",
            name: "Android (\(host))",
            kind: .android,
            status: .available,
            host: host,
            port: port
        )
        sendFiles(urls: urls, to: device, onProgress: { [weak self] item in
            self?.updateActiveTransfer(item)
        }, onComplete: {
            print("Transfer completed")
        }, onFailure: { error in
            print("Transfer failed: \(error)")
        })
    }

    public func sendFiles(urls: [URL], to device: Device, onProgress: @escaping (TransferItem) -> Void, onComplete: @escaping () -> Void, onFailure: @escaping (String) -> Void) {
        guard let host = device.host, let port = device.port else {
            onFailure("Device address not resolved")
            return
        }

        let scannedItems = DirectoryScanner.scan(urls: urls)
        guard !scannedItems.isEmpty else {
            onFailure("No valid files to send")
            return
        }

        let totalSize: Int64 = scannedItems.reduce(0) { $0 + $1.totalSizeBytes }
        let transferId = "tr_\(Int(Date().timeIntervalSince1970))"
        let fileName = scannedItems.count == 1 ? scannedItems[0].relativePath : "\(scannedItems.count) items (\(scannedItems[0].relativePath))"

        let baseItem = TransferItem(
            id: transferId,
            fileName: fileName,
            direction: .sending,
            peerName: device.name,
            totalBytes: max(totalSize, 1024),
            transferredBytes: 0,
            state: .inProgress,
            speedBytesPerSec: 0
        )
        onProgress(baseItem)

        client.connect(host: host, port: port) { [weak self] connected in
            guard connected else {
                var failedItem = baseItem
                failedItem.state = .failed
                onProgress(failedItem)
                onFailure("Could not connect to \(host):\(port)")
                return
            }

            let req = TransferRequestPayload(transferId: transferId, totalFiles: scannedItems.count, totalSizeBytes: totalSize)
            guard let reqData = try? JSONEncoder().encode(req) else { return }
            let reqFrame = Frame(messageType: .transferReq, payload: reqData)
            self?.client.sendFrame(reqFrame)

            let startTime = Date()
            var totalBytesSent: Int64 = 0
            var lastProgressUpdateMs: Double = 0

            DispatchQueue.global(qos: .userInitiated).async {
                for item in scannedItems {
                    let fileId = UUID().uuidString
                    let hash = (try? FileChunker.calculateSHA256(for: item.url)) ?? ""
                    let totalChunks = Int(ceil(Double(item.totalSizeBytes) / Double(FileChunker.defaultChunkSize)))

                    let meta = FileMetadataPayload(
                        transferId: transferId,
                        fileId: fileId,
                        name: item.relativePath,
                        relativePath: item.relativePath,
                        totalSizeBytes: item.totalSizeBytes,
                        chunkSize: FileChunker.defaultChunkSize,
                        totalChunks: max(totalChunks, 1),
                        sha256Hash: hash
                    )
                    guard let metaData = try? JSONEncoder().encode(meta) else { continue }
                    let metaFrame = Frame(messageType: .fileMeta, payload: metaData)
                    self?.client.sendFrame(metaFrame)

                    let chunks = max(totalChunks, 1)
                    for index in 0..<chunks {
                        if let chunk = try? FileChunker.readChunk(from: item.url, chunkIndex: index, chunkSize: FileChunker.defaultChunkSize) {
                            let chunkFrame = Frame(messageType: .fileChunk, payload: chunk.data)
                            self?.client.sendFrame(chunkFrame)

                            // Pacing delay (1.5ms per 64KB = ~42 MB/s max flow speed matching mobile hardware)
                            usleep(1500)

                            totalBytesSent += Int64(chunk.data.count)
                            let elapsed = Date().timeIntervalSince(startTime)
                            let currentSpeed = elapsed > 0 ? Double(totalBytesSent) / elapsed : 0

                            let nowMs = Date().timeIntervalSince1970 * 1000
                            if nowMs - lastProgressUpdateMs > 150 || totalBytesSent == totalSize {
                                lastProgressUpdateMs = nowMs
                                let currentSent = totalBytesSent
                                DispatchQueue.main.async {
                                    var updated = baseItem
                                    updated.transferredBytes = currentSent
                                    updated.speedBytesPerSec = currentSpeed
                                    onProgress(updated)
                                }
                            }
                        }
                    }
                }

                let doneFrame = Frame(messageType: .transferDone, payload: Data())
                self?.client.sendFrame(doneFrame)

                // Wait for Android to respond with TRANSFER_DONE_ACK before closing socket
                self?.client.receiveFrame { header, payload in
                    DispatchQueue.main.async {
                        var completedItem = baseItem
                        completedItem.state = .completed
                        completedItem.transferredBytes = completedItem.totalBytes
                        onProgress(completedItem)
                        onComplete()
                        self?.sendNotification(title: "File Sent Successfully", body: "Sent \(completedItem.fileName) to \(completedItem.peerName)")
                        self?.client.disconnect()
                    }
                }
            }
        }
    }

    private func sendNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "wavelink_mac_\(UUID().uuidString)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("Failed to add macOS notification: \(error)")
            }
        }
    }

    public func clearTransfers() {
        activeTransfers.removeAll()
        transferHistory.removeAll()
        TransferHistoryStore.shared.clearHistory()
        delegate?.transferManagerDidUpdateTransfers(active: [], history: [])
    }

    private func updateActiveTransfer(_ item: TransferItem) {
        if let index = activeTransfers.firstIndex(where: { $0.id == item.id }) {
            activeTransfers[index] = item
        } else {
            activeTransfers.append(item)
        }
        delegate?.transferManagerDidUpdateTransfers(active: activeTransfers, history: transferHistory)
    }

    private func completeActiveTransfer(_ item: TransferItem) {
        activeTransfers.removeAll { $0.id == item.id }
        transferHistory.insert(item, at: 0)
        delegate?.transferManagerDidUpdateTransfers(active: activeTransfers, history: transferHistory)
    }
}
