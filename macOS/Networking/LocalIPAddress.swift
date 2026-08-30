import Foundation

public final class LocalIPAddress {
    public static func getLocalIP() -> String? {
        var wifiAddress: String?
        var fallbackAddress: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        let ignoredInterfaces = ["utun", "ppp", "tun", "tap", "bridge", "vboxnet", "vmnet", "llw", "awdl"]

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let addr = ptr.pointee.ifa_addr.pointee
            let interfaceName = String(cString: ptr.pointee.ifa_name)

            let isIgnored = ignoredInterfaces.contains(where: { interfaceName.hasPrefix($0) })
            if isIgnored { continue }

            if (flags & (IFF_UP | IFF_RUNNING)) != 0 && (flags & IFF_LOOPBACK) == 0 {
                if addr.sa_family == UInt8(AF_INET) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(ptr.pointee.ifa_addr, socklen_t(addr.sa_len), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254") {
                            if interfaceName.hasPrefix("en") {
                                wifiAddress = ip
                                break
                            } else if fallbackAddress == nil {
                                fallbackAddress = ip
                            }
                        }
                    }
                }
            }
        }
        return wifiAddress ?? fallbackAddress
    }
}
