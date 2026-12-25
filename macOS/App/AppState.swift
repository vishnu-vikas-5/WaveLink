import Foundation
import SwiftUI
import Combine

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    @Published public var deviceName: String = Host.current().localizedName ?? "My Mac"
    @Published public var localIP: String = LocalIPAddress.getLocalIP() ?? "127.0.0.1"
    @Published public var startAtLogin: Bool = false
    @Published public var runInMenuBar: Bool = true
    @Published public var autoAcceptFromTrusted: Bool = false
    @Published public var nearbyDevices: [Device] = []
    @Published public var stagedFiles: [URL] = []
    @Published public var activeTransfers: [TransferItem] = []
    @Published public var transferHistory: [TransferItem] = []
    @Published public var isPairingConnected: Bool = false
    @Published public var pairStatusMessage: String? = nil
    @Published public var lastSpeedTestReceived: SpeedTestResult? = nil

    private let speedTestReceiver = SpeedTest()

    private var cancellables = Set<AnyCancellable>()

    public init() {
        setupSubscriptions()
        startLocalServices()
    }

    public func startLocalServices() {
        self.localIP = LocalIPAddress.getLocalIP() ?? "127.0.0.1"
        BonjourDiscoveryManager.shared.startAdvertising(port: 52341)
        BonjourDiscoveryManager.shared.startDiscovery()
        MacTransferServer.shared.start(port: 52341)
        V2Controller.shared.start()
        speedTestReceiver.startReceiver { [weak self] result in
            self?.lastSpeedTestReceived = result
        }
    }

    private func setupSubscriptions() {
        BonjourDiscoveryManager.shared.$discoveredDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] devices in
                var unique: [String: Device] = [:]
                for dev in devices {
                    guard let host = dev.host, !host.isEmpty else { continue }
                    let nameKey = dev.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let hostKey = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                    let matchKey = unique.keys.first { k in k == nameKey || k == hostKey }
                    if let existingKey = matchKey, var existing = unique[existingKey] {
                        if existing.name.contains("Android Device (") || existing.name == existing.host {
                            existing.name = dev.name
                        }
                        unique[existingKey] = existing
                    } else {
                        unique[nameKey] = dev
                    }
                }
                self?.nearbyDevices = Array(unique.values)
            }
            .store(in: &cancellables)

        MacTransferManager.shared.$activeTransfers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items in
                self?.activeTransfers = items
            }
            .store(in: &cancellables)

        MacTransferManager.shared.$transferHistory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] items in
                self?.transferHistory = items
            }
            .store(in: &cancellables)
    }

    public func refreshNetwork() {
        self.localIP = LocalIPAddress.getLocalIP() ?? "127.0.0.1"
        BonjourDiscoveryManager.shared.startDiscovery()
    }

    public func selectedFilesDropped(urls: [URL]) {
        stageFiles(urls)
    }

    public func stageFiles(_ urls: [URL]) {
        self.stagedFiles = urls
        if let targetDevice = nearbyDevices.first {
            sendStagedFilesTo(device: targetDevice)
        }
    }

    public func clearStagedFiles() {
        self.stagedFiles = []
    }

    /// Clears the finished list. Transfers still running stay.
    public func clearAllTransfers() {
        self.activeTransfers.removeAll { $0.state != .inProgress }
        self.transferHistory.removeAll()
        MacTransferManager.shared.clearTransfers()
        TransferHistoryStore.shared.clearHistory()
    }

    public func parseScannedQr(_ content: String) {
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: String? = nil
        var port: Int = 52341

        if clean.hasPrefix("AETHERLINK:") {
            let parts = clean.replacingOccurrences(of: "AETHERLINK:", with: "").components(separatedBy: ";")
            for part in parts {
                let kv = part.components(separatedBy: "=")
                if kv.count == 2 {
                    if kv[0].uppercased() == "HOST" { host = kv[1] }
                    else if kv[0].uppercased() == "PORT" { port = Int(kv[1]) ?? 52341 }
                }
            }
        } else if clean.contains(".") {
            host = clean
        }

        if let validHost = host {
            let dev = Device(
                id: "qr_\(validHost)",
                name: "Android (\(validHost))",
                kind: .android,
                status: .available,
                host: validHost,
                port: port
            )
            if !nearbyDevices.contains(where: { $0.host == validHost }) {
                nearbyDevices.insert(dev, at: 0)
            }
            isPairingConnected = true
            pairStatusMessage = "Connected to \(dev.name)!"

            if !stagedFiles.isEmpty {
                sendStagedFilesTo(device: dev)
            }
        }
    }

    public func addManualDevice(ip: String) {
        let clean = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        let dev = Device(
            id: "manual_\(clean)",
            name: "Android (\(clean))",
            kind: .android,
            status: .available,
            host: clean,
            port: 52341
        )
        if !nearbyDevices.contains(where: { $0.host == clean }) {
            nearbyDevices.insert(dev, at: 0)
        }
        if !stagedFiles.isEmpty {
            sendStagedFilesTo(device: dev)
        }
    }

    public func sendStagedFilesTo(device: Device) {
        guard let host = device.host, !stagedFiles.isEmpty else { return }
        let filesToSend = stagedFiles
        stagedFiles = []

        MacTransferManager.shared.sendFiles(urls: filesToSend, to: host, port: device.port ?? 52341)
    }
}
