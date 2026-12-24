import Foundation

/// Trusted devices pinned by certificate fingerprint (trust on first use).
public final class V2TrustStore {
    public struct Device: Codable, Equatable { public let deviceId: String; public let deviceName: String; public let fingerprint: String }
    public enum State { case trusted, unknown, identityChanged }

    private let url: URL
    private var devices: [Device]
    private let lock = NSLock()

    public init(url: URL) {
        self.url = url
        devices = (try? JSONDecoder().decode([Device].self, from: Data(contentsOf: url))) ?? []
    }

    public func check(deviceId: String, fingerprint: String) -> State {
        lock.lock(); defer { lock.unlock() }
        if devices.contains(where: { $0.fingerprint == fingerprint }) { return .trusted }
        if devices.contains(where: { $0.deviceId == deviceId }) { return .identityChanged }
        return .unknown
    }

    public func add(_ d: Device) { lock.lock(); devices.removeAll { $0.fingerprint == d.fingerprint }; devices.append(d); save(); lock.unlock() }
    public func remove(fingerprint: String) { lock.lock(); devices.removeAll { $0.fingerprint == fingerprint }; save(); lock.unlock() }
    public var all: [Device] { lock.lock(); defer { lock.unlock() }; return devices }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(devices) { try? d.write(to: url, options: .atomic) }
    }
}
