import Foundation
import SwiftUI
import Observation
import WGAppRouterCore

/// 侧边栏导航标签
enum NavigationTab: String, CaseIterable, Identifiable {
    case appRouting = "应用分流"
    case globalRules = "全局域名规则"
    case tunnels = "隧道与线路"
    case connections = "实时连接"
    case settings = "设置与日志"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .appRouting: return "app.badge.checkmark"
        case .globalRules: return "globe"
        case .tunnels: return "network.badge.shield.half.filled"
        case .connections: return "waveform.path.ecg"
        case .settings: return "gearshape"
        }
    }
}

/// 一键连通性探测结果（区分本地直连与当前主隧道状态）
struct ConnectivityProbeResult: Equatable, Sendable {
    var testedAt: Date
    var tunnelName: String
    var tunnelProtocol: TunnelProtocol
    var directDelayMs: Int?
    var directError: String?
    var tunnelDelayMs: Int?
    var tunnelError: String?

    var isDirectOK: Bool { directDelayMs != nil }
    var isTunnelOK: Bool { tunnelDelayMs != nil }

    var shortSummary: String {
        let directPart = directDelayMs.map { "直连 \($0)ms" } ?? "直连异常"
        let tunnelPart = tunnelDelayMs.map { "隧道 \($0)ms" } ?? "隧道超时"
        return "\(directPart) · \(tunnelPart)"
    }

    var diagnosisDetail: String {
        if let d = directDelayMs, let t = tunnelDelayMs {
            return "本地直连正常（\(d)ms），\(tunnelProtocol.displayName) 隧道畅通（\(t)ms）"
        }
        if let d = directDelayMs {
            let reason = tunnelError ?? "无响应"
            if tunnelProtocol == .wireguard {
                return "本地直连正常（\(d)ms），但 WireGuard 隧道\(reason)（可能遇运营商 UDP 阻断，建议切至 VLESS + Reality）"
            }
            return "本地直连正常（\(d)ms），但 \(tunnelProtocol.displayName) 隧道\(reason)"
        }
        return "本地直连异常（\(directError ?? "无网络")），请先检查 Wi-Fi 或 5G 热点连接"
    }
}

/// 顶层全局应用状态控制器
@MainActor
@Observable
final class AppViewModel {
    // 持久化配置
    var config: AppRouterConfig
    var hasUnappliedChanges: Bool = false

    // 导航与弹窗状态
    var selectedTab: NavigationTab = .appRouting {
        didSet {
            if selectedTab != oldValue {
                updateClashMonitoring()
            }
        }
    }
    var bannerMessage: String?
    var bannerIsError: Bool = false

    // 界面可见状态（用于按需启停 Clash WebSocket 订阅，彻底消除后台空转 CPU）
    var isMainWindowVisible: Bool = false
    var isMenuBarPopoverVisible: Bool = false

    // 守护服务与运行状态
    var daemonConnected: Bool = false
    var isLaunchDaemonInstalled: Bool = false
    var daemonStatus: DaemonStatus = DaemonStatus()
    var isBusy: Bool = false

    // 实时监控数据
    var uploadSpeedBytes: Int64 = 0
    var downloadSpeedBytes: Int64 = 0
    var totalUploadBytes: Int64 = 0
    var totalDownloadBytes: Int64 = 0
    var liveConnections: [LiveConnection] = []
    var liveConnectionCount: Int = 0
    var daemonLogs: [String] = []
    var compiledConfigPreview: String = ""

    // 规则集状态与更新状态
    var ruleSetInfos: [RuleSetFileInfo] = []
    var isUpdatingRuleSets: Bool = false

    // 连通性一键探测状态
    var isProbingConnectivity: Bool = false
    var lastProbeResult: ConnectivityProbeResult?

    // 本机 App 列表
    var discoveredApps: [DiscoveredApp] = []
    var isScanningApps: Bool = false

