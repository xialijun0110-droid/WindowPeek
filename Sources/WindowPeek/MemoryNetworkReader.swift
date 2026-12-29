import Darwin
import Foundation
import SystemConfiguration

struct NetworkReading: Equatable, Sendable {
    let download: Double?
    let upload: Double?
    let connection: String
    let address: String?
}

/// 后台串行使用。只读当前物理接口的字节计数和本机地址，不做外部测速或抓包。
struct MemoryNetworkReader {
    struct Link: Equatable {
        let name: String
        let address: String
    }

    struct Counter {
        let link: Link
        let index: UInt32
        let received: UInt64
        let sent: UInt64
        let time: UInt64

        func rates(since previous: Counter?) -> (download: Double?, upload: Double?) {
            guard let previous, link == previous.link, index == previous.index,
                  time > previous.time, received >= previous.received, sent >= previous.sent else { return (nil, nil) }
            let seconds = Double(time - previous.time) / 1_000_000_000
            // 每秒采样。休眠、重连或计数器重置后重新取基线，避免把间隔内的累计值画成尖峰。
            guard seconds >= 0.1, seconds <= 5 else { return (nil, nil) }
            return (Double(received - previous.received) / seconds, Double(sent - previous.sent) / seconds)
        }
    }

    private var previous: Counter?
    private var connection = ""

    init() {}

    mutating func sample() -> NetworkReading? {
        guard let links = Self.links() else { previous = nil; return nil }
        guard let link = Self.preferred(links, primary: links.count > 1 ? Self.primaryName() : nil) else {
            previous = nil
            return NetworkReading(download: nil, upload: nil, connection: "未连接", address: nil)
        }
        guard let current = Self.counter(for: link) else { previous = nil; return nil }
        if previous?.link.name != link.name || previous?.index != current.index {
            connection = Self.kind(of: link.name)
        }
        let rates = current.rates(since: previous)
        previous = current
        return NetworkReading(download: rates.download, upload: rates.upload, connection: connection, address: link.address)
    }

    static func preferred(_ links: [Link], primary: String?) -> Link? {
        // VPN 可把主路由切到 utun。只选有地址的实体 en 接口，避免叠加隧道、网桥、回环的计数。
        let active = links.filter { link in
            link.name.hasPrefix("en") && link.name.count > 2 && link.name.dropFirst(2).allSatisfy(\.isNumber)
        }
        return active.first { $0.name == primary } ?? active.first
    }

    private static func links() -> [Link]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var links = [Link]()
        let required = UInt32(IFF_UP | IFF_RUNNING)
        var item = head
        while let node = item {
            let iface = node.pointee
            item = iface.ifa_next
            guard iface.ifa_flags & required == required, let addr = iface.ifa_addr,
                  let name = iface.ifa_name, String(cString: name).hasPrefix("en") else { continue }
            let family = Int32(addr.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let value = String(cString: buffer)
            guard !value.hasPrefix("169.254."), !value.hasPrefix("fe80:"), value != "::", value != "0.0.0.0" else { continue }
            links.append(Link(name: String(cString: name), address: value))
        }
        return links.sorted { !$0.address.contains(":") && $1.address.contains(":") }
    }

    private static func primaryName() -> String? {
        let key = SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, kSCEntNetIPv4)
        let state = SCDynamicStoreCopyValue(nil, key) as? [String: Any]
        return state?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    }

    private static func kind(of name: String) -> String {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        guard let nic = interfaces.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }) else { return name }
        let type = SCNetworkInterfaceGetInterfaceType(nic)
        if type == kSCNetworkInterfaceTypeIEEE80211 { return "Wi-Fi" }
        if type == kSCNetworkInterfaceTypeEthernet { return "以太网" }
        return name
    }

    private static func counter(for link: Link) -> Counter? {
        let index = if_nametoindex(link.name)
        guard index != 0 else { return nil }
        // getifaddrs 的 if_data 为 32 位。单独读取内核 if_data64，跨 4 GB 边界也能正确计算。
        var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
        var data = ifmibdata()
        var size = MemoryLayout.size(ofValue: data)
        guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0, size == MemoryLayout.size(ofValue: data) else { return nil }
        return Counter(link: link, index: index, received: data.ifmd_data.ifi_ibytes, sent: data.ifmd_data.ifi_obytes,
                       time: clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))
    }
}
