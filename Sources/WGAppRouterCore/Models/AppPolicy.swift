import Foundation

/// 全局默认分流模式
public enum GlobalSplitMode: String, Codable, CaseIterable, Sendable {
    /// 白名单模式：未命中规则的流量默认直连，仅选中的 App 走 WireGuard
    case whitelist
    /// 黑名单模式：未命中规则的流量默认走 WireGuard，选中的 App 排除直连
    case blacklist

    public var title: String {
        switch self {
        case .whitelist:
            return "白名单模式（仅指定 App 走隧道）"
        case .blacklist:
            return "黑名单模式（除排除外全局走隧道）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .whitelist:
            return "白名单模式"
        case .blacklist:
            return "黑名单模式"
        }
    }

    public var detailDescription: String {
        switch self {
        case .whitelist:
            return "默认全部直连，只让勾选的 App 或自定义子规则命中项走当前隧道线路。"
        case .blacklist:
            return "默认全局走当前隧道线路，把需要直连的 App 勾选排除即可。"
        }
    }
}

/// 匹配应用的方式
public enum AppMatchType: Codable, Equatable, Hashable, Sendable {
    /// 按 macOS .app 安装包目录前缀匹配（自动覆盖所有 Helper/Renderer 子进程，如 Chrome）
    case appBundlePath(String)
    /// 按精确进程名匹配（适合终端 CLI，如 curl、git、ssh、python3）
    case processName(String)
    /// 按可执行文件完整路径或正则匹配
    case processPathRegex(String)

    public var displaySubtitle: String {
        switch self {
        case .appBundlePath(let path):
            return path
        case .processName(let name):
            return "进程名: \(name)"
        case .processPathRegex(let regex):
            return "路径正则: \(regex)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .appBundlePath:
            return "App 包"
        case .processName:
            return "CLI 进程"
        case .processPathRegex:
            return "自定义正则"
        }
    }

    /// 规范化用于去重的键值
    public var identityKey: String {
        switch self {
        case .appBundlePath(let path):
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            return "bundle:\(trimmed.lowercased())"
        case .processName(let name):
            return "proc:\(name.lowercased())"
        case .processPathRegex(let regex):
            return "regex:\(regex)"
        }
    }
}

/// 路由出站动作（预留多线路：tunnel 持有隧道 UUID，nil 表示默认主隧道）
public enum RouteTarget: Codable, Equatable, Hashable, Sendable {
    /// 走本地物理网卡直连
    case direct
    /// 走指定 WireGuard 隧道（nil 代表当前默认主线路）
    case tunnel(UUID?)
    /// 拒绝连接（可用于屏蔽特定目标）
    case reject

    public func displayName(tunnels: [WireGuardTunnel]) -> String {
        switch self {
        case .direct:
            return "直连"
        case .tunnel(let id):
            if let id, let found = tunnels.first(where: { $0.id == id }) {
                return tunnels.count > 1 ? "\(found.protocolType.shortBadge) (\(found.name))" : "走\(found.protocolType.displayName)"
            }
            return "走主隧道"
        case .reject:
            return "阻止连接"
        }
    }
}

/// 目标匹配器类型（用于单个 App 内部的叠加分流规则，如 Chrome）
public enum TargetMatcherType: String, Codable, CaseIterable, Sendable {
    /// 域名后缀匹配（如 google.com 会同时匹配 google.com 与 *.google.com）
    case domainSuffix
    /// 精确完整域名匹配
    case domainExact
    /// 域名关键词匹配
    case domainKeyword
    /// 目标 IP 或 CIDR 网段（如 10.0.0.0/8 或 1.1.1.1/32）
    case ipCIDR
    /// 标准二进制规则集（如 geosite-cn、geoip-cn）
    case ruleSet

    public var title: String {
        switch self {
        case .domainSuffix: return "域名后缀"
        case .domainExact: return "完整域名"
        case .domainKeyword: return "域名关键词"
        case .ipCIDR: return "IP / CIDR"
        case .ruleSet: return "规则集"
        }
    }

    public var placeholder: String {
        switch self {
        case .domainSuffix: return "例如：github.com、openai.com"
        case .domainExact: return "例如：api.example.com"
        case .domainKeyword: return "例如：google"
        case .ipCIDR: return "例如：10.0.0.0/8、1.1.1.1"
        case .ruleSet: return "例如：geosite-cn、geoip-cn"
        }
    }
}

