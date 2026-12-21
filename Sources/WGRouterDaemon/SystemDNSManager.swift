import Foundation
import WGAppRouterCore

/// 持久化备份结构（防止系统断电或守护进程异常中止后无法还原原 DNS）
private struct DNSBackupRecord: Codable {
    var takenOverAt: Date
    var tunDNSIP: String
    /// key: networksetup 服务名（如 "Wi-Fi"）；value: 原 DNS 列表（空数组表示 DHCP 自动 / empty）
    var originalServices: [String: [String]]
}

/// 负责在启动 TUN 时接管 macOS 系统 DNS 到 TUN 虚拟网关，并在停止/崩溃/卸载时无损还原
final class SystemDNSManager: @unchecked Sendable {
    private let backupURL: URL
    private var isTakenOver = false

    init(runtimeDirURL: URL) {
        self.backupURL = runtimeDirURL.appendingPathComponent("dns_backup.json")
    }

    /// 守护进程冷启动自检：若上次因断电/kill -9 残留了接管状态，第一时间还原系统 DNS
    func recoverStaleTakeoverIfNeeded(log: (String) -> Void) {
        if FileManager.default.fileExists(atPath: backupURL.path) {
            log("检测到上次异常退出残留的系统 DNS 备份，正在自动还原…")
            restoreSystemDNS(log: log)
            return
        }

        // 兜底检查：若没有任何备份文件，但任意网络服务意外残留了 172.19.0.2，也立即重置为自动获取
        let services = listAllEnabledNetworkServices()
        var repaired = false
        for service in services {
            let current = readDNSServers(for: service)
            if current.contains("172.19.0.2") {
                _ = setDNSServers(for: service, servers: [])
                repaired = true
                log("兜底还原了网卡「\(service)」残留的虚拟 DNS")
            }
        }
        if repaired {
            flushSystemDNSCache()
        }
    }

    /// 将所有活跃物理网络服务的系统 DNS 接管到 TUN 虚拟网关 IP（如 172.19.0.2），避免局域网 DNS 绕过 TUN
    func takeoverSystemDNS(tunDNSIP: String, log: (String) -> Void) {
        let services = listEligibleNetworkServices()
        guard !services.isEmpty else {
            log("警告：未找到可接管的 macOS 网络服务")
            return
        }

        // 仅在尚未存在备份文件时记录原始 DNS，避免热重载时把 172.19.0.2 误覆盖进备份
        if !FileManager.default.fileExists(atPath: backupURL.path) {
            var originals: [String: [String]] = [:]
            for service in services {
                let current = readDNSServers(for: service).filter { $0 != tunDNSIP }
                originals[service] = current
            }
            let backup = DNSBackupRecord(
                takenOverAt: Date(),
                tunDNSIP: tunDNSIP,
                originalServices: originals
            )
            if let data = try? JSONEncoder().encode(backup) {
                try? data.write(to: backupURL, options: .atomic)
            }
        }

        var changedServices: [String] = []
        for service in services {
            if setDNSServers(for: service, servers: [tunDNSIP]) {
                changedServices.append(service)
            }
        }
        isTakenOver = !changedServices.isEmpty
        flushSystemDNSCache()
        log("已将系统 DNS 接管至 TUN（\(tunDNSIP)），生效网卡：\(changedServices.joined(separator: ", "))")
    }

    /// 无损还原系统 DNS（支持普通停止、热重载失败、sing-box 意外崩溃、SIGTERM 退出）
    func restoreSystemDNS(log: (String) -> Void) {
        var restoredCount = 0

        if let data = try? Data(contentsOf: backupURL),
           let backup = try? JSONDecoder().decode(DNSBackupRecord.self, from: data) {
            for (service, originalServers) in backup.originalServices {
                let safeServers = originalServers.filter { $0 != backup.tunDNSIP }
                if setDNSServers(for: service, servers: safeServers) {
                    restoredCount += 1
                }
            }
            try? FileManager.default.removeItem(at: backupURL)
        } else if isTakenOver {
            // 备份缺失时的兜底安全恢复
            for service in listAllEnabledNetworkServices() {
                let current = readDNSServers(for: service)
                if current.contains("172.19.0.2") {
                    if setDNSServers(for: service, servers: []) {
                        restoredCount += 1
                    }
                }
            }
        }

        isTakenOver = false
        flushSystemDNSCache()
        if restoredCount > 0 {
            log("已无损还原 \(restoredCount) 个网络服务的原始 DNS 设置并刷新缓存")
        }
    }