    private let store = ConfigStore()
    private let ipc = DaemonIPCClient()
    private let longIPC = DaemonIPCClient(timeoutSeconds: 95)
    private let clashClient = ClashAPIClient()
    private var pollTask: Task<Void, Never>?
    private var hasCheckedAutoRuleSetUpdate = false

    init() {
        self.config = store.load()
        self.isLaunchDaemonInstalled = DaemonInstaller.isLaunchDaemonInstalled
        self.ruleSetInfos = Self.inspectLocalRuleSetsFallback()
        startPollingDaemon()
        Task {
            await refreshInstalledApps()
            await refreshRuleSetStatus()
        }
    }

    var isEngineRunning: Bool {
        daemonStatus.engineState == .running
    }

    var canStartEngine: Bool {
        daemonConnected && config.activeDefaultTunnel != nil && !isBusy
    }

    // MARK: - Persistence & Mutation

    func saveConfig(markDirtyIfRunning: Bool = true) {
        do {
            try store.save(config)
            if markDirtyIfRunning && isEngineRunning {
                hasUnappliedChanges = true
            }
        } catch {
            showBanner("保存配置失败：\(error.localizedDescription)", isError: true)
        }
    }

    func setGlobalMode(_ mode: GlobalSplitMode) {
        guard config.globalMode != mode else { return }
        config.globalMode = mode
        saveConfig()
        if isEngineRunning {
            Task { await reloadEngine() }
        }
    }

    // MARK: - Tunnel Management (WireGuard & VLESS + Reality)

    func importWireGuardConf(_ rawText: String, preferredName: String) throws {
        let parsed = try WireGuardConfigParser.parse(rawText, defaultName: preferredName)
        if let existingDefaultId = config.defaultTunnelId,
           let idx = config.tunnels.firstIndex(where: { $0.id == existingDefaultId }),
           config.tunnels.count == 1,
           config.tunnels[idx].protocolType == .wireguard {
            // 单 WireGuard 线路模式下导入新配置时，保留 UUID 让所有 App 规则自动无缝指向新隧道
            var updated = parsed
            updated.id = existingDefaultId
            config.tunnels[idx] = updated
        } else {
            config.tunnels.append(parsed)
            if config.defaultTunnelId == nil {
                config.defaultTunnelId = parsed.id
            }
        }
        saveConfig()
        showBanner("已导入 WireGuard 配置「\(parsed.name)」", isError: false)
    }

    func addNewWireGuardTunnel(_ rawText: String, preferredName: String) throws {
        let parsed = try WireGuardConfigParser.parse(rawText, defaultName: preferredName)
        config.tunnels.append(parsed)
        if config.defaultTunnelId == nil {
            config.defaultTunnelId = parsed.id
        }
        saveConfig()
        showBanner("已新增 WireGuard 线路「\(parsed.name)」", isError: false)
    }

    /// 智能识别粘贴文本：自动支持 vless:// 分享链接或标准 WireGuard .conf
    @discardableResult
    func importSmartPastedConfig(_ rawText: String, preferredName: String, addNew: Bool) throws -> WireGuardTunnel {
        if VLESSLinkParser.looksLikeVLESSLink(rawText) {
            let parsed = try VLESSLinkParser.parse(
                rawText,
                defaultName: preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : preferredName
            )
            config.tunnels.append(parsed)
            if config.defaultTunnelId == nil {
                config.defaultTunnelId = parsed.id
            }
            saveConfig()
            showBanner("已导入 VLESS + Reality 线路「\(parsed.name)」", isError: false)
            return parsed
        } else {
            let fallbackName = preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "WireGuard 隧道"
                : preferredName
            if addNew {
                try addNewWireGuardTunnel(rawText, preferredName: fallbackName)
            } else {
                try importWireGuardConf(rawText, preferredName: fallbackName)
            }
            return config.tunnels.last ?? config.activeDefaultTunnel!
        }
    }

