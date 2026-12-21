import Foundation

/// 隧道协议类型（支持标准 WireGuard 与抗 DPI 的 VLESS + Reality）
public enum TunnelProtocol: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case wireguard
    case vlessReality

    public var displayName: String {
        switch self {
        case .wireguard: return "WireGuard"
        case .vlessReality: return "VLESS + Reality"
        }
    }

    public var shortBadge: String {
        switch self {
        case .wireguard: return "WG"
        case .vlessReality: return "REALITY"
        }
    }

    public var transportSummary: String {
        switch self {
        case .wireguard: return "UDP"
        case .vlessReality: return "TCP / TLS 1.3"
        }
    }
}

/// VLESS + Reality 客户端连接参数（TCP + TLS 1.3 + xtls-rprx-vision + uTLS）
public struct VLESSRealityConfig: Codable, Equatable, Hashable, Sendable {
    /// 客户端认证 UUID
    public var uuid: String
    /// XTLS 流控（推荐使用 xtls-rprx-vision）
    public var flow: String
    /// Reality TLS 伪装目标域名（SNI）
    public var sni: String
    /// 服务端对应的 Reality X25519 公钥（PublicKey）
    public var publicKey: String
    /// Reality short_id（1~16 位偶数长度十六进制字符串，可留空）
    public var shortId: String
    /// uTLS 浏览器指纹（如 chrome / safari / firefox / randomized）
    public var fingerprint: String
    /// UDP 转发编码方式（推荐 xudp 以完整支持隧道内 DNS 与 UDP 流量）
    public var packetEncoding: String

    public static let recommendedSNIs: [String] = [
        "www.apple.com",
        "swdist.apple.com",
        "www.icloud.com",
        "www.microsoft.com",
        "learn.microsoft.com",
        "www.amazon.com"
    ]

    public static let supportedFingerprints: [String] = [
        "chrome",
        "safari",
        "firefox",
        "edge",
        "ios",
        "randomized"
    ]

    public init(
        uuid: String,
        flow: String = "xtls-rprx-vision",
        sni: String = "www.apple.com",
        publicKey: String,
        shortId: String = "",
        fingerprint: String = "chrome",
        packetEncoding: String = "xudp"
    ) {
        self.uuid = uuid
        self.flow = flow
        self.sni = sni
        self.publicKey = publicKey
        self.shortId = shortId
        self.fingerprint = fingerprint
        self.packetEncoding = packetEncoding
    }

    private enum CodingKeys: String, CodingKey {
        case uuid, flow, sni, publicKey, shortId, fingerprint, packetEncoding
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.uuid = try c.decodeIfPresent(String.self, forKey: .uuid) ?? ""
        self.flow = try c.decodeIfPresent(String.self, forKey: .flow) ?? "xtls-rprx-vision"
        self.sni = try c.decodeIfPresent(String.self, forKey: .sni) ?? "www.apple.com"
        self.publicKey = try c.decodeIfPresent(String.self, forKey: .publicKey) ?? ""
        self.shortId = try c.decodeIfPresent(String.self, forKey: .shortId) ?? ""
        self.fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint) ?? "chrome"
        self.packetEncoding = try c.decodeIfPresent(String.self, forKey: .packetEncoding) ?? "xudp"
    }
}

