import Foundation

/// 引擎运行状态
public enum EngineState: String, Codable, Sendable {
    case stopped
    case starting
    case running
    case stopping
    case error

    public var displayTitle: String {
        switch self {
        case .stopped: return "未连接"
        case .starting: return "正在启动…"
        case .running: return "运行中"
        case .stopping: return "正在停止…"
        case .error: return "异常"
        }
    }
}

/// 守护进程汇报的实时状态快照
public struct DaemonStatus: Codable, Equatable, Sendable {
    public var engineState: EngineState
    public var daemonVersion: String
    public var singBoxVersion: String?
    public var singBoxPath: String?
    public var activeTunnelName: String?
    public var activeTunnelEndpoint: String?
    public var activeTunnelProtocol: TunnelProtocol?
    public var activeTunnelOutboundTag: String?
    public var globalMode: GlobalSplitMode?
    public var detectedLocalDNS: String?
    public var clashAPIPort: Int?
    public var clashAPISecret: String?
    public var startedAt: Date?
    public var lastError: String?
    public var singBoxPID: Int32?
    public var logFilesTotalBytes: Int64?

    public init(
        engineState: EngineState = .stopped,
        daemonVersion: String = "1.0.0",
        singBoxVersion: String? = nil,
        singBoxPath: String? = nil,
        activeTunnelName: String? = nil,
        activeTunnelEndpoint: String? = nil,
        activeTunnelProtocol: TunnelProtocol? = nil,
        activeTunnelOutboundTag: String? = nil,
        globalMode: GlobalSplitMode? = nil,
        detectedLocalDNS: String? = nil,
        clashAPIPort: Int? = nil,
        clashAPISecret: String? = nil,
        startedAt: Date? = nil,
        lastError: String? = nil,
        singBoxPID: Int32? = nil,
        logFilesTotalBytes: Int64? = nil
    ) {
        self.engineState = engineState
        self.daemonVersion = daemonVersion
        self.singBoxVersion = singBoxVersion
        self.singBoxPath = singBoxPath
        self.activeTunnelName = activeTunnelName
        self.activeTunnelEndpoint = activeTunnelEndpoint
        self.activeTunnelProtocol = activeTunnelProtocol
        self.activeTunnelOutboundTag = activeTunnelOutboundTag
        self.globalMode = globalMode
        self.detectedLocalDNS = detectedLocalDNS
        self.clashAPIPort = clashAPIPort
        self.clashAPISecret = clashAPISecret
        self.startedAt = startedAt
        self.lastError = lastError
        self.singBoxPID = singBoxPID
        self.logFilesTotalBytes = logFilesTotalBytes
    }
}

/// App 发送给 Daemon 的 IPC 请求
public struct DaemonRequest: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        case ping
        case status
        case start
        case stop
        case reload
        case logs
        case clearLogs
        case compiledConfigPreview
        case ruleSetStatus
        case updateRuleSets
    }

    public var action: Action
    public var config: AppRouterConfig?
    public var singBoxPath: String?
    public var logLines: Int?

    public init(
        action: Action,
        config: AppRouterConfig? = nil,
        singBoxPath: String? = nil,
        logLines: Int? = nil
    ) {
        self.action = action
        self.config = config
        self.singBoxPath = singBoxPath
        self.logLines = logLines
    }
}

/// Daemon 返回给 App 的 IPC 响应
public struct DaemonResponse: Codable, Sendable {
    public var ok: Bool
    public var message: String?
    public var status: DaemonStatus?
    public var logs: [String]?
    public var previewJSON: String?
    public var ruleSets: [RuleSetFileInfo]?

    public init(
        ok: Bool,
        message: String? = nil,
        status: DaemonStatus? = nil,
        logs: [String]? = nil,
        previewJSON: String? = nil,
        ruleSets: [RuleSetFileInfo]? = nil
    ) {
        self.ok = ok
        self.message = message
        self.status = status
        self.logs = logs
        self.previewJSON = previewJSON
        self.ruleSets = ruleSets
    }
}

/// 活跃连接条目（对接 sing-box Clash API WebSocket）
public struct LiveConnection: Identifiable, Equatable, Sendable {
    public var id: String
    public var network: String          // tcp / udp
    public var host: String             // 嗅探后的域名（优先）
    public var destinationIP: String
    public var destinationPort: String
    public var processPath: String
    public var processName: String
    public var rule: String
    public var rulePayload: String
    public var chains: [String]
    public var uploadBytes: Int64
    public var downloadBytes: Int64
    public var startTime: String

    public init(
        id: String,
        network: String,
        host: String,
        destinationIP: String,
        destinationPort: String,
        processPath: String,
        processName: String,
        rule: String,
        rulePayload: String,
        chains: [String],
        uploadBytes: Int64,
        downloadBytes: Int64,
        startTime: String
    ) {
        self.id = id
        self.network = network
        self.host = host
        self.destinationIP = destinationIP
        self.destinationPort = destinationPort
        self.processPath = processPath
        self.processName = processName
        self.rule = rule
        self.rulePayload = rulePayload
        self.chains = chains
        self.uploadBytes = uploadBytes
        self.downloadBytes = downloadBytes
        self.startTime = startTime
    }

    /// 友好展示目标地址（优先显示嗅探出来的域名）
    public var displayTarget: String {
        let primary = host.isEmpty ? destinationIP : host
        if destinationPort.isEmpty {
            return primary
        }
        return "\(primary):\(destinationPort)"
    }

    /// 从 processPath 提取所属 .app 路径（如 /Applications/Google Chrome.app）
    public var owningAppBundlePath: String? {
        guard !processPath.isEmpty else { return nil }
        let components = processPath.split(separator: "/")
        var current = ""
        for part in components {
            current += "/\(part)"
            if part.hasSuffix(".app") {
                return current
            }
        }
        return nil
    }

    /// 友好显示 App 名称或进程名
    public var displayAppName: String {
        if let appPath = owningAppBundlePath {
            let name = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            if !name.isEmpty { return name }
        }
        if !processName.isEmpty {
            return processName
        }
        if !processPath.isEmpty {
            return URL(fileURLWithPath: processPath).lastPathComponent
        }
        return "系统 / 未知"
    }

    /// 出站类型判断（兼容 WireGuard 与 VLESS + Reality 等多协议隧道）
    public var matchedTunnelTag: String? {
        chains.first { WireGuardTunnel.isTunnelOutboundTag($0) }
    }

    public var isViaTunnel: Bool {
        matchedTunnelTag != nil
    }

    /// 兼容旧属性名
    public var isViaWireGuard: Bool {
        isViaTunnel
    }

    public var isRejected: Bool {
        chains.contains { $0.lowercased().contains("block") || $0.lowercased().contains("reject") }
    }
}