    /// 添加由「一键生成 Reality 配置」生成的客户端线路
    func addGeneratedRealityTunnel(_ tunnel: WireGuardTunnel, setAsDefault: Bool) {
        config.tunnels.append(tunnel)
        if setAsDefault || config.defaultTunnelId == nil {
            config.defaultTunnelId = tunnel.id
        }
        lastProbeResult = nil
        saveConfig()
        if setAsDefault {
            showBanner("已导入「\(tunnel.name)」并设为主线路；请确认 Ubuntu 服务端已启动后再连接或重载", isError: false)
        } else {
            showBanner("已添加 VLESS + Reality 线路「\(tunnel.name)」", isError: false)
        }
    }

    /// 生成 Reality 服务端+客户端一键部署套件
    func generateRealityDeploymentBundle(request: RealityDeploymentRequest) throws -> RealityDeploymentBundle {
        try RealityDeploymentGenerator.generateBundle(
            request: request,
            singBoxPath: daemonStatus.singBoxPath ?? AppPaths.discoverSingBoxBinary()
        )
    }

    func deleteTunnel(id: UUID) {
        config.tunnels.removeAll { $0.id == id }
        if config.defaultTunnelId == id {
            if let firstEnabled = config.tunnels.first(where: \.enabled) {
                config.defaultTunnelId = firstEnabled.id
            } else if !config.tunnels.isEmpty {
                config.tunnels[0].enabled = true
                config.defaultTunnelId = config.tunnels[0].id
            } else {
                config.defaultTunnelId = nil
            }
        }
        lastProbeResult = nil
        saveConfig()
    }

    func setDefaultTunnel(id: UUID) {
        switchActiveTunnel(id: id, autoReloadIfRunning: false)
    }

    /// 切换默认主线路；若目标线路此前处于未启用状态则自动恢复启用，可选在引擎运行中自动平滑热重载生效
    func switchActiveTunnel(id: UUID, autoReloadIfRunning: Bool = true) {
        guard let idx = config.tunnels.firstIndex(where: { $0.id == id }) else {
            return
        }
        let isAlreadyActiveDefault = (config.activeDefaultTunnel?.id == id)
        let wasDisabled = !config.tunnels[idx].enabled
        guard !isAlreadyActiveDefault || wasDisabled || config.defaultTunnelId != id else {
            return
        }
        config.tunnels[idx].enabled = true
        config.defaultTunnelId = id
        let target = config.tunnels[idx]
        lastProbeResult = nil
        saveConfig()
        if autoReloadIfRunning && isEngineRunning {
            Task {
                await reloadEngine(successMessage: "已切换主线路为「\(target.name)」[\(target.protocolType.shortBadge)]")
            }
        } else {
            showBanner("已将「\(target.name)」设为默认主线路", isError: false)
        }
    }

    /// 一键测试本地直连与当前主隧道的端到端延迟
    func probeConnectivity() async {
        guard !isProbingConnectivity else { return }
        guard isEngineRunning,
              let port = daemonStatus.clashAPIPort,
              let secret = daemonStatus.clashAPISecret,
              let activeTunnel = config.activeDefaultTunnel else {
            showBanner("请先启动分流引擎后再测试连通性", isError: true)
            return
        }

        let tunnelTag = daemonStatus.activeTunnelOutboundTag ?? activeTunnel.outboundTag
        let tunnelName = daemonStatus.activeTunnelName ?? activeTunnel.name
        let tunnelProtocol = daemonStatus.activeTunnelProtocol ?? activeTunnel.protocolType

        isProbingConnectivity = true
        defer { isProbingConnectivity = false }

        async let directProbe = clashClient.measureOutboundDelay(
            tag: "direct",
            testURL: "http://connect.rom.miui.com/generate_204",
            timeoutMs: 4500,
            port: port,
            secret: secret
        )
        async let tunnelProbe = clashClient.measureOutboundDelay(
            tag: tunnelTag,
            testURL: "https://www.gstatic.com/generate_204",
            timeoutMs: 6000,
            port: port,
            secret: secret
        )

        let (directRes, tunnelRes) = await (directProbe, tunnelProbe)
        let result = ConnectivityProbeResult(
            testedAt: Date(),
            tunnelName: tunnelName,
            tunnelProtocol: tunnelProtocol,
            directDelayMs: directRes.delayMs,
            directError: directRes.errorMessage,
            tunnelDelayMs: tunnelRes.delayMs,
            tunnelError: tunnelRes.errorMessage
        )
        lastProbeResult = result
        showBanner(result.diagnosisDetail, isError: !result.isTunnelOK)
    }

