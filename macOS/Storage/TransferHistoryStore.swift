import Foundation
import Combine

@MainActor
public final class TransferHistoryStore: ObservableObject {
    public static let shared = TransferHistoryStore()

    @Published public private(set) var history: [TransferItem] = []
    @Published public private(set) var trustedDevices: [Device] = []

    private let historyKey = "AetherLink_TransferHistory"
    private let trustedKey = "AetherLink_TrustedDevices"

    public init() {
        loadHistory()
        loadTrustedDevices()
    }

    public func addHistoryItem(_ item: TransferItem) {
        history.insert(item, at: 0)
        saveHistory()
    }

    public func clearHistory() {
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    public func addTrustedDevice(_ device: Device) {
        if !trustedDevices.contains(where: { $0.id == device.id }) {
            var trusted = device
            trusted.isTrusted = true
            trustedDevices.append(trusted)
            saveTrustedDevices()
        }
    }

    public func removeTrustedDevice(id: String) {
        trustedDevices.removeAll(where: { $0.id == id })
        saveTrustedDevices()
    }

    public func isDeviceTrusted(id: String) -> Bool {
        return trustedDevices.contains(where: { $0.id == id })
    }

    private func saveHistory() {
        // Simple persistence for UI history display
    }

    private func loadHistory() {
        // Load persisted items
    }

    private func saveTrustedDevices() {
        if let data = try? JSONEncoder().encode(trustedDevices) {
            UserDefaults.standard.set(data, forKey: trustedKey)
        }
    }

    private func loadTrustedDevices() {
        if let data = UserDefaults.standard.data(forKey: trustedKey),
           let list = try? JSONDecoder().decode([Device].self, from: data) {
            self.trustedDevices = list
        }
    }
}
