import SwiftUI
import WGAppRouterCore

/// 核心页面：按 App 分流控制与单 App 叠加规则入口
struct AppRoutingView: View {
    @Bindable var viewModel: AppViewModel

    @State private var searchText: String = ""
    @State private var showingAppPicker: Bool = false
    @State private var editingCustomPolicyID: UUID?

    private var filteredPolicies: [AppPolicy] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return viewModel.config.appPolicies }
        return viewModel.config.appPolicies.filter {
            $0.displayName.localizedCaseInsensitiveContains(q)
                || $0.matchType.displaySubtitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部模式控制卡片
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("应用分流策略")
                            .font(.title2.weight(.bold))
                        Text(viewModel.config.globalMode.detailDescription)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    Picker("全局模式", selection: Binding(
                        get: { viewModel.config.globalMode },
                        set: { viewModel.setGlobalMode($0) }
                    )) {
                        Text("白名单模式").tag(GlobalSplitMode.whitelist)
                        Text("黑名单模式").tag(GlobalSplitMode.blacklist)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                // 搜索与操作栏
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索已添加的 App 或进程…", text: $searchText)
                            .textFieldStyle(.plain)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))

                    Button {
                        showingAppPicker = true
                    } label: {
                        Label("添加应用 / 进程", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)

            Divider()

            // 应用策略列表
            if filteredPolicies.isEmpty {
                emptyStateView
            } else {
                List {
                    ForEach(filteredPolicies) { policy in
                        AppPolicyRow(
                            policy: policy,
                            tunnels: viewModel.config.tunnels,
                            globalMode: viewModel.config.globalMode,
                            onUpdate: { updated in
                                viewModel.upsertAppPolicy(updated)
                            },
                            onOpenCustomEditor: {
                                // 如果还不是 custom 模式，自动切换为 custom 再打开编辑器
                                if !policy.mode.isCustom {
                                    var converted = policy
                                    let defaultTarget: RouteTarget
                                    switch policy.mode {
                                    case .direct:
                                        defaultTarget = .direct
                                    case .tunnel(let tid):
                                        defaultTarget = .tunnel(tid)
                                    case .followGlobal:
                                        defaultTarget = viewModel.config.globalMode == .whitelist ? .direct : .tunnel(nil)
                                    case .custom(let dt, _):
                                        defaultTarget = dt
                                    }
                                    converted.mode = .custom(defaultTarget: defaultTarget, subRules: [])
                                    viewModel.upsertAppPolicy(converted)
                                }
                                editingCustomPolicyID = policy.id
                            },
                            onDelete: {
                                viewModel.removeAppPolicy(id: policy.id)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                }
                .listStyle(.inset)
            }
        }
        .sheet(isPresented: $showingAppPicker) {
            AppPickerSheet(viewModel: viewModel)
        }
        .sheet(item: Binding(
            get: {
                editingCustomPolicyID.flatMap { id in
                    viewModel.config.appPolicies.first(where: { $0.id == id })
                }
            },
            set: { newValue in
                editingCustomPolicyID = newValue?.id
            }
        )) { targetPolicy in
            AppRuleEditorSheet(
                policy: targetPolicy,
                tunnels: viewModel.config.tunnels,
                onSave: { updated in
                    viewModel.upsertAppPolicy(updated)
                }
            )
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "app.badge.checkmark")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text(searchText.isEmpty ? "还没有添加需要单独控制的应用" : "未找到匹配的应用")
                .font(.headline)
            Text("你可以添加任意 macOS 应用（如 Google Chrome、Telegram、终端工具），支持整应用走当前主隧道 / 直连，或在单个应用内叠加按域名/IP 分流。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                showingAppPicker = true
            } label: {
                Label("立即添加应用", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding(32)
    }
}

/// 单行 App 策略项
private struct AppPolicyRow: View {
    let policy: AppPolicy
    let tunnels: [WireGuardTunnel]
    let globalMode: GlobalSplitMode
    let onUpdate: (AppPolicy) -> Void
    let onOpenCustomEditor: () -> Void
    let onDelete: () -> Void

    private enum SimpleModeSelection: Hashable {
        case followGlobal
        case direct
        case tunnel(UUID?)
        case custom
    }

    private var currentSelection: SimpleModeSelection {
        switch policy.mode {
        case .followGlobal: return .followGlobal
        case .direct: return .direct
        case .tunnel(let id): return .tunnel(id)
        case .custom: return .custom
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { policy.enabled },
                set: { newVal in
                    var copy = policy
                    copy.enabled = newVal
                    onUpdate(copy)
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()

            appIcon
                .resizable()
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(policy.displayName)
                        .font(.body.weight(.medium))
                    Text(policy.matchType.shortBadge)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.secondary)
                    if policy.disableQUIC {
                        Text("TCP回落")
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.orange)
                    }
                }
                Text(subtitleDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            // 如果是自定义叠加模式，展示明显的规则编辑按钮
            if case .custom(let defaultTarget, let subRules) = policy.mode {
                Button {
                    onOpenCustomEditor()
                } label: {
                    let activeCount = subRules.filter(\.enabled).count
                    Label(
                        "叠加规则 (\(activeCount)) · 默认\(defaultTarget.displayName(tunnels: tunnels))",
                        systemImage: "slider.horizontal.3"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(.purple)
                .controlSize(.small)
            }

            // 策略选择器（自动支持预留多线路）
            Picker("分流方式", selection: Binding<SimpleModeSelection>(
                get: { currentSelection },
                set: { newSel in
                    var copy = policy
                    switch newSel {
                    case .followGlobal:
                        copy.mode = .followGlobal
                        onUpdate(copy)
                    case .direct:
                        copy.mode = .direct
                        onUpdate(copy)
                    case .tunnel(let id):
                        copy.mode = .tunnel(id)
                        onUpdate(copy)
                    case .custom:
                        onOpenCustomEditor()
                    }
                }
            )) {
                Text("跟随全局（\(globalMode == .whitelist ? "直连" : "走隧道")）").tag(SimpleModeSelection.followGlobal)
                Text("直连（不走隧道）").tag(SimpleModeSelection.direct)
                if tunnels.count <= 1 {
                    Text("全部走主隧道").tag(SimpleModeSelection.tunnel(nil))
                } else {
                    Text("走当前默认主线路").tag(SimpleModeSelection.tunnel(nil))
                    ForEach(tunnels) { t in
                        Text("固定走：[\(t.protocolType.shortBadge)] \(t.name)").tag(SimpleModeSelection.tunnel(t.id))
                    }
                }
                Text("自定义叠加分流…").tag(SimpleModeSelection.custom)
            }
            .labelsHidden()
            .frame(width: 175)

            Button(role: .destructive) {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("移除此应用策略")
        }
        .opacity(policy.enabled ? 1 : 0.5)
    }

    private var subtitleDescription: String {
        policy.matchType.displaySubtitle
    }

    private var appIcon: Image {
        switch policy.matchType {
        case .appBundlePath(let path):
            return Image(nsImage: InstalledAppScanner.shared.icon(forAppPath: path))
        case .processName(let name):
            return Image(nsImage: InstalledAppScanner.shared.icon(forProcessName: name))
        case .processPathRegex:
            return Image(systemName: "terminal")
        }
    }
}