    // MARK: - App Policy Management

    func upsertAppPolicy(_ policy: AppPolicy) {
        if let idx = config.appPolicies.firstIndex(where: { $0.id == policy.id }) {
            config.appPolicies[idx] = policy
        } else if let sameIdx = config.appPolicies.firstIndex(where: { $0.matchType.identityKey == policy.matchType.identityKey }) {
            var merged = policy
            merged.id = config.appPolicies[sameIdx].id
            config.appPolicies[sameIdx] = merged
        } else {
            config.appPolicies.insert(policy, at: 0)
        }
        saveConfig()
    }

    func removeAppPolicy(id: UUID) {
        config.appPolicies.removeAll { $0.id == id }
        saveConfig()
    }

    /// 从实时连接列表右键一键添加单 App 叠加域名/IP 规则（核心高频体验）
    func quickAddRuleFromConnection(
        _ conn: LiveConnection,
        useIPInsteadOfDomain: Bool,
        target: RouteTarget
    ) {
        let matcher: TargetMatcher
        if useIPInsteadOfDomain || conn.host.isEmpty {
            guard !conn.destinationIP.isEmpty else { return }
            matcher = TargetMatcher(type: .ipCIDR, value: conn.destinationIP)
        } else {
            matcher = TargetMatcher(type: .domainSuffix, value: conn.host)
        }

        // 定位所属 App（优先匹配 .app 包路径，否则按进程名）
        let matchType: AppMatchType
        let displayName = conn.displayAppName
        if let bundlePath = conn.owningAppBundlePath {
            matchType = .appBundlePath(bundlePath)
        } else if !conn.processName.isEmpty {
            matchType = .processName(conn.processName)
        } else {
            showBanner("无法识别该连接所属应用进程", isError: true)
            return
        }

        let ruleName = "\(matcher.normalizedValue) → \(target.displayName(tunnels: config.tunnels))"
        let newSubRule = TargetSubRule(
            name: ruleName,
            enabled: true,
            matchers: [matcher],
            target: target
        )

        if let idx = config.appPolicies.firstIndex(where: { $0.matchType.identityKey == matchType.identityKey }) {
            var policy = config.appPolicies[idx]
            policy.enabled = true
            switch policy.mode {
            case .custom(let defaultTarget, var subRules):
                subRules.insert(newSubRule, at: 0)
                policy.mode = .custom(defaultTarget: defaultTarget, subRules: subRules)
            case .direct:
                policy.mode = .custom(defaultTarget: .direct, subRules: [newSubRule])
            case .tunnel(let tid):
                policy.mode = .custom(defaultTarget: .tunnel(tid), subRules: [newSubRule])
            case .followGlobal:
                let fallbackDefault: RouteTarget = config.globalMode == .whitelist ? .direct : .tunnel(nil)
                policy.mode = .custom(defaultTarget: fallbackDefault, subRules: [newSubRule])
            }
            config.appPolicies[idx] = policy
        } else {
            let fallbackDefault: RouteTarget = config.globalMode == .whitelist ? .direct : .tunnel(nil)
            let policy = AppPolicy(
                displayName: displayName,
                matchType: matchType,
                mode: .custom(defaultTarget: fallbackDefault, subRules: [newSubRule]),
                enabled: true
            )
            config.appPolicies.insert(policy, at: 0)
        }

        saveConfig()
        showBanner("已为「\(displayName)」添加规则：\(ruleName)", isError: false)
    }

