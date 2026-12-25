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
    /// Hosts currently being sent to over v1 after v2 negotiation said "v1 only".
    private var v2Attempted = Set<String>()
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

        // Protocol v2 first (encrypted, verified, resumable) for plain files; folders and old
        // peers use v1 below. trySendV2 blocks, so it runs off the main thread.
        let plainFiles = urls.allSatisfy { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        if plainFiles && !v2Attempted.contains(host) {
            let v2Id = "v2_\(Int(Date().timeIntervalSince1970))"
            let v2Name = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files"
            let v2Total = scannedItems.reduce(Int64(0)) { $0 + $1.totalSizeBytes }
            let v2Start = Date()
            let v2 = V2Controller.shared
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = v2.trySendV2(urls: urls, host: host, cancelId: v2Id) { durable, total in
                    Task { @MainActor in
                        let el = Date().timeIntervalSince(v2Start)
                        onProgress(TransferItem(id: v2Id, fileName: v2Name, direction: .sending, peerName: device.name,
                                                totalBytes: max(Int64(total), 1024), transferredBytes: Int64(durable),
                                                state: .inProgress, speedBytesPerSec: el > 0 ? Double(durable) / el : 0))
                    }
                }
                Task { @MainActor in
                    switch outcome {
                    case .success(true):
                        onProgress(TransferItem(id: v2Id, fileName: v2Name, direction: .sending, peerName: device.name,
                                                totalBytes: max(v2Total, 1024), transferredBytes: max(v2Total, 1024), state: .completed, speedBytesPerSec: 0))
                        onComplete()
                        self.sendNotification(title: "File Sent", body: "Sent and verified on \(device.name)")
                    case .success(false):
                        // Old v1 app on the other side: send the v1 way.
                        self.v2Attempted.insert(host)
                        self.sendFiles(urls: urls, to: device, onProgress: onProgress, onComplete: onComplete, onFailure: onFailure)
                        self.v2Attempted.remove(host)
                    case .failure(let e) where (e as? V2Error) == .cancelled:
                        let mine = V2Cancels.shared.contains(v2Id)
                        var it = TransferItem(id: v2Id, fileName: v2Name, direction: .sending, peerName: device.name,
                                              totalBytes: max(v2Total, 1024), transferredBytes: 0, state: .cancelled, speedBytesPerSec: 0)
                        it.message = mine ? nil : "The other device cancelled the transfer."
                        onProgress(it)
                        if !mine { v2.notice = it.message }
                    case .failure(let e):
                        var it = TransferItem(id: v2Id, fileName: v2Name, direction: .sending, peerName: device.name,
                                              totalBytes: max(v2Total, 1024), transferredBytes: 0, state: .failed, speedBytesPerSec: 0)
                        it.message = e.localizedDescription
                        onProgress(it)
                        onFailure(e.localizedDescription)
                        v2.notice = e.localizedDescription
                    }
                }
            }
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
        activeTransfers.removeAll { $0.state != .inProgress }
        transferHistory.removeAll()
        TransferHistoryStore.shared.clearHistory()
        delegate?.transferManagerDidUpdateTransfers(active: activeTransfers, history: [])
    }

    /// Bytes already there when a run started (a resume), so the speed counts only this run.
    private var startBytes: [String: Int64] = [:]

    /// Fills in the timer fields: start time, speed when the caller has none, and, once the
    /// transfer ends, the total time and the average speed over the whole run.
    private func stamp(_ item: TransferItem, previous: TransferItem?) -> TransferItem {
        var it = item
        it.startedAt = previous?.startedAt ?? item.startedAt ?? Date()
        if it.state == .inProgress {
            if startBytes[it.id] == nil { startBytes[it.id] = it.transferredBytes }
            if it.speedBytesPerSec <= 0, let s = it.startedAt {
                let el = Date().timeIntervalSince(s)
                if el > 0.5 { it.speedBytesPerSec = Double(it.transferredBytes - (startBytes[it.id] ?? 0)) / el }
            }
            it.tookSecs = nil
        } else {
            if let p = previous, p.totalBytes > it.totalBytes { it.totalBytes = p.totalBytes }
            if it.state == .completed { it.transferredBytes = it.totalBytes }
            let took = Date().timeIntervalSince(it.startedAt ?? Date())
            it.tookSecs = took
            if it.state == .completed, took > 0 {
                it.speedBytesPerSec = Double(it.totalBytes - (startBytes[it.id] ?? 0)) / took
            }
            startBytes[it.id] = nil
            V2Cancels.shared.remove(it.id)
        }
        return it
    }

    /// Stops a running transfer. The other device is told and the partial files are deleted.
    public func cancel(id: String) {
        if id.hasPrefix("web-") {
            // An iPhone (browser page) upload: the page server deletes what arrived and tells the page.
            V2Controller.shared.cancelWebUpload(name: String(id.dropFirst(4)))
            serverDidCancelTransfer(transferId: id, byOther: false)
            return
        }
        // Encrypted (v2) transfers stop on their next chunk; older 1.x transfers cannot be stopped yet.
        V2Cancels.shared.add(id)
    }

    public func serverDidCancelTransfer(transferId: String, byOther: Bool) {
        guard let cur = activeTransfers.first(where: { $0.id == transferId }) else { return }
        var it = cur
        it.state = .cancelled
        it.message = byOther ? "The other device cancelled the transfer." : nil
        completeActiveTransfer(stamp(it, previous: cur))
    }

    /// A receive that stopped with a problem: move it out of the running list.
    public func serverDidEndTransfer(transferId: String, message: String) {
        guard let cur = activeTransfers.first(where: { $0.id == transferId }) else { return }
        var it = cur
        it.state = .failed
        it.message = message
        completeActiveTransfer(stamp(it, previous: cur))
    }

    private func updateActiveTransfer(_ raw: TransferItem) {
        let previous = activeTransfers.first(where: { $0.id == raw.id })
        let item = stamp(raw, previous: previous)
        if let index = activeTransfers.firstIndex(where: { $0.id == item.id }) {
            activeTransfers[index] = item
        } else {
            activeTransfers.append(item)
        }
        delegate?.transferManagerDidUpdateTransfers(active: activeTransfers, history: transferHistory)
    }

    private func completeActiveTransfer(_ raw: TransferItem) {
        let item = raw.tookSecs == nil ? stamp(raw, previous: activeTransfers.first(where: { $0.id == raw.id })) : raw
        activeTransfers.removeAll { $0.id == item.id }
        transferHistory.insert(item, at: 0)
        delegate?.transferManagerDidUpdateTransfers(active: activeTransfers, history: transferHistory)
    }
}
