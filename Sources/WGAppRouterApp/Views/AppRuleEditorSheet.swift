import SwiftUI
import WGAppRouterCore

/// 单个 App 内部叠加按目标 IP / 域名分流规则编辑器（专为 Chrome 等应用深度优化）
struct AppRuleEditorSheet: View {
    let tunnels: [WireGuardTunnel]
    let onSave: (AppPolicy) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var draftPolicy: AppPolicy
    @State private var defaultTarget: RouteTarget
    @State private var subRules: [TargetSubRule]
    @State private var editingSubRule: TargetSubRule?
    @State private var isCreatingNewSubRule: Bool = false
    @State private var presetNotice: String?

    init(policy: AppPolicy, tunnels: [WireGuardTunnel], onSave: @escaping (AppPolicy) -> Void) {
        self.tunnels = tunnels
        self.onSave = onSave
        _draftPolicy = State(initialValue: policy)
        if case .custom(let dt, let rules) = policy.mode {
            _defaultTarget = State(initialValue: dt)
            _subRules = State(initialValue: rules)
        } else {
            _defaultTarget = State(initialValue: .direct)
            _subRules = State(initialValue: [])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部应用头
            HStack(spacing: 12) {
                appIcon
                    .resizable()
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(draftPolicy.displayName) · 叠加分流规则")
                        .font(.title3.weight(.bold))
                    Text("仅对该应用（含全部子进程）生效，规则按从上到下顺序优先匹配，未命中项走该应用默认策略")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存规则") {
                    commitAndDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 区块 1：该应用的默认兜底策略 + QUIC 回落选项
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("未命中子规则时的默认流向")
                                        .font(.subheadline.weight(.semibold))
                                    Text("例如：选「直连」+ 下面添加走 WG 的域名；或选「走 WireGuard」+ 下面添加直连的国内/内网域名")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Picker("默认流向", selection: $defaultTarget) {
                                    Text("默认直连").tag(RouteTarget.direct)
                                    if tunnels.count <= 1 {
                                        Text("默认走主隧道").tag(RouteTarget.tunnel(nil))
                                    } else {
                                        Text("默认走主线路").tag(RouteTarget.tunnel(nil))
                                        ForEach(tunnels) { t in
                                            Text("默认走：[\(t.protocolType.shortBadge)] \(t.name)").tag(RouteTarget.tunnel(t.id))
                                        }
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 190)
                            }

                            Divider()

                            Toggle(isOn: $draftPolicy.disableQUIC) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("禁用 QUIC (UDP/443) 自动回落 TCP（浏览器推荐排错项）")
                                        .font(.subheadline.weight(.medium))
                                    Text("Chrome 等浏览器默认优先走 QUIC；若发现个别 HTTPS 站点域名识别不稳，开启此项可让浏览器无缝回落 TCP/TLS，实现 100% 精准域名分流。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(6)
                    }

                    // 区块 2：快捷预设模板
                    VStack(alignment: .leading, spacing: 8) {
                        Text("快捷添加常用模板")
                            .font(.subheadline.weight(.semibold))

                        // 最推荐：中国大陆全量直连一键预设（geosite-cn + geoip-cn）
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("推荐：中国大陆全量直连（geosite-cn + geoip-cn）")
                                    .font(.subheadline.weight(.semibold))
                                Text("自动将默认流向设为「走 WireGuard」，中国大陆全量域名（9,600+ 条）与全量 IP 段（8,100+ 段）自动直连，海外站点及所有关联 CDN 全自动走 WireGuard。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                applyChinaFullDirectPreset()
                            } label: {
                                Label("一键配置大陆全量直连", systemImage: "globe.asia.australia.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))

                        if let presetNotice {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                Text(presetNotice).font(.caption)
                            }
                            .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Button {
                                appendPresetAIAndDev()
                            } label: {
                                Label("AI 与开发常用走 WG", systemImage: "sparkles")
                            }
                            .controlSize(.small)

                            Button {
                                appendPresetPrivateLAN(target: .direct)
                            } label: {
                                Label("局域网 IP 直连", systemImage: "house")
                            }
                            .controlSize(.small)

                            Button {
                                appendPresetPrivateLAN(target: .tunnel(nil))
                            } label: {
                                Label("内网网段走 WG", systemImage: "building.2")
                            }
                            .controlSize(.small)
                        }
                    }

                    // 区块 3：子规则列表
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("叠加目标规则（共 \(subRules.count) 条，优先级从上到下）")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                isCreatingNewSubRule = true
                                editingSubRule = TargetSubRule(
                                    name: "",
                                    enabled: true,
                                    matchers: [],
                                    target: defaultTarget == .direct ? .tunnel(nil) : .direct
                                )
                            } label: {
                                Label("新增域名 / IP 规则", systemImage: "plus")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }

                        if subRules.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "list.bullet.rectangle")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                                Text("暂无叠加目标规则")
                                    .font(.subheadline.weight(.medium))
                                Text("点击右上角「新增域名 / IP 规则」或上方快捷模板，添加指定网站域名或 IP 网段。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                        } else {
                            VStack(spacing: 8) {
                                ForEach(Array(subRules.enumerated()), id: \.element.id) { index, rule in
                                    SubRuleRowCard(
                                        index: index,
                                        totalCount: subRules.count,
                                        rule: rule,
                                        tunnels: tunnels,
                                        onToggle: { enabled in
                                            subRules[index].enabled = enabled
                                        },
                                        onMoveUp: {
                                            guard index > 0 else { return }
                                            subRules.swapAt(index, index - 1)
                                        },
                                        onMoveDown: {
                                            guard index < subRules.count - 1 else { return }
                                            subRules.swapAt(index, index + 1)
                                        },
                                        onEdit: {
                                            isCreatingNewSubRule = false
                                            editingSubRule = rule
                                        },
                                        onDelete: {
                                            subRules.remove(at: index)
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 760, height: 610)
        .sheet(item: $editingSubRule) { rule in
            SubRuleDetailSheet(
                initialRule: rule,
                tunnels: tunnels,
                onSave: { saved in
                    if isCreatingNewSubRule {
                        subRules.insert(saved, at: 0)
                    } else if let idx = subRules.firstIndex(where: { $0.id == saved.id }) {
                        subRules[idx] = saved
                    }
                }
            )
        }
    }

    private var appIcon: Image {
        switch draftPolicy.matchType {
        case .appBundlePath(let path):
            return Image(nsImage: InstalledAppScanner.shared.icon(forAppPath: path))
        case .processName(let name):
            return Image(nsImage: InstalledAppScanner.shared.icon(forProcessName: name))
        case .processPathRegex:
            return Image(systemName: "slider.horizontal.3")
        }
    }

    private func commitAndDismiss() {
        draftPolicy.mode = .custom(defaultTarget: defaultTarget, subRules: subRules)
        onSave(draftPolicy)
        dismiss()
    }

    private func applyChinaFullDirectPreset() {
        // 将该 App 默认流向切换为走 WireGuard（若原本不是走隧道的话）
        if case .tunnel = defaultTarget {
            // 保留已选隧道
        } else {
            defaultTarget = .tunnel(nil)
        }

        let cnRule = TargetSubRule(
            name: "中国大陆全量直连（geosite-cn + geoip-cn）",
            enabled: true,
            matchers: [
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
            ],
            target: .direct
        )

        // 若已存在同规则集直连规则则原地更新并启用，避免重复添加
        if let existingIdx = subRules.firstIndex(where: { rule in
            rule.matchers.contains { $0.type == .ruleSet && $0.normalizedValue == BuiltInRuleSet.geositeCN.rawValue }
        }) {
            subRules[existingIdx].enabled = true
            subRules[existingIdx].target = .direct
            subRules[existingIdx].matchers = cnRule.matchers
        } else {
            subRules.append(cnRule)
        }

        presetNotice = "已设为「默认走 WireGuard」并启用中国大陆全量规则集（geosite-cn + geoip-cn）直连，点击右上角「保存规则」后生效。"
    }

    private func appendPresetAIAndDev() {
        let domains = [
            "openai.com", "chatgpt.com", "claude.ai", "anthropic.com",
            "google.com", "googleapis.com", "gstatic.com", "youtube.com",
            "github.com", "githubusercontent.com", "stackoverflow.com",
            "x.com", "twitter.com", "twimg.com", "t.co"
        ]
        let rule = TargetSubRule(
            name: "AI、开发与常用海外站点",
            enabled: true,
            matchers: domains.map { TargetMatcher(type: .domainSuffix, value: $0) },
            target: .tunnel(nil)
        )
        subRules.insert(rule, at: 0)
    }

    private func appendPresetPrivateLAN(target: RouteTarget) {
        let cidrs = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
        let name = target == .direct ? "局域网私有网段直连" : "公司/对端内网网段走 WG"
        let rule = TargetSubRule(
            name: name,
            enabled: true,
            matchers: cidrs.map { TargetMatcher(type: .ipCIDR, value: $0) },
            target: target
        )
        subRules.insert(rule, at: 0)
    }
}

/// 单条子规则卡片（单 App 叠加规则与全局域名规则共用）
struct SubRuleRowCard: View {
    let index: Int
    let totalCount: Int
    let rule: TargetSubRule
    let tunnels: [WireGuardTunnel]
    let onToggle: (Bool) -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { rule.enabled }, set: onToggle))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("#\(index + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                        .font(.subheadline.weight(.semibold))
                    Text(rule.target.displayName(tunnels: tunnels))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(targetColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(targetColor)
                }

                Text(matcherSummary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            HStack(spacing: 4) {
                Button(action: onMoveUp) {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(index == 0)
                .help("提高优先级")

                Button(action: onMoveDown) {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(index == totalCount - 1)
                .help("降低优先级")

                Button("编辑", action: onEdit)
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        .opacity(rule.enabled ? 1 : 0.5)
    }

    private var targetColor: Color {
        switch rule.target {
        case .direct: return .green
        case .tunnel: return .blue
        case .reject: return .red
        }
    }

    private var matcherSummary: String {
        let preview = rule.matchers.prefix(6).map { "\($0.type.title):\($0.normalizedValue)" }
        let suffix = rule.matchers.count > 6 ? " … 共 \(rule.matchers.count) 项" : ""
        return preview.joined(separator: "  |  ") + suffix
    }
}

/// 编辑/新建单条子规则（支持多行批量智能粘贴域名、URL、IP、CIDR；单 App 与全局规则共用）
struct SubRuleDetailSheet: View {
    let tunnels: [WireGuardTunnel]
    let onSave: (TargetSubRule) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var ruleId: UUID
    @State private var name: String
    @State private var enabled: Bool
    @State private var target: RouteTarget
    @State private var matchers: [TargetMatcher]

    // 快捷批量添加区
    @State private var batchInputText: String = ""
    @State private var manualType: TargetMatcherType = .domainSuffix
    @State private var manualValue: String = ""
    @State private var selectedBuiltInRuleSet: BuiltInRuleSet = .geositeCN

    init(initialRule: TargetSubRule, tunnels: [WireGuardTunnel], onSave: @escaping (TargetSubRule) -> Void) {
        self.tunnels = tunnels
        self.onSave = onSave
        _ruleId = State(initialValue: initialRule.id)
        _name = State(initialValue: initialRule.name)
        _enabled = State(initialValue: initialRule.enabled)
        _target = State(initialValue: initialRule.target)
        _matchers = State(initialValue: initialRule.matchers)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("编辑目标域名 / IP 子规则")
                    .font(.headline)
                Spacer()
                Button("取消") { dismiss() }
                Button("确定") {
                    // 若批量框还有未点击添加的文字，自动一起解析
                    if !batchInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        parseBatchInput()
                    }
                    let finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let autoName = matchers.first.map { "\($0.normalizedValue) 等 \(matchers.count) 项" } ?? "自定义目标规则"
                    let saved = TargetSubRule(
                        id: ruleId,
                        name: finalName.isEmpty ? autoName : finalName,
                        enabled: enabled,
                        matchers: matchers,
                        target: target
                    )
                    onSave(saved)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(matchers.isEmpty && batchInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("规则名称").font(.caption).foregroundStyle(.secondary)
                            TextField("例如：AI 网站 / 公司测试环境", text: $name)
                                .textFieldStyle(.roundedBorder)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("命中后动作").font(.caption).foregroundStyle(.secondary)
                            Picker("命中动作", selection: $target) {
                                Text("直连").tag(RouteTarget.direct)
                                if tunnels.count <= 1 {
                                    Text("走主隧道").tag(RouteTarget.tunnel(nil))
                                } else {
                                    Text("走主线路").tag(RouteTarget.tunnel(nil))
                                    ForEach(tunnels) { t in
                                        Text("固定走：[\(t.protocolType.shortBadge)] \(t.name)").tag(RouteTarget.tunnel(t.id))
                                    }
                                }
                                Text("阻止连接").tag(RouteTarget.reject)
                            }
                            .labelsHidden()
                            .frame(width: 170)
                        }
                    }

                    Divider()

                    // 智能多行批量导入
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("智能批量输入（每行一个，支持域名、*.后缀、URL、IP、CIDR 或 Clash 规则行）")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("识别并加入列表") {
                                parseBatchInput()
                            }
                            .controlSize(.small)
                            .disabled(batchInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        TextEditor(text: $batchInputText)
                            .font(.system(.body, design: .monospaced))
                            .frame(height: 88)
                            .padding(4)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(.quaternary, lineWidth: 1)
                            )
                        Text("示例：github.com / *.openai.com / 10.99.0.0/16 / 1.1.1.1 / DOMAIN,api.example.com")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    // 精确单条添加
                    VStack(alignment: .leading, spacing: 6) {
                        Text("按指定匹配类型精确添加")
                            .font(.subheadline.weight(.semibold))
                        HStack {
                            Picker("类型", selection: $manualType) {
                                ForEach(TargetMatcherType.allCases, id: \.self) { t in
                                    Text(t.title).tag(t)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 120)

                            if manualType == .ruleSet {
                                Picker("选择内置规则集", selection: $selectedBuiltInRuleSet) {
                                    ForEach(BuiltInRuleSet.allCases) { rs in
                                        Text(rs.displayName).tag(rs)
                                    }
                                }
                                .labelsHidden()

                                Button("添加") {
                                    appendUniqueMatcher(TargetMatcher(type: .ruleSet, value: selectedBuiltInRuleSet.rawValue))
                                }
                            } else {
                                TextField(manualType.placeholder, text: $manualValue)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { addManualMatcher() }

                                Button("添加") { addManualMatcher() }
                                    .disabled(manualValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }

                    Divider()

                    // 已添加的匹配条件列表
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("已包含的匹配条件（\(matchers.count) 项，命中任意一项即生效）")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if !matchers.isEmpty {
                                Button("清空") { matchers.removeAll() }
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .buttonStyle(.borderless)
                            }
                        }

                        if matchers.isEmpty {
                            Text("暂未添加任何域名或 IP 条件")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 8)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 6) {
                                ForEach(matchers) { item in
                                    HStack(spacing: 6) {
                                        Text(item.type.title)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                        Text(item.normalizedValue)
                                            .font(.caption.monospaced())
                                            .lineLimit(1)
                                        Spacer()
                                        Button {
                                            matchers.removeAll { $0.id == item.id }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 640, height: 560)
    }

    private func parseBatchInput() {
        let lines = batchInputText.components(separatedBy: .newlines)
        for line in lines {
            if let detected = TargetMatcher.autoDetect(from: line) {
                appendUniqueMatcher(detected)
            }
        }
        batchInputText = ""
    }

    private func addManualMatcher() {
        let trimmed = manualValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appendUniqueMatcher(TargetMatcher(type: manualType, value: trimmed))
        manualValue = ""
    }

    private func appendUniqueMatcher(_ matcher: TargetMatcher) {
        let norm = matcher.normalizedValue
        guard !norm.isEmpty else { return }
        let exists = matchers.contains { $0.type == matcher.type && $0.normalizedValue == norm }
        if !exists {
            matchers.append(TargetMatcher(type: matcher.type, value: norm))
        }
    }
}