    // MARK: - Global Domain / IP Rules Management

    func upsertGlobalTargetRule(_ rule: TargetSubRule, insertAtTop: Bool = true) {
        if let idx = config.globalTargetRules.firstIndex(where: { $0.id == rule.id }) {
            config.globalTargetRules[idx] = rule
        } else if insertAtTop {
            config.globalTargetRules.insert(rule, at: 0)
        } else {
            config.globalTargetRules.append(rule)
        }
        saveConfig()
    }

    func removeGlobalTargetRule(id: UUID) {
        config.globalTargetRules.removeAll { $0.id == id }
        saveConfig()
    }

    func toggleGlobalTargetRule(id: UUID, enabled: Bool) {
        guard let idx = config.globalTargetRules.firstIndex(where: { $0.id == id }) else { return }
        config.globalTargetRules[idx].enabled = enabled
        saveConfig()
    }

    func moveGlobalTargetRule(from sourceIndex: Int, to targetIndex: Int) {
        guard config.globalTargetRules.indices.contains(sourceIndex),
              config.globalTargetRules.indices.contains(targetIndex),
              sourceIndex != targetIndex else {
            return
        }
        config.globalTargetRules.swapAt(sourceIndex, targetIndex)
        saveConfig()
    }

    /// 从实时连接列表右键一键添加全局域名/IP 规则（跨所有 App 与 CLI 生效）
    func quickAddGlobalRuleFromConnection(
        _ conn: LiveConnection,
        useIPInsteadOfDomain: Bool,
        target: RouteTarget
    ) {
        let matcher: TargetMatcher
        if useIPInsteadOfDomain || conn.host.isEmpty {
            guard !conn.destinationIP.isEmpty else { return }
            matcher = TargetMatcher(type: .ipCIDR, value: conn.destinationIP)
        } else {
            matcher = TargetMatcher(type: .domainSuffix, value: conn.host)
        }

        let targetLabel = target.displayName(tunnels: config.tunnels)
        let ruleName = "全局：\(matcher.normalizedValue) → \(targetLabel)"
        let newRule = TargetSubRule(
            name: ruleName,
            enabled: true,
            matchers: [matcher],
            target: target
        )
        upsertGlobalTargetRule(newRule, insertAtTop: true)
        showBanner("已添加全局规则：\(matcher.normalizedValue) → \(targetLabel)（所有 App/CLI 生效）", isError: false)
    }

    // MARK: - Engine Control

    func toggleEngine() async {
        if isEngineRunning {
            await stopEngine()
        } else {
            await startEngine()
        }
    }

