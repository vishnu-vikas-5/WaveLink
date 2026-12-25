import Foundation
import Network
import Security
import CryptoKit

public enum V2Error: Error, LocalizedError, Equatable {
    case closed, timeout, protocolError(String), refused(code: String, message: String)
    case pairing(String), noSpace(needed: UInt64, free: UInt64), io(String)
    /// Stopped on purpose (this device's Cancel button, or the other device's).
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .closed: return "The connection closed."
        case .timeout: return "The other device stopped answering."
        case .protocolError(let m): return "Protocol error: \(m)"
        case .refused(_, let m): return m
        case .pairing(let m): return m
        case .noSpace(let n, let f):
            return String(format: "Not enough free space. This transfer needs %.1f GB (including a safety margin) and %.1f GB is free. Free up space and send again.", Double(n) / 1e9, Double(f) / 1e9)
        case .io(let m): return m
        case .cancelled: return "Cancelled."
        }
    }
}

/// TLS 1.3 parameters for v2: mutual certificates, ALPN wavelink/2, any certificate accepted
/// during the handshake (the handshake signature is still checked); trust by fingerprint later.
enum V2TLS {
    static let alpn = "wavelink/2"

    static func parameters(identity: V2Identity) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let o = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(o, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(o, alpn)
        if let sid = sec_identity_create(identity.identity) { sec_protocol_options_set_local_identity(o, sid) }
        sec_protocol_options_set_peer_authentication_required(o, true)
        // Accept any certificate here (there is no CA); trust is decided by fingerprint afterwards.
        sec_protocol_options_set_verify_block(o, { _, _, complete in complete(true) }, DispatchQueue(label: "wavelink.v2.verify"))
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = true
        return p
    }
}

/// A framed v2 connection with blocking helpers, used from worker threads (never the main thread).
public final class V2Conn {
    let conn: NWConnection
    private let queue = DispatchQueue(label: "wavelink.v2.conn")
    private var peerCertDER: Data?
    private let inFlight = DispatchSemaphore(value: 8)
    private var sendError: Error?
    private let lock = NSLock()

    public var peerFingerprint: Data { Data(SHA256.hash(data: peerCertDER ?? Data())) }
    public var peerFingerprintHex: String { V2Wire.hex(peerFingerprint) }

    /// Server side: `peerCert` was already captured by the listener's verify block.
    init(connection: NWConnection, peerCert: Data?) {
        conn = connection
        peerCertDER = peerCert
    }

    public static func connect(host: String, port: UInt16, identity: V2Identity, timeout: TimeInterval = 8) throws -> V2Conn {
        let nw = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: V2TLS.parameters(identity: identity))
        let c = V2Conn(connection: nw, peerCert: nil)
        try c.startAndWait(timeout: timeout)
        return c
    }

    func startAndWait(timeout: TimeInterval) throws {
        let ready = DispatchSemaphore(value: 0)
        var failed: Error?
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let e), .waiting(let e): failed = e; ready.signal()
            case .cancelled: failed = V2Error.closed; ready.signal()
            default: break
            }
        }
        conn.start(queue: queue)
        if ready.wait(timeout: .now() + timeout) == .timedOut { conn.cancel(); throw V2Error.timeout }
        conn.stateUpdateHandler = nil
        if let e = failed { conn.cancel(); throw V2Error.io("Could not connect: \(e.localizedDescription)") }
        guard let meta = conn.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            conn.cancel(); throw V2Error.protocolError("no TLS")
        }
        let sm = meta.securityProtocolMetadata
        if let proto = sec_protocol_metadata_get_negotiated_protocol(sm), String(cString: proto) == V2TLS.alpn {} else {
            conn.cancel(); throw V2Error.protocolError("peer did not agree on wavelink/2")
        }
        var first: Data?
        _ = sec_protocol_metadata_access_peer_certificate_chain(sm) { cert in
            if first == nil { first = SecCertificateCopyData(sec_certificate_copy_ref(cert).takeRetainedValue()) as Data }
        }
        guard let peer = first else { conn.cancel(); throw V2Error.protocolError("peer sent no certificate") }
        peerCertDER = peer
    }

    /// Sends one frame. Up to 8 sends may be in flight so the pipe stays full.
    public func send(_ type: UInt8, _ parts: [Data] = []) throws {
        lock.lock(); let e = sendError; lock.unlock()
        if let e = e { throw e }
        var frame = V2Wire.header(type: type, length: parts.reduce(0) { $0 + $1.count })
        for p in parts { frame.append(p) }
        inFlight.wait()
        conn.send(content: frame, completion: .contentProcessed { [weak self] err in
            if let err = err { self?.lock.lock(); self?.sendError = V2Error.io(err.localizedDescription); self?.lock.unlock() }
            self?.inFlight.signal()
        })
    }

    public func sendJSON(_ type: UInt8, _ obj: [String: Any]) throws {
        try send(type, [try JSONSerialization.data(withJSONObject: obj)])
    }

    public func error(_ code: String, _ message: String) { try? sendJSON(V2Wire.error, ["code": code, "message": message]) }

    func recvExact(_ n: Int, timeout: TimeInterval) throws -> Data {
        if n == 0 { return Data() }
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        var err: Error?
        conn.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, complete, e in
            if let d = data, d.count == n { out = d } else if let e = e { err = V2Error.io(e.localizedDescription) } else if complete { err = V2Error.closed } else { err = V2Error.closed }
            sem.signal()
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut { conn.cancel(); throw V2Error.timeout }
        if let e = err { throw e }
        return out!
    }

    public func recv(timeout: TimeInterval = 30) throws -> (type: UInt8, payload: Data) {
        let h = try recvExact(V2Wire.headerLen, timeout: timeout)
        let (t, len) = try V2Wire.decodeHeader(h)
        return (t, try recvExact(len, timeout: timeout))
    }

    public func close() { conn.cancel() }
}

func jsonObject(_ d: Data) throws -> [String: Any] {
    guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw V2Error.protocolError("bad JSON") }
    return o
}

func u64(_ v: Any?) -> UInt64 { (v as? NSNumber)?.uint64Value ?? 0 }
func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

func ranges(_ v: Any?) -> [[UInt64]] {
    ((v as? [[Any]]) ?? []).map { [u64($0.first), u64($0.last)] }
}
