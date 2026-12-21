import Foundation

/// 内置标准 sing-box 二进制规则集（.srs）定义
public enum BuiltInRuleSet: String, Codable, CaseIterable, Identifiable, Sendable {
    case geositeCN = "geosite-cn"
    case geoipCN = "geoip-cn"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .geositeCN: return "中国大陆全量域名 (geosite-cn)"
        case .geoipCN: return "中国大陆全量 IP (geoip-cn)"
        }
    }

    public var shortName: String {
        switch self {
        case .geositeCN: return "大陆全量域名"
        case .geoipCN: return "大陆全量 IP"
        }
    }

    public var fileName: String {
        "\(rawValue).srs"
    }

    public var isIPRuleSet: Bool {
        switch self {
        case .geositeCN: return false
        case .geoipCN: return true
        }
    }

    public var sourceDescription: String {
        switch self {
        case .geositeCN: return "SagerNet/sing-geosite (上游 v2fly/domain-list-community)"
        case .geoipCN: return "SagerNet/sing-geoip (上游 MaxMind + APNIC/CNNIC)"
        }
    }

    /// 官方源优先 + jsDelivr 镜像自动回退列表（全部指向 SagerNet 官方仓库）
    public var downloadURLs: [String] {
        switch self {
        case .geositeCN:
            return [
                "https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-cn.srs",
                "https://fastly.jsdelivr.net/gh/SagerNet/sing-geosite@rule-set/geosite-cn.srs",
                "https://cdn.jsdelivr.net/gh/SagerNet/sing-geosite@rule-set/geosite-cn.srs"
            ]
        case .geoipCN:
            return [
                "https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-cn.srs",
                "https://fastly.jsdelivr.net/gh/SagerNet/sing-geoip@rule-set/geoip-cn.srs",
                "https://cdn.jsdelivr.net/gh/SagerNet/sing-geoip@rule-set/geoip-cn.srs"
            ]
        }
    }
}

/// 本地规则集文件状态快照（用于设置页展示与更新）
public struct RuleSetFileInfo: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var sourceDescription: String
    public var exists: Bool
    public var filePath: String?
    public var fileSizeBytes: Int64
    public var updatedAt: Date?
    public var isIPRuleSet: Bool

    public init(
        id: String,
        displayName: String,
        sourceDescription: String,
        exists: Bool,
        filePath: String?,
        fileSizeBytes: Int64,
        updatedAt: Date?,
        isIPRuleSet: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.sourceDescription = sourceDescription
        self.exists = exists
        self.filePath = filePath
        self.fileSizeBytes = fileSizeBytes
        self.updatedAt = updatedAt
        self.isIPRuleSet = isIPRuleSet
    }
}
