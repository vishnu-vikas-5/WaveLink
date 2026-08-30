import Foundation
import Network

public final class MacTransferClient {
    private var connection: NWConnection?
    private var timeoutItem: DispatchWorkItem?

    public init() {}

    public func connect(host: String, port: Int, completion: @escaping (Bool) -> Void) {
        disconnect()

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port)) ?? 52341)
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true

        let conn = NWConnection(to: endpoint, using: parameters)
        self.connection = conn

        var completed = false
        let timer = DispatchWorkItem { [weak self] in
            guard !completed else { return }
            completed = true
            print("MacTransferClient connection timed out to \(host):\(port)")
            self?.disconnect()
            DispatchQueue.main.async { completion(false) }
        }
        self.timeoutItem = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: timer)

        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                guard !completed else { return }
                completed = true
                self?.timeoutItem?.cancel()
                DispatchQueue.main.async { completion(true) }
            case .failed(let err):
                guard !completed else { return }
                completed = true
                self?.timeoutItem?.cancel()
                print("MacTransferClient connection failed: \(err)")
                self?.disconnect()
                DispatchQueue.main.async { completion(false) }
            case .waiting(let err):
                print("MacTransferClient waiting: \(err)")
            default:
                break
            }
        }
        conn.start(queue: .main)
    }

    public func sendFrame(_ frame: Frame, completion: ((Bool) -> Void)? = nil) {
        guard let conn = connection else {
            completion?(false)
            return
        }
        let encoded = frame.encode()
        conn.send(content: encoded, completion: .contentProcessed({ err in
            completion?(err == nil)
        }))
    }

    public func receiveFrame(completion: @escaping (FrameHeader?, Data?) -> Void) {
        guard let conn = connection else {
            completion(nil, nil)
            return
        }

        conn.receive(minimumIncompleteLength: FrameHeader.headerSize, maximumLength: FrameHeader.headerSize) { data, context, isComplete, error in
            guard let data = data, data.count >= FrameHeader.headerSize, let header = FrameHeader.decode(from: data) else {
                completion(nil, nil)
                return
            }

            let payloadSize = Int(header.payloadLength)
            if payloadSize > 0 {
                conn.receive(minimumIncompleteLength: payloadSize, maximumLength: payloadSize) { payloadData, context, isComplete, error in
                    completion(header, payloadData)
                }
            } else {
                completion(header, Data())
            }
        }
    }

    public func disconnect() {
        timeoutItem?.cancel()
        timeoutItem = nil
        connection?.cancel()
        connection = nil
    }
}
