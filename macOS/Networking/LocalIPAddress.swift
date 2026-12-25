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

extension LocalIPAddress {
    /// Host for the browser page's QR code, ready to put in a URL. Same rules as the Windows and Android
    /// apps: a private IPv4 (10/8, 172.16/12, 192.168/16) on a real interface first; else a global, then
    /// unique-local IPv6 in brackets. The IPv6 step is what makes an iPhone's own Personal Hotspot work on
    /// iOS 18 and later, where every client gets the same IPv4 address (192.0.0.2) that the iPhone cannot reach.
    public static func browserHost() -> String? {
        var v4: [(String, String)] = []
        var v6: [(String, String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return getLocalIP() }
        defer { freeifaddrs(ifaddr) }
        let skip = ["utun", "ppp", "tun", "tap", "vboxnet", "vmnet", "llw", "awdl", "lo", "gif", "stf", "anpi", "ipsec"]
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0,
                  let sa = ptr.pointee.ifa_addr else { continue }
            let name = String(cString: ptr.pointee.ifa_name)
            if skip.contains(where: { name.hasPrefix($0) }) { continue }
            let fam = Int32(sa.pointee.sa_family)
            guard fam == AF_INET || fam == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if fam == AF_INET { v4.append((name, ip)) } else { v6.append((name, ip)) }
        }
        // Wi-Fi and Ethernet ("en") before others, such as bridge100 when this Mac shares its own connection.
        let order: ((String, String), (String, String)) -> Bool = { a, b in a.0.hasPrefix("en") && !b.0.hasPrefix("en") }
        if let hit = v4.sorted(by: order).first(where: { isPrivateV4($0.1) }) { return hit.1 }
        for wantGlobal in [true, false] {
            if let hit = v6.sorted(by: order).first(where: { v6Kind($0.1) == (wantGlobal ? 1 : 2) }) { return "[\(hit.1)]" }
        }
        return getLocalIP()
    }

    static func isPrivateV4(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 192 && p[1] == 168)
    }

    /// 1 = global unicast (2000::/3), 2 = unique local (fc00::/7), 0 = anything else (link-local etc.).
    static func v6Kind(_ ip: String) -> Int {
        let head = ip.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard let v = UInt16(head.isEmpty ? "0" : head, radix: 16) else { return 0 }
        if (v & 0xe000) == 0x2000 { return 1 }
        if (v & 0xfe00) == 0xfc00 { return 2 }
        return 0
    }
}
