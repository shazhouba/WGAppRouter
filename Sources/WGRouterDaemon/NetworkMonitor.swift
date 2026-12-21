import Foundation
import SystemConfiguration
import WGAppRouterCore

/// macOS 物理网络与真实 DHCP DNS 探测器（自动避开 utun 虚拟网卡）
final class NetworkMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var lastKnownPhysicalDNS: String?

    /// 探测当前活跃物理网卡的 IPv4 DNS 服务器（排除 utun、回环地址与 TUN 网段）
    func detectPhysicalLocalDNS(fallback: String) -> String {
        if let found = queryPhysicalDNSFromSystemConfiguration() {
            lock.lock()
            lastKnownPhysicalDNS = found
            lock.unlock()
            return found
        }

        lock.lock()
        let cached = lastKnownPhysicalDNS
        lock.unlock()
        if let cached, !cached.isEmpty {
            return cached
        }
        return fallback
    }

    private func queryPhysicalDNSFromSystemConfiguration() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "com.harvey.wgapprouter.daemon" as CFString, nil, nil) else {
            return nil
        }

        // 1. 优先查当前主 IPv4 服务（排除 utun 虚拟接口）
        if let globalIPv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let primaryInterface = globalIPv4["PrimaryInterface"] as? String,
           let primaryService = globalIPv4["PrimaryService"] as? String,
           !primaryInterface.hasPrefix("utun") {
            if let dns = readDNSForService(store: store, serviceID: primaryService) {
                return dns
            }
        }

        // 2. 遍历所有 Network Service，找到物理接口（en0, en1 等非 utun 接口）对应的 DNS
        guard let ipv4Keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String] else {
            return nil
        }

        for key in ipv4Keys {
            guard let info = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let iface = info["InterfaceName"] as? String,
                  !iface.hasPrefix("utun"),
                  !iface.hasPrefix("lo") else {
                continue
            }
            // key 格式：State:/Network/Service/<UUID>/IPv4
            let parts = key.split(separator: "/")
            guard parts.count >= 4 else { continue }
            let serviceID = String(parts[3])
            if let dns = readDNSForService(store: store, serviceID: serviceID) {
                return dns
            }
        }

        return nil
    }

    private func readDNSForService(store: SCDynamicStore, serviceID: String) -> String? {
        // 先检查动态 DHCP DNS，再检查手动配置的 Setup DNS
        let keys = [
            "State:/Network/Service/\(serviceID)/DNS",
            "Setup:/Network/Service/\(serviceID)/DNS"
        ]
        for key in keys {
            guard let dnsDict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let addresses = dnsDict["ServerAddresses"] as? [String] else {
                continue
            }
            for addr in addresses {
                let cleaned = addr.trimmingCharacters(in: .whitespacesAndNewlines)
                if isUsableLocalIPv4DNS(cleaned) {
                    return cleaned
                }
            }
        }
        return nil
    }

    private func isUsableLocalIPv4DNS(_ ip: String) -> Bool {
        // 排除 IPv6、回环地址、TUN 网段以及局域网私网网关（如 192.168.0.1），
        // 避免切换 Wi-Fi / 随身 Wi-Fi / 手机热点后旧网关 DNS 失联导致全机解析超时 10 秒
        guard !ip.contains(":") else { return false }
        guard SingBoxConfigCompiler.isIPAddress(ip) else { return false }
        return !SingBoxConfigCompiler.isPrivateOrLocalIPv4(ip)
    }
}
