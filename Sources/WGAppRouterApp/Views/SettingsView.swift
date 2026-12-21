import SwiftUI
import AppKit
import WGAppRouterCore

/// 后台特权服务安装管理、网络 DNS 设置与运行日志面板
struct SettingsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var showingJSONPreview: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("设置与后台服务")
                    .font(.title2.weight(.bold))

                // 1. 后台特权守护服务卡片
                GroupBox("后台特权分流服务（LaunchDaemon）") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: viewModel.daemonConnected ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                                .font(.title)
                                .foregroundStyle(viewModel.daemonConnected ? .green : .orange)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(viewModel.daemonConnected ? "后台服务运行正常" : "后台服务未运行")
                                    .font(.headline)
                                Text("macOS 创建虚拟网卡（utun）并接管路由需要 root 权限。点击安装后只需输入一次系统密码，以后在菜单栏开关和改规则均永久免密。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        Divider()

                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                            GridRow {
                                Text("服务安装状态").foregroundStyle(.secondary)
                                Text(viewModel.isLaunchDaemonInstalled ? "已安装 (\(AppPaths.launchDaemonPlistPath))" : "未安装")
                                    .font(.caption.monospaced())
                            }
                            GridRow {
                                Text("sing-box 内核").foregroundStyle(.secondary)
                                Text(singBoxSummary)
                                    .font(.caption.monospaced())
                            }
                            GridRow {
                                Text("探测到的物理本地 DNS").foregroundStyle(.secondary)
                                Text(viewModel.daemonStatus.detectedLocalDNS ?? "启动引擎时自动探测")
                                    .font(.caption.monospaced())
                            }
                            if let lastErr = viewModel.daemonStatus.lastError, !lastErr.isEmpty {
                                GridRow {
                                    Text("最近错误").foregroundStyle(.red)
                                    Text(lastErr)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                        .font(.caption)

                        HStack(spacing: 10) {
                            Button {
                                Task { await viewModel.installBackgroundDaemon() }
                            } label: {
                                Label(
                                    viewModel.isLaunchDaemonInstalled ? "重新安装 / 更新后台服务" : "一键安装并启动后台服务",
                                    systemImage: "wrench.and.screwdriver"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(viewModel.isBusy)

                            if viewModel.isLaunchDaemonInstalled {
                                Button(role: .destructive) {
                                    Task { await viewModel.uninstallBackgroundDaemon() }
                                } label: {
                                    Label("彻底卸载后台服务", systemImage: "trash")
                                }
                                .disabled(viewModel.isBusy)
                            }

                            Spacer()

                            Button("刷新状态") {
                                Task { await viewModel.pollDaemonOnce() }
                            }
                        }
                    }
                    .padding(8)
                }

                // 2. 规则集管理卡片（geosite-cn / geoip-cn）
                GroupBox("中国大陆全量规则集（geosite-cn + geoip-cn）") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: "globe.asia.australia.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("离线底包 + 在线安全更新")
                                    .font(.headline)
                                Text("内置 SagerNet 官方编译的二进制规则集，启动本地秒加载；更新时先通过 sing-box 完整性校验再原子替换，失败不影响现有规则。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }

                        Divider()

                        VStack(spacing: 8) {
                            ForEach(viewModel.ruleSetInfos) { info in
                                HStack(spacing: 10) {
                                    Image(systemName: info.exists ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                        .foregroundStyle(info.exists ? .green : .orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(info.displayName)
                                            .font(.subheadline.weight(.medium))
                                        Text("来源：\(info.sourceDescription)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        if info.exists {
                                            Text(ByteFormatter.size(info.fileSizeBytes))
                                                .font(.caption.monospacedDigit())
                                            if let updatedAt = info.updatedAt {
                                                Text("更新：\(formatRuleSetDate(updatedAt))")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        } else {
                                            Text("未就绪")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                }
                                .padding(8)
                                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { viewModel.config.networkSettings.autoUpdateRuleSetsWeekly },
                            set: {
                                viewModel.config.networkSettings.autoUpdateRuleSetsWeekly = $0
                                viewModel.saveConfig(markDirtyIfRunning: false)
                            }
                        )) {
                            Text("每周自动静默检查并更新规则集（更新成功后自动热重载生效）")
                                .font(.subheadline)
                        }

                        HStack(spacing: 10) {
                            Button {
                                Task { await viewModel.updateRuleSetsNow(silent: false) }
                            } label: {
                                if viewModel.isUpdatingRuleSets {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("正在拉取并校验规则集…")
                                    }
                                } else {
                                    Label("立即更新规则集", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(viewModel.isUpdatingRuleSets || !viewModel.daemonConnected)

                            Button("刷新状态") {
                                Task { await viewModel.refreshRuleSetStatus() }
                            }
                            .disabled(viewModel.isUpdatingRuleSets)

                            Spacer()
                        }
                    }
                    .padding(8)
                }

                // 3. 网络与 DNS 分流高级设置
                GroupBox("网络路由与 DNS 分流设置") {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("DNS 解析分流策略").font(.subheadline.weight(.medium))
                            Picker("DNS 策略", selection: Binding(
                                get: { viewModel.config.networkSettings.dnsStrategy },
                                set: {
                                    viewModel.config.networkSettings.dnsStrategy = $0
                                    viewModel.saveConfig()
                                }
                            )) {
                                ForEach(DNSStrategy.allCases, id: \.self) { strategy in
                                    Text(strategy.title).tag(strategy)
                                }
                            }
                            .labelsHidden()
                            Text("推荐使用「智能 FakeIP 分流」：VLESS + Reality 线路直接透传域名交由海外服务端极速解析（零额外跨境 DNS 往返），WireGuard 线路自动经隧道 DNS 防污染；所有直连流量走稳定本地直连 DNS，国内访问不绕路。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        Toggle(isOn: Binding(
                            get: { viewModel.config.networkSettings.bypassPrivateNetworks },
                            set: {
                                viewModel.config.networkSettings.bypassPrivateNetworks = $0
                                viewModel.saveConfig()
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("默认直连局域网 / 私有网段（10.x / 172.16.x / 192.168.x）")
                                    .font(.subheadline)
                                Text("保护本地路由器、打印机、NAS 不受全局黑名单影响；你在单个 App 中显式添加的私有 IP 子规则仍享有更高优先级。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { viewModel.config.networkSettings.strictRoute },
                            set: {
                                viewModel.config.networkSettings.strictRoute = $0
                                viewModel.saveConfig()
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("启用严格路由模式（strict_route，macOS 建议保持关闭）")
                                    .font(.subheadline)
                                Text("在 macOS 上开启此项可能导致路由器（192.168.x.x）或公司内网报 ERR_ADDRESS_UNREACHABLE；仅在需要极严格防泄漏测试时手动开启。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { viewModel.config.networkSettings.enableIPv6 },
                            set: {
                                viewModel.config.networkSettings.enableIPv6 = $0
                                viewModel.saveConfig()
                            }
                        )) {
                            Text("在虚拟网卡与隧道中启用 IPv6（仅当你的 WireGuard 节点支持 IPv6 时开启）")
                                .font(.subheadline)
                        }

                        HStack {
                            Text("本地直连 DNS（自动忽略易失效的局域网网关）")
                                .font(.subheadline)
                            Spacer()
                            TextField("223.5.5.5", text: Binding(
                                get: { viewModel.config.networkSettings.fallbackLocalDNS },
                                set: {
                                    viewModel.config.networkSettings.fallbackLocalDNS = $0
                                    viewModel.saveConfig()
                                }
                            ))
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 160)
                        }
                    }
                    .padding(8)
                }

                // 4. 运行日志与配置排错（含自动轮转与级别切换）
                GroupBox("内核与守护进程运行日志") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Text("内核日志级别")
                                .font(.subheadline)
                            Picker("内核日志级别", selection: Binding(
                                get: { viewModel.config.networkSettings.singBoxLogLevel },
                                set: {
                                    viewModel.config.networkSettings.singBoxLogLevel = $0
                                    viewModel.saveConfig()
                                }
                            )) {
                                ForEach(SingBoxLogLevel.allCases, id: \.self) { level in
                                    Text(level.title).tag(level)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 250)

                            Spacer()

                            if let totalBytes = viewModel.daemonStatus.logFilesTotalBytes {
                                Text("日志占用：\(ByteFormatter.size(totalBytes))（超 5 MB 自动轮转，上限 ≤ 10 MB）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("自动轮转策略：单文件超 5 MB 自动滚动，总占用 ≤ 10 MB")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider()

                        HStack {
                            Button {
                                Task { await viewModel.refreshLogs() }
                            } label: {
                                Label("刷新日志", systemImage: "arrow.clockwise")
                            }
                            .controlSize(.small)
                            .disabled(!viewModel.daemonConnected)

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(viewModel.daemonLogs.joined(separator: "\n"), forType: .string)
                                viewModel.showBanner("已复制运行日志到剪贴板", isError: false)
                            } label: {
                                Label("复制日志", systemImage: "doc.on.doc")
                            }
                            .controlSize(.small)
                            .disabled(viewModel.daemonLogs.isEmpty)

                            Button(role: .destructive) {
                                Task { await viewModel.clearDaemonLogs() }
                            } label: {
                                Label("一键清理日志", systemImage: "trash")
                            }
                            .controlSize(.small)
                            .disabled(!viewModel.daemonConnected)

                            Spacer()

                            Button {
                                viewModel.refreshCompiledConfigPreview()
                                showingJSONPreview = true
                            } label: {
                                Label("查看完整 sing-box JSON", systemImage: "curlybraces")
                            }
                            .controlSize(.small)
                        }

                        ScrollView {
                            Text(viewModel.daemonLogs.isEmpty ? "暂无日志（点击上方「刷新日志」获取守护进程与 sing-box 输出）" : viewModel.daemonLogs.joined(separator: "\n"))
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 200)
                        .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .padding(8)
                }
            }
            .padding(18)
        }
        .onAppear {
            Task {
                await viewModel.refreshLogs()
                await viewModel.refreshRuleSetStatus()
            }
        }
        .sheet(isPresented: $showingJSONPreview) {
            CompiledJSONPreviewSheet(jsonText: viewModel.compiledConfigPreview)
        }
    }

    private func formatRuleSetDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    private var singBoxSummary: String {
        let path = viewModel.daemonStatus.singBoxPath ?? AppPaths.discoverSingBoxBinary() ?? "未检测到"
        if let ver = viewModel.daemonStatus.singBoxVersion {
            return "v\(ver) (\(path))"
        }
        return path
    }
}
