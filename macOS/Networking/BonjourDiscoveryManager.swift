import Foundation
import Network
import Combine

@MainActor
public final class BonjourDiscoveryManager: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    public static let shared = BonjourDiscoveryManager()
    public static let serviceType = "_vtransfer._tcp."

    @Published public private(set) var discoveredDevices: [Device] = []
    @Published public private(set) var isSearching: Bool = false

    private var browser: NWBrowser?
    private var netServiceBrowser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []
    private var deviceMap: [String: Device] = [:]
    private var probeTimer: Timer?
    private var udpListener: NWListener?
    public let deviceId: String

    public init(deviceId: String = UUID().uuidString) {
        self.deviceId = deviceId
        super.init()
        loadSavedDevices()
    }

    public func startDiscovery() {
        guard browser == nil && netServiceBrowser == nil else { return }

        let descriptor = NWBrowser.Descriptor.bonjour(type: "_vtransfer._tcp", domain: nil)
        let parameters = NWParameters()
        parameters.includePeerToPeer = true

        let newBrowser = NWBrowser(for: descriptor, using: parameters)

        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .ready:
                    self?.isSearching = true
                case .failed(let error):
                    print("NWBrowser failed: \(error)")
                    self?.isSearching = false
                default:
                    break
                }
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, changes in
            Task { @MainActor in
                self?.handleBrowserResults(results)
            }
        }

        newBrowser.start(queue: .main)
        self.browser = newBrowser

        let nsb = NetServiceBrowser()
        nsb.delegate = self
        nsb.searchForServices(ofType: "_vtransfer._tcp.", inDomain: "local.")
        self.netServiceBrowser = nsb

        isSearching = true

        startUdpListener()

        probeSubnet()
        probeTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.probeSubnet()
            }
        }
    }

    public func stopDiscovery() {
        browser?.cancel()
        browser = nil

        netServiceBrowser?.stop()
        netServiceBrowser = nil

        probeTimer?.invalidate()
        probeTimer = nil

        udpListener?.cancel()
        udpListener = nil

        resolvingServices.removeAll()
        isSearching = false
    }

    public func startAdvertising(port: UInt16 = 52341) {}

    private func updateDiscoveredDevices() {
        var uniqueMap: [String: Device] = [:]
        for dev in deviceMap.values {
            guard let host = dev.host, !host.isEmpty, !isSelfDevice(name: dev.name, host: host) else { continue }
            let nameKey = dev.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let hostKey = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let matchKey = uniqueMap.keys.first { k in k == nameKey || k == hostKey }
            if let existingKey = matchKey, var existing = uniqueMap[existingKey] {
                if existing.name.contains("Android Device (") || existing.name == existing.host {
                    existing.name = dev.name
                }
                if existing.host == nil || existing.host!.isEmpty {
                    existing.host = host
                }
                uniqueMap[existingKey] = existing
            } else {
                uniqueMap[nameKey] = dev
            }
        }
        self.discoveredDevices = Array(uniqueMap.values)
    }

    public func addManualDevice(ip: String) -> Device {
        let dev = Device(
            id: ip,
            name: "Android Device (\(ip))",
            kind: .android,
            status: .available,
            host: ip,
            port: 52341
        )
        deviceMap[ip] = dev
        saveDevice(dev)
        updateDiscoveredDevices()
        return dev
    }

    private func startUdpListener() {
        guard udpListener == nil else { return }
        do {
            let params = NWParameters.udp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: 52342)

            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, _, _ in
                    if let data = data, let msg = String(data: data, encoding: .utf8) {
                        Task { @MainActor in
                            self?.handleUdpBeacon(msg)
                        }
                    }
                    connection.cancel()
                }
            }

            listener.start(queue: .main)
            self.udpListener = listener
        } catch {
            print("UDP listener failed: \(error)")
        }
    }

    private func handleUdpBeacon(_ beacon: String) {
        if beacon.contains("AETHERLINK_BEACON:") {
            var name = "Android Device"
            var ip = ""
            var port = 52341

            let parts = beacon.components(separatedBy: ":")
            for part in parts {
                if part.hasPrefix("NAME=") {
                    name = String(part.dropFirst(5))
                } else if part.hasPrefix("IP=") {
                    ip = String(part.dropFirst(3))
                } else if part.hasPrefix("PORT=") {
                    port = Int(part.dropFirst(5)) ?? 52341
                }
            }

            if !ip.isEmpty && !isSelfDevice(name: name, host: ip) {
                let dev = Device(
                    id: ip,
                    name: name,
                    kind: .android,
                    status: .available,
                    host: ip,
                    port: port
                )
                deviceMap[ip] = dev
                saveDevice(dev)
                updateDiscoveredDevices()
            }
        }
    }

    private func probeSubnet() {
        guard let localIP = LocalIPAddress.getLocalIP() else { return }
        let components = localIP.split(separator: ".")
        guard components.count == 4 else { return }
        let prefix = "\(components[0]).\(components[1]).\(components[2])."
        let selfLastOctet = Int(components[3]) ?? 0

        let probeQueue = DispatchQueue(label: "com.aetherlink.subnetProbe", qos: .utility)
        probeQueue.async { [weak self] in
            for i in 1...254 {
                if i == selfLastOctet { continue }
                let targetIP = "\(prefix)\(i)"
                
                let socketFd = socket(AF_INET, SOCK_STREAM, 0)
                if socketFd < 0 { continue }
                
                var tv = timeval(tv_sec: 0, tv_usec: 50000) // 50ms fast timeout
                setsockopt(socketFd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(socketFd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(52341).bigEndian
                inet_pton(AF_INET, targetIP, &addr.sin_addr)
                
                let res = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        connect(socketFd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                
                if res == 0 {
                    var deviceName = "Android Device (\(targetIP))"
                    var buffer = [CChar](repeating: 0, count: 128)
                    let readBytes = recv(socketFd, &buffer, 127, 0)
                    if readBytes > 0 {
                        let banner = String(cString: buffer)
                        if banner.contains("AETHERLINK_NAME:") {
                            let namePart = banner.components(separatedBy: "AETHERLINK_NAME:")
                            if namePart.count > 1 {
                                let parsed = namePart[1].components(separatedBy: "\n")[0].trimmingCharacters(in: .whitespacesAndNewlines)
                                if !parsed.isEmpty {
                                    deviceName = parsed
                                }
                            }
                        }
                    }
                    close(socketFd)

                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        let dev = Device(
                            id: targetIP,
                            name: deviceName,
                            kind: .android,
                            status: .available,
                            host: targetIP,
                            port: 52341
                        )
                        self.deviceMap[targetIP] = dev
                        self.saveDevice(dev)
                        self.updateDiscoveredDevices()
                    }
                } else {
                    close(socketFd)
                }
            }
        }
    }

    private func saveDevice(_ device: Device) {
        var saved = UserDefaults.standard.dictionary(forKey: "AETHERLINK_SAVED_DEVICES") as? [String: String] ?? [:]
        if let host = device.host {
            saved[host] = device.name
            UserDefaults.standard.set(saved, forKey: "AETHERLINK_SAVED_DEVICES")
        }
    }

    private func loadSavedDevices() {
        self.deviceMap.removeAll()
        self.discoveredDevices.removeAll()
    }

    private func isSelfDevice(name: String, host: String?) -> Bool {
        let macName = Host.current().localizedName ?? "MacBook"
        let cleanName = name.replacingOccurrences(of: "’", with: "'").lowercased()
        let cleanMacName = macName.replacingOccurrences(of: "’", with: "'").lowercased()

        if cleanName.contains(cleanMacName) || cleanMacName.contains(cleanName) { return true }
        if name.contains(deviceId) { return true }

        if let h = host, let localIP = LocalIPAddress.getLocalIP() {
            if h == localIP || h == "127.0.0.1" || h == "::1" { return true }
        }
        return false
    }

    // MARK: - NWBrowser Handling
    private func handleBrowserResults(_ results: Set<NWBrowser.Result>) {
        for result in results {
            switch result.endpoint {
            case .service(let name, _, _, _):
                var dev = Device(
                    id: name,
                    name: name,
                    kind: .android,
                    status: .available,
                    host: nil,
                    port: 52341
                )
                if case .bonjour(let txt) = result.metadata {
                    if let hostStr = txt["host"] { dev.host = hostStr }
                }
                if dev.host == nil, case .hostPort(let host, let port) = result.endpoint {
                    switch host {
                    case .ipv4(let ip4): dev.host = "\(ip4)"
                    case .ipv6(let ip6): dev.host = "\(ip6)"
                    default: break
                    }
                    dev.port = Int(port.rawValue)
                }

                if isSelfDevice(name: name, host: dev.host) { continue }
                let key = dev.host ?? dev.id
                deviceMap[key] = dev
                saveDevice(dev)
            default:
                break
            }
        }
        updateDiscoveredDevices()
    }

    // MARK: - NetServiceBrowserDelegate
    public nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            if self.isSelfDevice(name: service.name, host: nil) { return }
            service.delegate = self
            self.resolvingServices.append(service)
            service.resolve(withTimeout: 5.0)
        }
    }

    public nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        Task { @MainActor in
            self.deviceMap.removeValue(forKey: service.name)
            self.updateDiscoveredDevices()
        }
    }

    // MARK: - NetServiceDelegate
    public nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in
            guard let addresses = sender.addresses, let addressData = addresses.first else { return }

            var hostStr = ""
            addressData.withUnsafeBytes { ptr in
                guard let sockaddr = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sockaddr, socklen_t(addressData.count), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    hostStr = String(cString: hostBuffer)
                }
            }

            if self.isSelfDevice(name: sender.name, host: hostStr) { return }

            if !hostStr.isEmpty {
                let dev = Device(
                    id: hostStr,
                    name: sender.name,
                    kind: .android,
                    status: .available,
                    host: hostStr,
                    port: sender.port > 0 ? sender.port : 52341
                )
                self.deviceMap[hostStr] = dev
                self.saveDevice(dev)
                self.updateDiscoveredDevices()
            }
        }
    }
}