    func startEngine() async {
        guard !isBusy else { return }
        if !daemonConnected {
            showBanner("后台服务尚未运行，请先前往「设置与日志」点击「安装后台服务」", isError: true)
            selectedTab = .settings
            return
        }
        guard config.activeDefaultTunnel != nil else {
            showBanner("请先在「隧道与线路」中导入 WireGuard .conf 或生成 VLESS + Reality 线路", isError: true)
            selectedTab = .tunnels
            return
        }

        isBusy = true
        defer { isBusy = false }
        saveConfig(markDirtyIfRunning: false)

        do {
            let singBoxPath = AppPaths.discoverSingBoxBinary()
            let resp = try await ipc.send(
                DaemonRequest(action: .start, config: config, singBoxPath: singBoxPath)
            )
            if let status = resp.status {
                applyDaemonStatus(status)
            }
            if resp.ok {
                hasUnappliedChanges = false
                lastProbeResult = nil
                let activeDesc = config.activeDefaultTunnel.map { "（\($0.name) · \($0.protocolType.shortBadge)）" } ?? ""
                showBanner("分流引擎已启动\(activeDesc)", isError: false)
            } else {
                showBanner(resp.message ?? "启动失败", isError: true)
            }
        } catch {
            daemonConnected = false
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func stopEngine() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            let resp = try await ipc.send(DaemonRequest(action: .stop))
            if let status = resp.status {
                applyDaemonStatus(status)
            }
            hasUnappliedChanges = false
            lastProbeResult = nil
            showBanner("已停止分流引擎", isError: false)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func reloadEngine(successMessage: String = "新规则已热重载生效") async {
        guard !isBusy else { return }
        guard isEngineRunning else {
            await startEngine()
            return
        }
        isBusy = true
        defer { isBusy = false }
        saveConfig(markDirtyIfRunning: false)

        do {
            let singBoxPath = AppPaths.discoverSingBoxBinary()
            let resp = try await ipc.send(
                DaemonRequest(action: .reload, config: config, singBoxPath: singBoxPath)
            )
            if let status = resp.status {
                applyDaemonStatus(status)
            }
            if resp.ok {
                hasUnappliedChanges = false
                lastProbeResult = nil
                showBanner(successMessage, isError: false)
            } else {
                showBanner(resp.message ?? "重载失败", isError: true)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Daemon Service Installation

    func installBackgroundDaemon() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        do {
            try await DaemonInstaller.installOrUpdateDaemon()
            isLaunchDaemonInstalled = DaemonInstaller.isLaunchDaemonInstalled
            // 等待 LaunchDaemon 监听 Socket
            try? await Task.sleep(for: .milliseconds(700))
            await pollDaemonOnce()
            if daemonConnected {
                showBanner("后台特权服务安装并启动成功，后续可一键免密开关", isError: false)
                await refreshRuleSetStatus()
            } else {
                showBanner("服务已安装，正在初始化中，请稍候 1-2 秒…", isError: false)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func uninstallBackgroundDaemon() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        if isEngineRunning {
            _ = try? await ipc.send(DaemonRequest(action: .stop))
        }

        do {
            try await DaemonInstaller.uninstallDaemon()
            isLaunchDaemonInstalled = DaemonInstaller.isLaunchDaemonInstalled
            daemonConnected = false
            daemonStatus = DaemonStatus()
            clashClient.disconnect()
            liveConnections = []
            liveConnectionCount = 0
            uploadSpeedBytes = 0
            downloadSpeedBytes = 0
            showBanner("后台服务已彻底卸载并清理干净", isError: false)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    // MARK: - Logs & Preview & Connections

    func refreshLogs() async {
        guard daemonConnected else { return }
        if let resp = try? await ipc.send(DaemonRequest(action: .logs, logLines: 250)) {
            if let status = resp.status {
                daemonStatus = status
            }
            if let logs = resp.logs {
                daemonLogs = logs
            }
        }
    }

    func clearDaemonLogs() async {
        guard daemonConnected else { return }
        do {
            let resp = try await ipc.send(DaemonRequest(action: .clearLogs))
            if let status = resp.status {
                daemonStatus = status
            }
            if let logs = resp.logs {
                daemonLogs = logs
            } else {
                daemonLogs = []
            }
            showBanner(resp.message ?? "已清理历史运行日志", isError: !resp.ok)
        } catch {
            showBanner("清理日志失败：\(error.localizedDescription)", isError: true)
        }
    }

    func refreshRuleSetStatus() async {
        if daemonConnected,
           let resp = try? await ipc.send(DaemonRequest(action: .ruleSetStatus)),
           let items = resp.ruleSets {
            ruleSetInfos = items
            maybeAutoUpdateRuleSetsIfStale()
            return
        }
        ruleSetInfos = Self.inspectLocalRuleSetsFallback()
    }

    func updateRuleSetsNow(silent: Bool = false) async {
        guard !isUpdatingRuleSets else { return }
        guard daemonConnected else {
            if !silent {
                showBanner("请先安装并启动后台服务后再更新规则集", isError: true)
            }
            return
        }
        isUpdatingRuleSets = true
        defer { isUpdatingRuleSets = false }

        do {
            let resp = try await longIPC.send(DaemonRequest(action: .updateRuleSets))
            if let status = resp.status {
                applyDaemonStatus(status)
            }
            if let items = resp.ruleSets {
                ruleSetInfos = items
            }
            if !silent {
                showBanner(resp.message ?? (resp.ok ? "规则集更新完成" : "规则集更新失败"), isError: !resp.ok)
            }
        } catch {
            if !silent {
                showBanner("规则集更新失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func maybeAutoUpdateRuleSetsIfStale() {
        guard !hasCheckedAutoRuleSetUpdate,
              config.networkSettings.autoUpdateRuleSetsWeekly,
              daemonConnected,
              daemonStatus.daemonVersion == AppPaths.daemonVersion else {
            return
        }
        hasCheckedAutoRuleSetUpdate = true
        let sevenDays: TimeInterval = 7 * 24 * 3600
        let now = Date()
        let needsUpdate = ruleSetInfos.contains { info in
            guard info.exists, let updated = info.updatedAt else { return true }
            return now.timeIntervalSince(updated) > sevenDays
        }
        if needsUpdate {
            Task { await updateRuleSetsNow(silent: true) }
        }
    }

    private static func inspectLocalRuleSetsFallback() -> [RuleSetFileInfo] {
        let fm = FileManager.default
        return BuiltInRuleSet.allCases.map { item in
            let path = AppPaths.discoverRuleSetFile(for: item)
            if let path, let attrs = try? fm.attributesOfItem(atPath: path) {
                return RuleSetFileInfo(
                    id: item.rawValue,
                    displayName: item.displayName,
                    sourceDescription: item.sourceDescription,
                    exists: true,
                    filePath: path,
                    fileSizeBytes: (attrs[.size] as? NSNumber)?.int64Value ?? 0,
                    updatedAt: attrs[.modificationDate] as? Date,
                    isIPRuleSet: item.isIPRuleSet
                )
            }
            return RuleSetFileInfo(
                id: item.rawValue,
                displayName: item.displayName,
                sourceDescription: item.sourceDescription,
                exists: false,
                filePath: nil,
                fileSizeBytes: 0,
                updatedAt: nil,
                isIPRuleSet: item.isIPRuleSet
            )
        }
    }

    func refreshCompiledConfigPreview() {
        do {
            compiledConfigPreview = try SingBoxConfigCompiler.compile(
                config: config,
                detectedLocalDNS: daemonStatus.detectedLocalDNS
            )
        } catch {
            compiledConfigPreview = "// 无法预览配置：\n// \(error.localizedDescription)"
        }
    }

    func refreshInstalledApps() async {
        isScanningApps = true
        let apps = await InstalledAppScanner.shared.scanInstalledApps()
        discoveredApps = apps
        isScanningApps = false
    }

    func closeLiveConnection(_ conn: LiveConnection) async {
        guard let port = daemonStatus.clashAPIPort,
              let secret = daemonStatus.clashAPISecret else { return }
        await clashClient.closeConnection(id: conn.id, port: port, secret: secret)
    }

    func closeAllLiveConnections() async {
        guard let port = daemonStatus.clashAPIPort,
              let secret = daemonStatus.clashAPISecret else { return }
        await clashClient.closeAllConnections(port: port, secret: secret)
        showBanner("已断开现有长连接，新请求将立即按最新规则分流", isError: false)
    }

    // MARK: - Polling & Helpers

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        updateClashMonitoring()
        if visible {
            Task { await refreshConnectionsCountOnce() }
        }
    }

    func setMenuBarPopoverVisible(_ visible: Bool) {
        guard isMenuBarPopoverVisible != visible else { return }
        isMenuBarPopoverVisible = visible
        updateClashMonitoring()
        if visible {
            Task { await refreshConnectionsCountOnce() }
        }
    }

    private func startPollingDaemon() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollDaemonOnce()
                let isAnyUIVisible = self.isMainWindowVisible || self.isMenuBarPopoverVisible
                let intervalSeconds: Int = isAnyUIVisible ? 2 : 6
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    func pollDaemonOnce() async {
        let installed = DaemonInstaller.isLaunchDaemonInstalled
        if isLaunchDaemonInstalled != installed {
            isLaunchDaemonInstalled = installed
        }
        do {
            let resp = try await ipc.send(DaemonRequest(action: .status))
            if !daemonConnected {
                daemonConnected = true
            }
            if let status = resp.status {
                applyDaemonStatus(status)
            }
        } catch {
            if daemonConnected {
                daemonConnected = false
            }
            if daemonStatus.engineState != .stopped {
                daemonStatus.engineState = .stopped
            }
            clashClient.disconnect()
            uploadSpeedBytes = 0
            downloadSpeedBytes = 0
            if !liveConnections.isEmpty { liveConnections = [] }
            if liveConnectionCount != 0 { liveConnectionCount = 0 }
        }
    }

    private func applyDaemonStatus(_ status: DaemonStatus) {
        if daemonStatus != status {
            daemonStatus = status
        }
        updateClashMonitoring()
    }

    /// 仅在前台界面真正需要展示时才打开对应的 Clash WebSocket 订阅，后台静默时保持 0 订阅
    private func updateClashMonitoring() {
        guard daemonStatus.engineState == .running,
              let port = daemonStatus.clashAPIPort,
              let secret = daemonStatus.clashAPISecret else {
            clashClient.disconnect()
            if uploadSpeedBytes != 0 { uploadSpeedBytes = 0 }
            if downloadSpeedBytes != 0 { downloadSpeedBytes = 0 }
            if daemonStatus.engineState == .stopped {
                if !liveConnections.isEmpty { liveConnections = [] }
                if liveConnectionCount != 0 { liveConnectionCount = 0 }
            }
            return
        }

        let needTraffic = isMainWindowVisible || isMenuBarPopoverVisible
        let needConnections = isMainWindowVisible && selectedTab == .connections

        clashClient.syncMonitoring(
            port: port,
            secret: secret,
            needTraffic: needTraffic,
            needConnections: needConnections,
            onTraffic: { [weak self] sample in
                Task { @MainActor in
                    self?.uploadSpeedBytes = sample.uploadBytesPerSec
                    self?.downloadSpeedBytes = sample.downloadBytesPerSec
                }
            },
            onConnections: { [weak self] snapshot in
                Task { @MainActor in
                    self?.totalUploadBytes = snapshot.totalUpload
                    self?.totalDownloadBytes = snapshot.totalDownload
                    self?.liveConnections = snapshot.connections
                    self?.liveConnectionCount = snapshot.connections.count
                }
            }
        )
    }

    private func refreshConnectionsCountOnce() async {
        guard daemonStatus.engineState == .running,
              let port = daemonStatus.clashAPIPort,
              let secret = daemonStatus.clashAPISecret else { return }
        if let summary = await clashClient.fetchConnectionsSummary(port: port, secret: secret) {
            liveConnectionCount = summary.count
            totalUploadBytes = summary.uploadTotal
            totalDownloadBytes = summary.downloadTotal
        }
    }

    func showBanner(_ message: String, isError: Bool) {
        bannerMessage = message
        bannerIsError = isError
    }

    func clearBanner() {
        bannerMessage = nil
    }
}

/// 流量格式化工具
enum ByteFormatter {
    static func speed(_ bytesPerSec: Int64) -> String {
        "\(size(bytesPerSec))/s"
    }

    static func size(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b < 1024 { return "\(Int(b)) B" }
        if b < 1024 * 1024 { return String(format: "%.1f KB", b / 1024) }
        if b < 1024 * 1024 * 1024 { return String(format: "%.2f MB", b / (1024 * 1024)) }
        return String(format: "%.2f GB", b / (1024 * 1024 * 1024))
    }
}
