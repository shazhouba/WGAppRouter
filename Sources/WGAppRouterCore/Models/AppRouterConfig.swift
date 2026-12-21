import Foundation

/// DNS 分流策略模式
public enum DNSStrategy: String, Codable, CaseIterable, Sendable {
    /// 智能 FakeIP 分流（默认推荐）：所有 App 统一防 DNS 污染，按最终出口自动选隧道 DNS 或本地 DNS
    case smartFakeIP
    /// 真实 IP · 本地 DNS 优先：仅 WG 域名规则走隧道 DNS，其余走本地物理 DNS
    case ruleLinkedLocalDefault
    /// 真实 IP · 隧道 DNS 优先：明确直连的域名走本地 DNS，其余走隧道 DNS
    case ruleLinkedTunnelDefault

    public var title: String {
        switch self {
        case .smartFakeIP:
            return "智能 FakeIP 分流（推荐：按出口自动选 DNS，彻底防 DNS 污染）"
        case .ruleLinkedLocalDefault:
            return "真实 IP · 本地 DNS 优先（仅 WG 域名规则走隧道 DNS）"
        case .ruleLinkedTunnelDefault:
            return "真实 IP · 隧道 DNS 优先（明确直连域名走本地 DNS）"
        }
    }
}

/// sing-box 内核日志输出级别
public enum SingBoxLogLevel: String, Codable, CaseIterable, Sendable {
    /// 仅记录警告与错误（日常推荐，避免连接日志迅速膨胀）
    case warn
    /// 记录每条连接与 DNS 详情（排查分流问题时临时开启）
    case info
    /// 仅记录严重错误
    case error

    public var title: String {
        switch self {
        case .warn:
            return "警告与错误（warn · 推荐，省磁盘）"
        case .info:
            return "详细连接日志（info · 排错模式）"
        case .error:
            return "仅严重错误（error · 最精简）"
        }
    }
}

/// 高级网络设置
public struct NetworkSettings: Codable, Equatable, Hashable, Sendable {
    /// 自动放行私有/局域网地址（10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 127.0.0.0/8 等），避免本地设备失联
    public var bypassPrivateNetworks: Bool
    /// TUN 虚拟网卡地址（默认 172.19.0.1/30，与大多数家庭和企业网段无冲突）
    public var tunAddressIPv4: String
    /// 是否启用 IPv6 TUN 地址（如 WireGuard 接口包含 IPv6 时推荐开启）
    public var enableIPv6: Bool
    /// DNS 策略
    public var dnsStrategy: DNSStrategy
    /// 本地兜底 DNS（自动探测物理网卡 DHCP DNS 失败时使用）
    public var fallbackLocalDNS: String
    /// Clash API 监控端口（供本机 App 实时展示活跃连接与流量）
    public var clashAPIPort: Int
    /// Clash API 鉴权密钥（随机生成，仅本机可用）
    public var clashAPISecret: String
    /// 严格路由模式（strict_route）
    public var strictRoute: Bool
    /// 是否每周自动静默更新规则集（geosite-cn / geoip-cn）
    public var autoUpdateRuleSetsWeekly: Bool
    /// sing-box 内核日志输出级别（默认 warn，避免日志文件膨胀）
    public var singBoxLogLevel: SingBoxLogLevel

    public init(
        bypassPrivateNetworks: Bool = true,
        tunAddressIPv4: String = "172.19.0.1/30",
        enableIPv6: Bool = false,
        dnsStrategy: DNSStrategy = .smartFakeIP,
        fallbackLocalDNS: String = "223.5.5.5",
        clashAPIPort: Int = 19090,
        clashAPISecret: String = UUID().uuidString.replacingOccurrences(of: "-", with: ""),
        strictRoute: Bool = false,
        autoUpdateRuleSetsWeekly: Bool = true,
        singBoxLogLevel: SingBoxLogLevel = .warn
    ) {
        self.bypassPrivateNetworks = bypassPrivateNetworks
        self.tunAddressIPv4 = tunAddressIPv4
        self.enableIPv6 = enableIPv6
        self.dnsStrategy = dnsStrategy
        self.fallbackLocalDNS = fallbackLocalDNS
        self.clashAPIPort = clashAPIPort
        self.clashAPISecret = clashAPISecret
        self.strictRoute = strictRoute
        self.autoUpdateRuleSetsWeekly = autoUpdateRuleSetsWeekly
        self.singBoxLogLevel = singBoxLogLevel
    }

    private enum CodingKeys: String, CodingKey {
        case bypassPrivateNetworks
        case tunAddressIPv4
        case enableIPv6
        case dnsStrategy
        case fallbackLocalDNS
        case clashAPIPort
        case clashAPISecret
        case strictRoute
        case autoUpdateRuleSetsWeekly
        case singBoxLogLevel
    }