/// 多协议隧道配置模型（保留类型名以 100% 向下兼容已有 config.json；原生支持 WireGuard 与 VLESS + Reality）
public struct WireGuardTunnel: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    /// 协议类型（旧版 config.json 缺省自动解码为 .wireguard）
    public var protocolType: TunnelProtocol

    // [Interface]（WireGuard 专用字段；VLESS + Reality 仅复用 dnsServers）
    public var privateKey: String
    public var addresses: [String]
    public var dnsServers: [String]
    public var mtu: Int
    public var listenPort: Int?

    // [Peer]（WireGuard 专用字段；endpointHost / endpointPort 为所有协议共用服务器地址与端口）
    public var peerPublicKey: String
    public var preSharedKey: String?
    public var endpointHost: String
    public var endpointPort: Int
    public var allowedIPs: [String]
    public var persistentKeepalive: Int?

    /// VLESS + Reality 专属配置（protocolType == .vlessReality 时生效）
    public var vlessReality: VLESSRealityConfig?

    /// 原始 .conf 文本或 vless:// 分享链接（便于展示或导出）
    public var rawConfig: String?

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        protocolType: TunnelProtocol = .wireguard,
        privateKey: String,
        addresses: [String],
        dnsServers: [String] = ["1.1.1.1"],
        mtu: Int = 1420,
        listenPort: Int? = nil,
        peerPublicKey: String,
        preSharedKey: String? = nil,
        endpointHost: String,
        endpointPort: Int,
        allowedIPs: [String] = ["0.0.0.0/0", "::/0"],
        persistentKeepalive: Int? = 25,
        vlessReality: VLESSRealityConfig? = nil,
        rawConfig: String? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.protocolType = protocolType
        self.privateKey = privateKey
        self.addresses = addresses
        self.dnsServers = dnsServers
        self.mtu = mtu
        self.listenPort = listenPort
        self.peerPublicKey = peerPublicKey
        self.preSharedKey = preSharedKey
        self.endpointHost = endpointHost
        self.endpointPort = endpointPort
        self.allowedIPs = allowedIPs
        self.persistentKeepalive = persistentKeepalive
        self.vlessReality = vlessReality
        self.rawConfig = rawConfig
    }

    /// 便捷构造 VLESS + Reality 隧道线路
    public static func makeVLESSReality(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        serverHost: String,
        serverPort: Int = 443,
        reality: VLESSRealityConfig,
        dnsServers: [String] = ["1.1.1.1"],
        rawConfig: String? = nil
    ) -> WireGuardTunnel {
        WireGuardTunnel(
            id: id,
            name: name,
            enabled: enabled,
            protocolType: .vlessReality,
            privateKey: "",
            addresses: [],
            dnsServers: dnsServers.isEmpty ? ["1.1.1.1"] : dnsServers,
            mtu: 1400,
            listenPort: nil,
            peerPublicKey: "",
            preSharedKey: nil,
            endpointHost: serverHost.trimmingCharacters(in: .whitespacesAndNewlines),
            endpointPort: serverPort,
            allowedIPs: ["0.0.0.0/0", "::/0"],
            persistentKeepalive: nil,
            vlessReality: reality,
            rawConfig: rawConfig
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, enabled, protocolType
        case privateKey, addresses, dnsServers, mtu, listenPort
        case peerPublicKey, preSharedKey, endpointHost, endpointPort, allowedIPs, persistentKeepalive
        case vlessReality, rawConfig
    }

    /// 向下兼容旧版 config.json（缺省 protocolType 自动按 .wireguard 解码）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.protocolType = try c.decodeIfPresent(TunnelProtocol.self, forKey: .protocolType) ?? .wireguard
        self.privateKey = try c.decodeIfPresent(String.self, forKey: .privateKey) ?? ""
        self.addresses = try c.decodeIfPresent([String].self, forKey: .addresses) ?? []
        self.dnsServers = try c.decodeIfPresent([String].self, forKey: .dnsServers) ?? ["1.1.1.1"]
        self.mtu = try c.decodeIfPresent(Int.self, forKey: .mtu) ?? 1420
        self.listenPort = try c.decodeIfPresent(Int.self, forKey: .listenPort)
        self.peerPublicKey = try c.decodeIfPresent(String.self, forKey: .peerPublicKey) ?? ""
        self.preSharedKey = try c.decodeIfPresent(String.self, forKey: .preSharedKey)
        self.endpointHost = try c.decodeIfPresent(String.self, forKey: .endpointHost) ?? ""
        self.endpointPort = try c.decodeIfPresent(Int.self, forKey: .endpointPort) ?? 51820
        self.allowedIPs = try c.decodeIfPresent([String].self, forKey: .allowedIPs) ?? ["0.0.0.0/0", "::/0"]
        self.persistentKeepalive = try c.decodeIfPresent(Int.self, forKey: .persistentKeepalive)
        self.vlessReality = try c.decodeIfPresent(VLESSRealityConfig.self, forKey: .vlessReality)
        self.rawConfig = try c.decodeIfPresent(String.self, forKey: .rawConfig)
    }

    /// 供 sing-box 使用的确定性 tag（按协议区分前缀，避免空格和特殊字符）
    public var outboundTag: String {
        let short = id.uuidString.prefix(8).lowercased()
        switch protocolType {
        case .wireguard:
            return "wg-\(short)"
        case .vlessReality:
            return "vless-\(short)"
        }
    }

    /// 判断某个 sing-box 出站 tag 是否属于本应用管理的隧道出站
    public static func isTunnelOutboundTag(_ tag: String) -> Bool {
        tag.hasPrefix("wg-") || tag.hasPrefix("vless-")
    }

    /// 拼接后的 Endpoint 字符串
    public var endpointDisplay: String {
        if endpointHost.contains(":") && !endpointHost.hasPrefix("[") {
            return "[\(endpointHost)]:\(endpointPort)"
        }
        return "\(endpointHost):\(endpointPort)"
    }

    /// 脱敏展示私钥（WireGuard）
    public var maskedPrivateKey: String {
        Self.maskSecret(privateKey)
    }

    /// 脱敏展示 UUID（VLESS + Reality）
    public var maskedUUID: String {
        Self.maskSecret(vlessReality?.uuid ?? "")
    }

    public static func maskSecret(_ raw: String) -> String {
        guard raw.count > 10 else { return "••••••••" }
        return "\(raw.prefix(4))••••••••\(raw.suffix(4))"
    }

    /// 按协议校验隧道配置完整性
    public var validationErrors: [String] {
        var errors: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("隧道名称不能为空")
        }
        if endpointHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("缺少服务器地址")
        }
        if endpointPort <= 0 || endpointPort > 65535 {
            errors.append("服务器端口无效（需在 1-65535 之间）")
        }

        switch protocolType {
        case .wireguard:
            if privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("缺少 PrivateKey")
            }
            if addresses.isEmpty {
                errors.append("缺少本地 Interface Address")
            }
            if peerPublicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("缺少 Peer PublicKey")
            }
        case .vlessReality:
            guard let reality = vlessReality else {
                errors.append("缺少 VLESS + Reality 参数")
                return errors
            }
            let trimmedUUID = reality.uuid.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedUUID.isEmpty {
                errors.append("缺少 VLESS UUID")
            } else if UUID(uuidString: trimmedUUID) == nil {
                errors.append("UUID 格式无效（需标准 36 位 UUID）")
            }
            if reality.sni.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("缺少伪装域名（SNI）")
            }
            if reality.publicKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("缺少 Reality PublicKey（pbk）")
            }
            let sid = reality.shortId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sid.isEmpty {
                let hexSet = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
                if sid.count > 16 || sid.count % 2 != 0 || !sid.unicodeScalars.allSatisfy({ hexSet.contains($0) }) {
                    errors.append("Short ID 需为不超过 16 位的偶数长度十六进制字符串（或留空）")
                }
            }
        }
        return errors
    }
}