    /// 刷新 macOS 系统 DNS 缓存
    func flushSystemDNSCache() {
        let commands: [(String, [String])] = [
            ("/usr/bin/dscacheutil", ["-flushcache"]),
            ("/usr/bin/killall", ["-HUP", "mDNSResponder"])
        ]
        for (exe, args) in commands {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        }
    }

    /// 根据 TUN 地址（如 172.19.0.1/30）推导同网段虚拟 DNS 网关地址（172.19.0.2）
    static func deriveTUNDNSIP(from tunCIDR: String) -> String {
        let ipPart = tunCIDR.split(separator: "/").first.map(String.init) ?? "172.19.0.1"
        let octets = ipPart.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4, octets[3] < 254 {
            return "\(octets[0]).\(octets[1]).\(octets[2]).\(octets[3] + 1)"
        }
        return "172.19.0.2"
    }

    // MARK: - networksetup Wrappers

    /// 精准枚举真实物理硬件网卡（Device 为 en0/en1/en7 等），绝不触碰任何第三方 VPN/虚拟网络服务
    private func listEligibleNetworkServices() -> [String] {
        if let orderOutput = runNetworkSetup(["-listnetworkserviceorder"]) {
            let physical = parsePhysicalServicesFromOrderOutput(orderOutput)
            if !physical.isEmpty {
                return physical
            }
        }
        // 回退：无法解析服务顺序时使用名称过滤
        let excludedKeywords = ["vpn", "wireguard", "tailscale", "zerotier", "clash", "shadowrocket", "surge", "bluetooth", "iphone usb", "thunderbolt bridge"]
        return listAllEnabledNetworkServices().filter { name in
            let lower = name.lowercased()
            return !excludedKeywords.contains(where: { lower.contains($0) })
        }
    }

    private func listAllEnabledNetworkServices() -> [String] {
        guard let output = runNetworkSetup(["-listallnetworkservices"]) else { return [] }
        return output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty && !line.hasPrefix("An asterisk") && !line.hasPrefix("*")
            }
    }

    private func parsePhysicalServicesFromOrderOutput(_ output: String) -> [String] {
        let lines = output.components(separatedBy: .newlines)
        var results: [String] = []
        var pendingServiceName: String? = nil

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                pendingServiceName = nil
                continue
            }

            // 已启用服务格式：(1) Wi-Fi；已禁用服务格式：(*) Thunderbolt Bridge（自动跳过）
            if line.hasPrefix("("),
               !line.hasPrefix("(*)"),
               !line.hasPrefix("(Hardware Port:"),
               let closeParen = line.firstIndex(of: ")") {
                let indexPart = line[line.index(after: line.startIndex)..<closeParen]
                if Int(indexPart) != nil {
                    let name = String(line[line.index(after: closeParen)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    pendingServiceName = name.isEmpty ? nil : name
                    continue
                }
            }

            // 硬件端口信息行：(Hardware Port: Wi-Fi, Device: en0)
            if let serviceName = pendingServiceName,
               let deviceRange = line.range(of: "Device:") {
                let afterDevice = line[deviceRange.upperBound...]
                let deviceName = afterDevice
                    .trimmingCharacters(in: CharacterSet(charactersIn: " )"))
                    .split(separator: ",")
                    .first
                    .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                let lowerLine = line.lowercased()
                let isBluetoothOrUSBPhone = lowerLine.contains("bluetooth") || lowerLine.contains("iphone")
                if deviceName.hasPrefix("en") && !isBluetoothOrUSBPhone {
                    results.append(serviceName)
                }
                pendingServiceName = nil
            }
        }
        return results
    }

    private func readDNSServers(for service: String) -> [String] {
        guard let output = runNetworkSetup(["-getdnsservers", service]) else { return [] }
        if output.contains("There aren't any DNS Servers") {
            return []
        }
        return output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { SingBoxConfigCompiler.isIPAddress($0) }
    }

    @discardableResult
    private func setDNSServers(for service: String, servers: [String]) -> Bool {
        var args = ["-setdnsservers", service]
        if servers.isEmpty {
            args.append("empty")
        } else {
            args.append(contentsOf: servers)
        }
        return runNetworkSetup(args) != nil
    }

    private func runNetworkSetup(_ arguments: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
