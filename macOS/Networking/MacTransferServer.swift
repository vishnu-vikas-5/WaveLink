import Foundation
import Network
import Combine
import AppKit

public protocol MacTransferServerDelegate: AnyObject {
    func serverDidReceiveTransferRequest(from deviceName: String, transferId: String, totalFiles: Int, totalSizeBytes: Int64, acceptHandler: @escaping (Bool) -> Void)
    func serverDidProgressTransfer(transferId: String, fileName: String, bytesTransferred: Int64, totalBytes: Int64, speed: Double)
    func serverDidCompleteTransfer(transferId: String, fileName: String, filePath: String, totalBytes: Int64)
    func serverDidFailTransfer(transferId: String, error: String)
}

public final class MacTransferServer {
    public static let shared = MacTransferServer()

    private var listener: NWListener?
    private var activeConnections: [NWConnection] = []
    public weak var delegate: MacTransferServerDelegate?
    public let deviceId: String
    public var deviceName: String

    // Map each TCP connection (ObjectIdentifier) to its own isolated file download session
    private var activeDownloads: [ObjectIdentifier: (transferId: String, fileHandle: FileHandle, url: URL, fileName: String, totalSize: Int64, bytesReceived: Int64, startTime: Date)] = [:]

    public var downloadsDirectory: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let target = downloads.appendingPathComponent("Wavelink", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: nil)
        return target
    }

    public init(deviceId: String = UUID().uuidString, deviceName: String = Host.current().localizedName ?? "MacBook Pro") {
        self.deviceId = deviceId
        self.deviceName = deviceName
    }

    public func start(port: UInt16 = 52341) {
        guard listener == nil else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true

            let newListener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
            // TXT pv=2/p2 tells v2 senders where the encrypted v2 port is; v1 peers ignore it.
            let txt = NWTXTRecord(["name": deviceName, "kind": "mac", "pv": "2", "p2": String(V2Controller.v2Port), "id": deviceId])
            newListener.service = NWListener.Service(name: deviceName, type: "_vtransfer._tcp", txtRecord: txt.data)

            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    print("MacTransferServer ready on port \(port) & advertising via Bonjour (_vtransfer._tcp)")
                case .failed(let error):
                    print("MacTransferServer failed: \(error)")
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            newListener.start(queue: .main)
            self.listener = newListener
        } catch {
            print("MacTransferServer start error: \(error)")
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for conn in activeConnections {
            conn.cancel()
        }
        activeConnections.removeAll()
        activeDownloads.removeAll()
    }

    private func handleNewConnection(_ connection: NWConnection) {
        activeConnections.append(connection)
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.removeConnection(connection)
            } else if case .cancelled = state {
                self?.removeConnection(connection)
            }
        }
        connection.start(queue: .main)
        readStream(from: connection, buffer: Data())
    }

    private func removeConnection(_ connection: NWConnection) {
        let connId = ObjectIdentifier(connection)
        if let info = activeDownloads[connId] {
            try? info.fileHandle.close()
            activeDownloads.removeValue(forKey: connId)
        }
        activeConnections.removeAll { $0 === connection }
    }

    private func readStream(from connection: NWConnection, buffer: Data) {
        var localBuffer = buffer
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, context, isComplete, error in
            guard let self = self else { return }

            if let data = data, !data.isEmpty {
                localBuffer.append(data)
                localBuffer = self.processBuffer(localBuffer, connection: connection)
            }

            if error != nil || isComplete {
                self.removeConnection(connection)
                return
            }

            self.readStream(from: connection, buffer: localBuffer)
        }
    }

    private func processBuffer(_ buffer: Data, connection: NWConnection) -> Data {
        var data = buffer

        while data.count >= FrameHeader.headerSize {
            let headerData = Data(data.prefix(FrameHeader.headerSize))
            guard let header = FrameHeader.decode(from: headerData) else {
                data.removeFirst(1)
                continue
            }

            let totalFrameSize = FrameHeader.headerSize + Int(header.payloadLength)
            if data.count < totalFrameSize {
                break
            }

            let frameData = Data(data.prefix(totalFrameSize))
            let payloadData = Data(frameData.dropFirst(FrameHeader.headerSize))
            data.removeFirst(totalFrameSize)

            self.processFrame(header: header, payload: payloadData, connection: connection)
        }

        return Data(data)
    }

    private func processFrame(header: FrameHeader, payload: Data, connection: NWConnection) {
        let decoder = JSONDecoder()
        let connId = ObjectIdentifier(connection)

        switch header.messageType {
        case .hello:
            // Version negotiation (protocol-v2.md section 2): v1 frame, says where v2 is.
            let reply: [String: Any] = ["deviceId": deviceId, "deviceName": deviceName, "deviceType": "mac",
                                        "protocolVersion": 2, "capabilities": ["file-transfer", "resume"],
                                        "v2Port": Int(V2Controller.v2Port)]
            if let body = try? JSONSerialization.data(withJSONObject: reply) {
                sendFrame(Frame(messageType: .hello, payload: body), on: connection)
            }

        case .transferReq:
            if let req = try? decoder.decode(TransferRequestPayload.self, from: payload) {
                let resp = TransferResponsePayload(transferId: req.transferId, accepted: true)
                if let respData = try? JSONEncoder().encode(resp) {
                    let respFrame = Frame(messageType: .transferResp, payload: respData)
                    sendFrame(respFrame, on: connection)
                }
                DispatchQueue.main.async {
                    self.delegate?.serverDidReceiveTransferRequest(
                        from: "Android Device",
                        transferId: req.transferId,
                        totalFiles: req.totalFiles,
                        totalSizeBytes: req.totalSizeBytes
                    ) { _ in }
                }
            }

        case .fileMeta:
            if let meta = try? decoder.decode(FileMetadataPayload.self, from: payload) {
                let fileURL = downloadsDirectory.appendingPathComponent(meta.name)
                FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: nil)
                if let handle = try? FileHandle(forWritingTo: fileURL) {
                    activeDownloads[connId] = (meta.transferId, handle, fileURL, meta.name, meta.totalSizeBytes, 0, Date())
                    DispatchQueue.main.async {
                        self.delegate?.serverDidProgressTransfer(
                            transferId: meta.transferId,
                            fileName: meta.name,
                            bytesTransferred: 0,
                            totalBytes: max(meta.totalSizeBytes, 1024),
                            speed: 0
                        )
                    }
                }
            }

        case .fileChunk:
            if var info = activeDownloads[connId] {
                info.fileHandle.write(payload)
                info.bytesReceived += Int64(payload.count)
                activeDownloads[connId] = info

                let elapsed = Date().timeIntervalSince(info.startTime)
                let speed = elapsed > 0 ? Double(info.bytesReceived) / elapsed : 0

                DispatchQueue.main.async {
                    self.delegate?.serverDidProgressTransfer(
                        transferId: info.transferId,
                        fileName: info.fileName,
                        bytesTransferred: info.bytesReceived,
                        totalBytes: max(info.totalSize, info.bytesReceived),
                        speed: speed
                    )
                }
            }

        case .transferDone:
            if let info = activeDownloads[connId] {
                try? info.fileHandle.close()
                activeDownloads.removeValue(forKey: connId)

                let ackFrame = Frame(messageType: .transferDoneAck, payload: Data())
                sendFrame(ackFrame, on: connection)

                DispatchQueue.main.async {
                    self.delegate?.serverDidCompleteTransfer(
                        transferId: info.transferId,
                        fileName: info.fileName,
                        filePath: info.url.path,
                        totalBytes: max(info.bytesReceived, info.totalSize)
                    )
                    NSWorkspace.shared.selectFile(info.url.path, inFileViewerRootedAtPath: "")
                }
            }

        default:
            break
        }
    }

    private func sendFrame(_ frame: Frame, on connection: NWConnection) {
        let bytes = frame.encode()
        connection.send(content: bytes, completion: .idempotent)
    }
}
