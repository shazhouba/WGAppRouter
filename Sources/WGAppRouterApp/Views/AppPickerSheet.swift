import SwiftUI
import AppKit
import WGAppRouterCore

/// 选择本机已安装应用、运行中应用或自定义 CLI 进程
struct AppPickerSheet: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    enum PickerTab: String, CaseIterable {
        case installed = "已安装应用"
        case running = "正在运行"
        case cli = "CLI 进程 / 自定义"
    }

    @State private var selectedTab: PickerTab = .installed
    @State private var searchText: String = ""
    @State private var defaultActionChoice: DefaultAddAction = .wireguard
    @State private var customProcessName: String = ""
    @State private var customPathRegex: String = ""

    enum DefaultAddAction: String, CaseIterable {
        case wireguard = "全部走 WireGuard"
        case direct = "直连（排除 WG）"
        case customSplit = "自定义叠加分流（按域名/IP）"
    }

    private var existingKeys: Set<String> {
        Set(viewModel.config.appPolicies.map(\.matchType.identityKey))
    }

    private var displayedApps: [DiscoveredApp] {
        let base = selectedTab == .running
            ? viewModel.discoveredApps.filter(\.isRunning)
            : viewModel.discoveredApps
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.path.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题
            HStack {
                Text("添加应用或进程")
                    .font(.title3.weight(.bold))
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            // Tab 与默认添加策略
            VStack(spacing: 10) {
                HStack {
                    Picker("来源", selection: $selectedTab) {
                        ForEach(PickerTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    Spacer()

                    Button {
                        browseForAppBundle()
                    } label: {
                        Label("手动选择 .app", systemImage: "folder")
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 10) {
                    Text("添加后的默认策略：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("默认策略", selection: $defaultActionChoice) {
                        ForEach(DefaultAddAction.allCases, id: \.self) { opt in
                            Text(opt.rawValue).tag(opt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240)
                    Spacer()
                }

                if selectedTab != .cli {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索本机应用名（如 Chrome、Telegram、Cursor）…", text: $searchText)
                            .textFieldStyle(.plain)
                        if viewModel.isScanningApps {
                            ProgressView().controlSize(.small)
                        } else {
                            Button {
                                Task { await viewModel.refreshInstalledApps() }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.borderless)
                            .help("重新扫描本机应用")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if selectedTab == .cli {
                cliPickerContent
            } else {
                List(displayedApps) { app in
                    let added = existingKeys.contains(AppMatchType.appBundlePath(app.path).identityKey)
                    HStack(spacing: 10) {
                        Image(nsImage: InstalledAppScanner.shared.icon(forAppPath: app.path))
                            .resizable()
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(app.name).font(.body.weight(.medium))
                                if app.isRunning {
                                    Text("运行中")
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(.green.opacity(0.15), in: Capsule())
                                        .foregroundStyle(.green)
                                }
                            }
                            Text(app.path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        if added {
                            Label("已添加", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Button("添加") {
                                addApp(app)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 640, height: 540)
        .onAppear {
            if viewModel.config.globalMode == .blacklist {
                defaultActionChoice = .direct
            }
        }
    }

    private var cliPickerContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("常用命令行工具快捷添加")
                        .font(.subheadline.weight(.semibold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: 8)], spacing: 8) {
                        ForEach(InstalledAppScanner.commonCLIProcesses, id: \.name) { item in
                            let key = AppMatchType.processName(item.name).identityKey
                            let added = existingKeys.contains(key)
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.body.monospaced().weight(.medium))
                                    Text(item.desc).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(added ? "已有" : "添加") {
                                    addProcessName(item.name)
                                }
                                .controlSize(.small)
                                .disabled(added)
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("按进程名精确添加")
                        .font(.subheadline.weight(.semibold))
                    HStack {
                        TextField("输入可执行进程名，例如：python3、gh、kubectl", text: $customProcessName)
                            .textFieldStyle(.roundedBorder)
                        Button("添加进程") {
                            let trimmed = customProcessName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            addProcessName(trimmed)
                            customProcessName = ""
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(customProcessName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("高级：按可执行文件路径正则添加")
                        .font(.subheadline.weight(.semibold))
                    HStack {
                        TextField("例如：^/opt/homebrew/Cellar/python.*", text: $customPathRegex)
                            .textFieldStyle(.roundedBorder)
                        Button("添加正则") {
                            let trimmed = customPathRegex.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            let policy = AppPolicy(
                                displayName: trimmed,
                                matchType: .processPathRegex(trimmed),
                                mode: makeInitialMode()
                            )
                            viewModel.upsertAppPolicy(policy)
                            customPathRegex = ""
                        }
                        .buttonStyle(.bordered)
                        .disabled(customPathRegex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding(16)
        }
    }

    private func makeInitialMode() -> AppRoutingMode {
        switch defaultActionChoice {
        case .wireguard:
            return .tunnel(nil)
        case .direct:
            return .direct
        case .customSplit:
            let fallback: RouteTarget = viewModel.config.globalMode == .whitelist ? .direct : .tunnel(nil)
            return .custom(defaultTarget: fallback, subRules: [])
        }
    }

    private func addApp(_ app: DiscoveredApp) {
        let policy = AppPolicy(
            displayName: app.name,
            bundleIdentifier: app.bundleIdentifier,
            matchType: .appBundlePath(app.path),
            mode: makeInitialMode(),
            enabled: true
        )
        viewModel.upsertAppPolicy(policy)
    }

    private func addProcessName(_ name: String) {
        let policy = AppPolicy(
            displayName: name,
            matchType: .processName(name),
            mode: makeInitialMode(),
            enabled: true
        )
        viewModel.upsertAppPolicy(policy)
    }

    private func browseForAppBundle() {
        let panel = NSOpenPanel()
        panel.title = "选择要添加的 macOS 应用（.app）"
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK {
            for url in panel.urls {
                let bundle = Bundle(url: url)
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let app = DiscoveredApp(
                    name: name,
                    bundleIdentifier: bundle?.bundleIdentifier,
                    path: url.path,
                    isRunning: false
                )
                addApp(app)
            }
        }
    }
}
