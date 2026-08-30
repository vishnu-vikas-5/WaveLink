import Foundation
import Network
import AppKit

public protocol MacHttpServerDelegate: AnyObject {
    func serverDidProgressTransfer(fileName: String, bytesTransferred: Int64, totalBytes: Int64, speed: Double)
    func serverDidCompleteTransfer(fileName: String, filePath: String)
    func serverDidFailTransfer(fileName: String, error: String)
}

public final class MacHttpServer {
    private var listener: NWListener?
    public weak var delegate: MacHttpServerDelegate?

    public var downloadsDirectory: URL {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        let target = downloads.appendingPathComponent("AetherLink", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: nil)
        return target
    }

    public init() {}

    public func start(port: UInt16 = 52341) throws {
        guard listener == nil else { return }

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true

        let newListener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)

        let metadata: [String: String] = [
            "name": Host.current().localizedName ?? "MacBook",
            "kind": "mac",
            "pv": "1",
            "id": "mac_\(LocalIPAddress.getLocalIP() ?? "127.0.0.1")"
        ]
        let txtRecord = NWTXTRecord(metadata)
        newListener.service = NWListener.Service(
            name: Host.current().localizedName ?? "MacBook",
            type: "_vtransfer._tcp",
            txtRecord: txtRecord.data
        )

        newListener.newConnectionHandler = { [weak self] connection in
            self?.handleConnection(connection)
        }

        newListener.stateUpdateHandler = { state in
            if case .ready = state {
                print("MacHttpServer listening on port \(port)")
            }
        }

        self.listener = newListener
        newListener.start(queue: .main)
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: .main)
        readHttpRequest(on: connection)
    }

    private func readHttpRequest(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self = self, let data = data, !data.isEmpty else {
                connection.cancel()
                return
            }

            if let requestString = String(data: data, encoding: .isoLatin1) {
                if requestString.hasPrefix("POST /send") {
                    self.parseAndReceiveFile(requestData: data, requestHeaderString: requestString, connection: connection)
                } else if requestString.hasPrefix("GET /hello") {
                    let response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                    connection.send(content: response.data(using: .utf8), completion: .contentProcessed({ _ in
                        connection.cancel()
                    }))
                } else {
                    let response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                    connection.send(content: response.data(using: .utf8), completion: .contentProcessed({ _ in
                        connection.cancel()
                    }))
                }
            }
        }
    }

    private func parseAndReceiveFile(requestData: Data, requestHeaderString: String, connection: NWConnection) {
        guard let headerEndRange = requestData.range(of: Data("\r\n\r\n".utf8)) else {
            connection.cancel()
            return
        }

        let headerData = requestData.subdata(in: 0..<headerEndRange.lowerBound)
        let bodyInitialData = requestData.subdata(in: headerEndRange.upperBound..<requestData.count)

        var fileName = "Received_File"
        var fileSize: Int64 = 0

        let headerLines = (String(data: headerData, encoding: .utf8) ?? "").components(separatedBy: "\r\n")
        for line in headerLines {
            let lower = line.lowercased()
            if lower.hasPrefix("x-file-name:") {
                let val = line.dropFirst("x-file-name:".count).trimmingCharacters(in: .whitespaces)
                if let decoded = val.removingPercentEncoding {
                    fileName = decoded
                } else {
                    fileName = val
                }
            } else if lower.hasPrefix("x-file-size:") {
                let val = line.dropFirst("x-file-size:".count).trimmingCharacters(in: .whitespaces)
                fileSize = Int64(val) ?? 0
            } else if lower.hasPrefix("content-length:") && fileSize == 0 {
                let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                fileSize = Int64(val) ?? 0
            }
        }

        let fileURL = downloadsDirectory.appendingPathComponent(fileName)
        FileManager.default.createFile(atPath: fileURL.path, contents: nil, attributes: nil)

        guard let fileHandle = try? FileHandle(forWritingTo: fileURL) else {
            connection.cancel()
            return
        }

        var totalBytesReceived: Int64 = 0
        if !bodyInitialData.isEmpty {
            fileHandle.write(bodyInitialData)
            totalBytesReceived += Int64(bodyInitialData.count)
        }

        let startTime = Date()

        func readMore() {
            if fileSize > 0 && totalBytesReceived >= fileSize {
                try? fileHandle.close()
                let response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                connection.send(content: response.data(using: .utf8), completion: .contentProcessed({ _ in
                    connection.cancel()
                }))
                DispatchQueue.main.async { [weak self] in
                    self?.delegate?.serverDidCompleteTransfer(fileName: fileName, filePath: fileURL.path)
                    NSWorkspace.shared.selectFile(fileURL.path, inFileViewerRootedAtPath: "")
                }
                return
            }

            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self = self else { return }

                if let data = data, !data.isEmpty {
                    fileHandle.write(data)
                    totalBytesReceived += Int64(data.count)

                    let elapsed = Date().timeIntervalSince(startTime)
                    let speed = elapsed > 0 ? Double(totalBytesReceived) / elapsed : 0

                    DispatchQueue.main.async {
                        self.delegate?.serverDidProgressTransfer(fileName: fileName, bytesTransferred: totalBytesReceived, totalBytes: max(fileSize, totalBytesReceived), speed: speed)
                    }

                    readMore()
                } else if isComplete || error != nil {
                    try? fileHandle.close()
                    let response = "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"
                    connection.send(content: response.data(using: .utf8), completion: .contentProcessed({ _ in
                        connection.cancel()
                    }))
                    DispatchQueue.main.async {
                        self.delegate?.serverDidCompleteTransfer(fileName: fileName, filePath: fileURL.path)
                        NSWorkspace.shared.selectFile(fileURL.path, inFileViewerRootedAtPath: "")
                    }
                }
            }
        }

        readMore()
    }
}
