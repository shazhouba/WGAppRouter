import Foundation

/// WireGuard .conf 解析错误
public enum WireGuardParseError: LocalizedError, Equatable, Sendable {
    case emptyContent
    case missingInterfaceSection
    case missingPeerSection
    case missingField(String)
    case invalidEndpoint(String)

    public var errorDescription: String? {
        switch self {
        case .emptyContent:
            return "配置文件内容为空"
        case .missingInterfaceSection:
            return "配置文件缺少 [Interface] 段"
        case .missingPeerSection:
            return "配置文件缺少 [Peer] 段"
        case .missingField(let field):
            return "配置文件缺少必要字段：\(field)"
        case .invalidEndpoint(let raw):
            return "Endpoint 格式无效：\(raw)（期望格式为 host:port 或 [ipv6]:port）"
        }
    }
}

/// 标准 WireGuard INI (.conf) 解析与导出工具
public enum WireGuardConfigParser {
    /// 解析标准 WireGuard .conf 文本
    public static func parse(_ content: String, defaultName: String = "WireGuard 隧道") throws -> WireGuardTunnel {
        let trimmedAll = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAll.isEmpty else {
            throw WireGuardParseError.emptyContent
        }

        enum Section {
            case none
            case interface
            case peer
        }

        var currentSection: Section = .none
        var hasInterface = false
        var hasPeer = false

        var interfaceFields: [String: [String]] = [:]
        var peerFields: [String: [String]] = [:]

        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            // 去除注释（# 或 ; 之后）
            let lineWithoutComment = stripComment(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if lineWithoutComment.isEmpty { continue }

            if lineWithoutComment.hasPrefix("[") && lineWithoutComment.hasSuffix("]") {
                let sectionName = String(lineWithoutComment.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                switch sectionName {
                case "interface":
                    currentSection = .interface
                    hasInterface = true
                case "peer":
                    // 仅记录第一个 [Peer] 段（标准客户端配置）；若出现多个 Peer，保留首个主出口
                    if !hasPeer {
                        currentSection = .peer
                        hasPeer = true
                    } else {
                        currentSection = .none
                    }
                default:
                    currentSection = .none
                }
                continue
            }

            guard let eqIndex = lineWithoutComment.firstIndex(of: "=") else { continue }
            let key = String(lineWithoutComment[..<eqIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let value = String(lineWithoutComment[lineWithoutComment.index(after: eqIndex)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }

            switch currentSection {
            case .interface:
                interfaceFields[key, default: []].append(value)
            case .peer:
                peerFields[key, default: []].append(value)
            case .none:
                break
            }
        }

        guard hasInterface else { throw WireGuardParseError.missingInterfaceSection }
        guard hasPeer else { throw WireGuardParseError.missingPeerSection }

        guard let privateKey = interfaceFields["privatekey"]?.first, !privateKey.isEmpty else {
            throw WireGuardParseError.missingField("PrivateKey")
        }

        let addresses = splitCSV(interfaceFields["address"] ?? []).map(normalizeAddressCIDR)
        guard !addresses.isEmpty else {
            throw WireGuardParseError.missingField("Address")
        }

        let dnsServers = splitCSV(interfaceFields["dns"] ?? [])
        let mtu = interfaceFields["mtu"]?.first.flatMap(Int.init) ?? 1420
        let listenPort = interfaceFields["listenport"]?.first.flatMap(Int.init)

        guard let peerPublicKey = peerFields["publickey"]?.first, !peerPublicKey.isEmpty else {
            throw WireGuardParseError.missingField("PublicKey")
        }

        let preSharedKey = peerFields["presharedkey"]?.first

        guard let endpointRaw = peerFields["endpoint"]?.first, !endpointRaw.isEmpty else {
            throw WireGuardParseError.missingField("Endpoint")
        }
        let (endpointHost, endpointPort) = try parseEndpoint(endpointRaw)

        let parsedAllowedIPs = splitCSV(peerFields["allowedips"] ?? []).map(normalizeAddressCIDR)
        let allowedIPs = parsedAllowedIPs.isEmpty ? ["0.0.0.0/0", "::/0"] : parsedAllowedIPs

        let persistentKeepalive = peerFields["persistentkeepalive"]?.first.flatMap(Int.init)

        return WireGuardTunnel(
            name: defaultName,
            enabled: true,
            privateKey: privateKey,
            addresses: addresses,
            dnsServers: dnsServers.isEmpty ? ["1.1.1.1"] : dnsServers,
            mtu: mtu,
            listenPort: listenPort,
            peerPublicKey: peerPublicKey,
            preSharedKey: preSharedKey,
            endpointHost: endpointHost,
            endpointPort: endpointPort,
            allowedIPs: allowedIPs,
            persistentKeepalive: persistentKeepalive,
            rawConfig: content
        )
    }

    /// 导出标准 WireGuard .conf 文本
    public static func export(_ tunnel: WireGuardTunnel) -> String {
        var lines: [String] = []
        lines.append("[Interface]")
        lines.append("PrivateKey = \(tunnel.privateKey)")
        lines.append("Address = \(tunnel.addresses.joined(separator: ", "))")
        if !tunnel.dnsServers.isEmpty {
            lines.append("DNS = \(tunnel.dnsServers.joined(separator: ", "))")
        }
        if tunnel.mtu > 0 {
            lines.append("MTU = \(tunnel.mtu)")
        }
        if let listenPort = tunnel.listenPort, listenPort > 0 {
            lines.append("ListenPort = \(listenPort)")
        }
        lines.append("")
        lines.append("[Peer]")
        lines.append("PublicKey = \(tunnel.peerPublicKey)")
        if let psk = tunnel.preSharedKey, !psk.isEmpty {
            lines.append("PresharedKey = \(psk)")
        }
        lines.append("Endpoint = \(tunnel.endpointDisplay)")
        lines.append("AllowedIPs = \(tunnel.allowedIPs.joined(separator: ", "))")
        if let keepalive = tunnel.persistentKeepalive, keepalive > 0 {
            lines.append("PersistentKeepalive = \(keepalive)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 解析 host:port 或 [ipv6]:port
    public static func parseEndpoint(_ raw: String) throws -> (host: String, port: Int) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            // IPv6: [2001:db8::1]:51820
            guard let closeBracket = trimmed.firstIndex(of: "]") else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            let remainder = trimmed[trimmed.index(after: closeBracket)...]
            guard remainder.hasPrefix(":"),
                  let port = Int(remainder.dropFirst()),
                  (1...65535).contains(port),
                  !host.isEmpty else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            return (host, port)
        } else {
            guard let lastColon = trimmed.lastIndex(of: ":") else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            let host = String(trimmed[..<lastColon]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portStr = String(trimmed[trimmed.index(after: lastColon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = Int(portStr), (1...65535).contains(port), !host.isEmpty else {
                throw WireGuardParseError.invalidEndpoint(raw)
            }
            return (host, port)
        }
    }

    private static func stripComment(from line: String) -> String {
        var result = line
        if let hashIdx = result.firstIndex(of: "#") {
            result = String(result[..<hashIdx])
        }
        if let semiIdx = result.firstIndex(of: ";") {
            result = String(result[..<semiIdx])
        }
        return result
    }

    private static func splitCSV(_ values: [String]) -> [String] {
        values
            .flatMap { $0.split(separator: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func normalizeAddressCIDR(_ raw: String) -> String {
        if raw.contains("/") { return raw }
        return raw.contains(":") ? "\(raw)/128" : "\(raw)/32"
    }
}
