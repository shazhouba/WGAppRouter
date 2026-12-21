import Foundation

/// VLESS + Reality 分享链接解析错误
public enum VLESSParseError: LocalizedError, Equatable, Sendable {
    case emptyContent
    case invalidScheme
    case invalidURLFormat
    case missingUUID
    case invalidUUID(String)
    case missingHostOrPort
    case unsupportedSecurity(String)
    case missingRealityPublicKey
    case missingSNI

    public var errorDescription: String? {
        switch self {
        case .emptyContent:
            return "链接内容为空"
        case .invalidScheme:
            return "链接必须以 vless:// 开头"
        case .invalidURLFormat:
            return "VLESS 链接格式无效，期望格式：vless://uuid@host:port?security=reality&sni=...&pbk=...#名称"
        case .missingUUID:
            return "VLESS 链接缺少用户 UUID"
        case .invalidUUID(let raw):
            return "VLESS UUID 格式无效：\(raw)"
        case .missingHostOrPort:
            return "VLESS 链接缺少有效的服务器地址或端口"
        case .unsupportedSecurity(let sec):
            return "当前仅支持 Reality 传输（security=reality），检测到：\(sec.isEmpty ? "空" : sec)"
        case .missingRealityPublicKey:
            return "VLESS Reality 链接缺少公钥参数（pbk）"
        case .missingSNI:
            return "VLESS Reality 链接缺少伪装域名参数（sni）"
        }
    }
}

/// 标准 VLESS + Reality 分享链接（vless://...）解析与导出器
public enum VLESSLinkParser {
    /// 判断粘贴的文本是否为 vless:// 链接
    public static func looksLikeVLESSLink(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased().hasPrefix("vless://")
    }

    /// 解析标准 vless:// 分享链接为 WireGuardTunnel（protocolType == .vlessReality）
    public static func parse(_ raw: String, defaultName: String? = nil) throws -> WireGuardTunnel {
        // 允许用户多行复制时只取第一条非空 vless:// 链接
        let cleaned = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""

        guard !cleaned.isEmpty else {
            throw VLESSParseError.emptyContent
        }
        guard cleaned.lowercased().hasPrefix("vless://") else {
            throw VLESSParseError.invalidScheme
        }

        guard let components = URLComponents(string: cleaned) else {
            throw VLESSParseError.invalidURLFormat
        }

        let uuid = (components.user ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !uuid.isEmpty else {
            throw VLESSParseError.missingUUID
        }
        guard UUID(uuidString: uuid) != nil else {
            throw VLESSParseError.invalidUUID(uuid)
        }

        guard let host = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              let port = components.port,
              (1...65535).contains(port) else {
            throw VLESSParseError.missingHostOrPort
        }

        var params: [String: String] = [:]
        for item in components.queryItems ?? [] {
            let key = item.name.lowercased()
            if let value = item.value {
                params[key] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let security = (params["security"] ?? "").lowercased()
        guard security == "reality" else {
            throw VLESSParseError.unsupportedSecurity(security)
        }

        let publicKey = params["pbk"] ?? ""
        guard !publicKey.isEmpty else {
            throw VLESSParseError.missingRealityPublicKey
        }

        let sni = params["sni"] ?? ""
        guard !sni.isEmpty else {
            throw VLESSParseError.missingSNI
        }

        let shortId = params["sid"] ?? ""
        let fingerprint = (params["fp"]?.isEmpty == false ? params["fp"]! : "chrome")
        let flow = params["flow"] ?? "xtls-rprx-vision"
        let packetEncoding = (params["packetencoding"]?.isEmpty == false ? params["packetencoding"]! : "xudp")

        let fragmentName = components.fragment?
            .removingPercentEncoding?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if let fragmentName, !fragmentName.isEmpty {
            resolvedName = fragmentName
        } else if let defaultName, !defaultName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedName = defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            resolvedName = "Reality (\(host))"
        }

        let reality = VLESSRealityConfig(
            uuid: uuid,
            flow: flow,
            sni: sni,
            publicKey: publicKey,
            shortId: shortId,
            fingerprint: fingerprint,
            packetEncoding: packetEncoding
        )

        return WireGuardTunnel.makeVLESSReality(
            name: resolvedName,
            enabled: true,
            serverHost: host,
            serverPort: port,
            reality: reality,
            dnsServers: ["1.1.1.1"],
            rawConfig: cleaned
        )
    }

    /// 将 VLESS + Reality 线路导出为标准 vless:// 分享链接
    public static func export(_ tunnel: WireGuardTunnel) -> String? {
        guard tunnel.protocolType == .vlessReality, let reality = tunnel.vlessReality else {
            return nil
        }

        var components = URLComponents()
        components.scheme = "vless"
        components.user = reality.uuid.trimmingCharacters(in: .whitespacesAndNewlines)
        components.host = tunnel.endpointHost.trimmingCharacters(in: .whitespacesAndNewlines)
        components.port = tunnel.endpointPort

        var items: [URLQueryItem] = [
            URLQueryItem(name: "encryption", value: "none"),
            URLQueryItem(name: "type", value: "tcp"),
            URLQueryItem(name: "security", value: "reality"),
            URLQueryItem(name: "sni", value: reality.sni.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "fp", value: reality.fingerprint.isEmpty ? "chrome" : reality.fingerprint),
            URLQueryItem(name: "pbk", value: reality.publicKey.trimmingCharacters(in: .whitespacesAndNewlines))
        ]
        let trimmedFlow = reality.flow.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFlow.isEmpty {
            items.insert(URLQueryItem(name: "flow", value: trimmedFlow), at: 1)
        }
        let trimmedSid = reality.shortId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSid.isEmpty {
            items.append(URLQueryItem(name: "sid", value: trimmedSid))
        }
        let trimmedPacket = reality.packetEncoding.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPacket.isEmpty {
            items.append(URLQueryItem(name: "packetEncoding", value: trimmedPacket))
        }

        components.queryItems = items
        let name = tunnel.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            components.fragment = name
        }
        return components.string
    }
}