/// 单条目标匹配条件
public struct TargetMatcher: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var type: TargetMatcherType
    public var value: String

    public init(id: UUID = UUID(), type: TargetMatcherType, value: String) {
        self.id = id
        self.type = type
        self.value = value
    }

    /// 清洗用户输入值（去首尾空白、去前缀 *. 或协议头、单 IP 自动补 /32 或 /128）
    public var normalizedValue: String {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch type {
        case .domainSuffix:
            text = Self.stripURLParts(text).lowercased()
            if text.hasPrefix("*.") {
                text = String(text.dropFirst(2))
            } else if text.hasPrefix(".") {
                text = String(text.dropFirst(1))
            }
            return text
        case .domainExact:
            return Self.stripURLParts(text).lowercased()
        case .domainKeyword:
            return text.lowercased()
        case .ipCIDR:
            if !text.contains("/") {
                if text.contains(":") {
                    return "\(text)/128"
                } else if Self.looksLikeIPv4(text) {
                    return "\(text)/32"
                }
            }
            return text
        case .ruleSet:
            let lowered = text.lowercased()
            if lowered == "geosite:cn" { return BuiltInRuleSet.geositeCN.rawValue }
            if lowered == "geoip:cn" { return BuiltInRuleSet.geoipCN.rawValue }
            return lowered
        }
    }

    /// 自动识别用户输入的一行文本（支持粘贴域名、*.域名、URL、IP、CIDR、规则集）
    public static func autoDetect(from rawLine: String) -> TargetMatcher? {
        var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("//") {
            return nil
        }
        // 支持前缀写法：RULE-SET,xxx / DOMAIN-SUFFIX,xxx / DOMAIN,xxx / IP-CIDR,xxx / DOMAIN-KEYWORD,xxx
        let upper = line.uppercased()
        if upper.hasPrefix("RULE-SET,") {
            let val = String(line.dropFirst("RULE-SET,".count))
            return TargetMatcher(type: .ruleSet, value: val)
        } else if line.lowercased() == "geosite:cn" || line.lowercased() == "geosite-cn" {
            return TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue)
        } else if line.lowercased() == "geoip:cn" || line.lowercased() == "geoip-cn" {
            return TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
        } else if upper.hasPrefix("DOMAIN-SUFFIX,") {
            let val = String(line.dropFirst("DOMAIN-SUFFIX,".count))
            return TargetMatcher(type: .domainSuffix, value: val)
        } else if upper.hasPrefix("DOMAIN,") || upper.hasPrefix("DOMAIN-FULL,") {
            let parts = line.split(separator: ",", maxSplits: 1)
            if parts.count == 2 {
                return TargetMatcher(type: .domainExact, value: String(parts[1]))
            }
        } else if upper.hasPrefix("DOMAIN-KEYWORD,") {
            let val = String(line.dropFirst("DOMAIN-KEYWORD,".count))
            return TargetMatcher(type: .domainKeyword, value: val)
        } else if upper.hasPrefix("IP-CIDR,") || upper.hasPrefix("IP-CIDR6,") {
            let parts = line.split(separator: ",", maxSplits: 1)
            if parts.count == 2 {
                let rawCIDR = String(parts[1]).split(separator: ",").first.map(String.init) ?? String(parts[1])
                return TargetMatcher(type: .ipCIDR, value: rawCIDR)
            }
        }

        // 去掉 URL 协议与路径
        if line.contains("://") {
            line = stripURLParts(line)
        }

        // 判断是否为 IP 或 CIDR
        let hostPart = line.split(separator: "/").first.map(String.init) ?? line
        if looksLikeIPv4(hostPart) || looksLikeIPv6(hostPart) {
            return TargetMatcher(type: .ipCIDR, value: line)
        }

        // *.example.com 或 .example.com 明确为后缀；普通域名也默认作为域名后缀（最符合直觉）
        if line.hasPrefix("=") {
            return TargetMatcher(type: .domainExact, value: String(line.dropFirst()))
        }
        return TargetMatcher(type: .domainSuffix, value: line)
    }

    private static func stripURLParts(_ raw: String) -> String {
        var s = raw
        if let range = s.range(of: "://") {
            s = String(s[range.upperBound...])
        }
        if let slash = s.firstIndex(of: "/") {
            s = String(s[..<slash])
        }
        if let colon = s.firstIndex(of: ":"), !s.contains("]") {
            s = String(s[..<colon])
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part), num >= 0, num <= 255 else { return false }
            return true
        }
    }

    private static func looksLikeIPv6(_ s: String) -> Bool {
        guard s.contains(":") else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF:")
        return s.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

/// 单个 App 内部的一条叠加分流子规则（例如：Chrome 访问 github.com 走 WireGuard）
public struct TargetSubRule: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var matchers: [TargetMatcher]
    public var target: RouteTarget

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        matchers: [TargetMatcher],
        target: RouteTarget
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.matchers = matchers
        self.target = target
    }
}

/// 单个 App 的分流策略模式
public enum AppRoutingMode: Codable, Equatable, Hashable, Sendable {
    /// 跟随顶部全局模式（白名单直连 / 黑名单走 WG）
    case followGlobal
    /// 该 App 全部直连
    case direct
    /// 该 App 全部走指定 WireGuard 隧道（nil 表示默认主隧道）
    case tunnel(UUID?)
    /// 自定义叠加分流：先按顺序匹配 subRules，未命中则走 defaultTarget
    case custom(defaultTarget: RouteTarget, subRules: [TargetSubRule])

    public var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    public var subRuleCount: Int {
        if case .custom(_, let rules) = self {
            return rules.filter(\.enabled).count
        }
        return 0
    }
}

/// 单个 App / 进程的分流策略
public struct AppPolicy: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var displayName: String
    public var bundleIdentifier: String?
    public var matchType: AppMatchType
    public var mode: AppRoutingMode
    public var enabled: Bool
    /// 针对浏览器等应用的增强选项：禁用 UDP/443（QUIC），让其回落到 TCP/TLS，实现 100% 稳定 SNI 识别
    public var disableQUIC: Bool

    public init(
        id: UUID = UUID(),
        displayName: String,
        bundleIdentifier: String? = nil,
        matchType: AppMatchType,
        mode: AppRoutingMode,
        enabled: Bool = true,
        disableQUIC: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.matchType = matchType
        self.mode = mode
        self.enabled = enabled
        self.disableQUIC = disableQUIC
    }
}