    /// 兼容旧版 config.json 解码（缺省字段自动使用默认值，不丢失现有隧道与分流配置）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.bypassPrivateNetworks = try c.decodeIfPresent(Bool.self, forKey: .bypassPrivateNetworks) ?? true
        self.tunAddressIPv4 = try c.decodeIfPresent(String.self, forKey: .tunAddressIPv4) ?? "172.19.0.1/30"
        self.enableIPv6 = try c.decodeIfPresent(Bool.self, forKey: .enableIPv6) ?? false
        self.dnsStrategy = try c.decodeIfPresent(DNSStrategy.self, forKey: .dnsStrategy) ?? .smartFakeIP
        self.fallbackLocalDNS = try c.decodeIfPresent(String.self, forKey: .fallbackLocalDNS) ?? "223.5.5.5"
        self.clashAPIPort = try c.decodeIfPresent(Int.self, forKey: .clashAPIPort) ?? 19090
        self.clashAPISecret = try c.decodeIfPresent(String.self, forKey: .clashAPISecret)
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.strictRoute = try c.decodeIfPresent(Bool.self, forKey: .strictRoute) ?? false
        self.autoUpdateRuleSetsWeekly = try c.decodeIfPresent(Bool.self, forKey: .autoUpdateRuleSetsWeekly) ?? true
        self.singBoxLogLevel = try c.decodeIfPresent(SingBoxLogLevel.self, forKey: .singBoxLogLevel) ?? .warn
    }
}

/// 顶层持久化配置
public struct AppRouterConfig: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    /// 隧道列表（支持 WireGuard 与 VLESS + Reality 多线路共存与热切换）
    public var tunnels: [WireGuardTunnel]
    public var defaultTunnelId: UUID?
    public var globalMode: GlobalSplitMode
    public var appPolicies: [AppPolicy]
    /// 全局域名 / IP 分流规则（跨所有 App 与 CLI 进程生效，位于单 App 策略之后、全局默认兜底之前）
    public var globalTargetRules: [TargetSubRule]
    public var networkSettings: NetworkSettings

    public init(
        schemaVersion: Int = 4,
        tunnels: [WireGuardTunnel] = [],
        defaultTunnelId: UUID? = nil,
        globalMode: GlobalSplitMode = .whitelist,
        appPolicies: [AppPolicy] = [],
        globalTargetRules: [TargetSubRule] = [],
        networkSettings: NetworkSettings = NetworkSettings()
    ) {
        self.schemaVersion = schemaVersion
        self.tunnels = tunnels
        self.defaultTunnelId = defaultTunnelId
        self.globalMode = globalMode
        self.appPolicies = appPolicies
        self.globalTargetRules = globalTargetRules
        self.networkSettings = networkSettings
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case tunnels
        case defaultTunnelId
        case globalMode
        case appPolicies
        case globalTargetRules
        case networkSettings
    }

    /// 100% 向下兼容旧版 config.json（缺省 globalTargetRules 自动解码为空数组）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 4
        self.tunnels = try c.decodeIfPresent([WireGuardTunnel].self, forKey: .tunnels) ?? []
        self.defaultTunnelId = try c.decodeIfPresent(UUID.self, forKey: .defaultTunnelId)
        self.globalMode = try c.decodeIfPresent(GlobalSplitMode.self, forKey: .globalMode) ?? .whitelist
        self.appPolicies = try c.decodeIfPresent([AppPolicy].self, forKey: .appPolicies) ?? []
        self.globalTargetRules = try c.decodeIfPresent([TargetSubRule].self, forKey: .globalTargetRules) ?? []
        self.networkSettings = try c.decodeIfPresent(NetworkSettings.self, forKey: .networkSettings) ?? NetworkSettings()
    }

    /// 获取当前默认 WireGuard 隧道
    public var activeDefaultTunnel: WireGuardTunnel? {
        if let defaultTunnelId,
           let matched = tunnels.first(where: { $0.id == defaultTunnelId && $0.enabled }) {
            return matched
        }
        return tunnels.first(where: \.enabled) ?? tunnels.first
    }

    /// 解析目标动作对应的隧道（支持多线路扩展）
    public func resolveTunnel(for id: UUID?) -> WireGuardTunnel? {
        if let id, let exact = tunnels.first(where: { $0.id == id && $0.enabled }) {
            return exact
        }
        return activeDefaultTunnel
    }

    /// 首次启动时的默认初始配置（预置 Chrome 示例，默认不强行开启，方便开箱即用）
    public static func makeDefault() -> AppRouterConfig {
        let chromePath = "/Applications/Google Chrome.app"
        var initialPolicies: [AppPolicy] = []
        if FileManager.default.fileExists(atPath: chromePath) {
            let sampleSubRule = TargetSubRule(
                name: "示例：指定网站走 WireGuard",
                enabled: false,
                matchers: [
                    TargetMatcher(type: .domainSuffix, value: "ipinfo.io"),
                    TargetMatcher(type: .domainSuffix, value: "ifconfig.me")
                ],
                target: .tunnel(nil)
            )
            initialPolicies.append(
                AppPolicy(
                    displayName: "Google Chrome",
                    bundleIdentifier: "com.google.Chrome",
                    matchType: .appBundlePath(chromePath),
                    mode: .custom(defaultTarget: .direct, subRules: [sampleSubRule]),
                    enabled: true,
                    disableQUIC: false
                )
            )
        }
        return AppRouterConfig(
            tunnels: [],
            defaultTunnelId: nil,
            globalMode: .whitelist,
            appPolicies: initialPolicies,
            networkSettings: NetworkSettings()
        )
    }
}
