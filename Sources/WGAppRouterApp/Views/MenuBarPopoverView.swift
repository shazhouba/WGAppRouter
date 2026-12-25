import SwiftUI
import AppKit
import WGAppRouterCore

/// 顶部菜单栏快捷弹出面板（支持多线路快速切换与一键连通性检测）
struct MenuBarPopoverView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 顶部状态与大开关
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(statusColor.opacity(0.16))
                        .frame(width: 38, height: 38)
                    Image(systemName: viewModel.isEngineRunning ? "shield.lefthalf.filled.badge.checkmark" : "shield")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(statusColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("WGAppRouter")
                        .font(.headline)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(statusSummaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    Task { await viewModel.toggleEngine() }
                } label: {
                    if viewModel.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 60)
                    } else {
                        Text(viewModel.isEngineRunning ? "断开" : "连接")
                            .fontWeight(.semibold)
                            .frame(width: 54)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.isEngineRunning ? .red : .accentColor)
                .disabled(viewModel.isBusy)
            }

            // 未安装/未连接守护进程提示
            if !viewModel.daemonConnected {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("后台特权服务未运行，请先安装或启动")
                        .font(.caption)
                    Spacer()
                    Button("去安装") {
                        viewModel.selectedTab = .settings
                        openMainWindow()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
                .padding(8)
                .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            // 隧道信息、多线路快捷切换、实时速率与连通性测速
            if let tunnel = viewModel.config.activeDefaultTunnel {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        if viewModel.config.tunnels.count > 1 {
                            Menu {
                                ForEach(viewModel.config.tunnels) { candidate in
                                    Button {
                                        viewModel.switchActiveTunnel(id: candidate.id, autoReloadIfRunning: true)
                                    } label: {
                                        let mark = candidate.id == tunnel.id ? "✓ " : ""
                                        Text("\(mark)[\(candidate.protocolType.shortBadge)] \(candidate.name) (\(candidate.endpointDisplay))")
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "network")
                                    Text(tunnel.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        } else {
                            Label(tunnel.name, systemImage: "network")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }

                        protocolBadge(tunnel.protocolType)

                        Spacer()

                        Text(tunnel.endpointDisplay)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 14) {
                        Label(ByteFormatter.speed(viewModel.uploadSpeedBytes), systemImage: "arrow.up")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Label(ByteFormatter.speed(viewModel.downloadSpeedBytes), systemImage: "arrow.down")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("连接: \(viewModel.liveConnectionCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if viewModel.isEngineRunning {
                        Divider()
                        HStack(spacing: 8) {
                            if let probe = viewModel.lastProbeResult {
                                Circle()
                                    .fill(probe.isTunnelOK ? Color.green : (probe.isDirectOK ? Color.orange : Color.red))
                                    .frame(width: 7, height: 7)
                                Text(probe.shortSummary)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(probe.isTunnelOK ? Color.secondary : Color.orange)
                                    .lineLimit(1)
                            } else {
                                Text("点击右侧可测试直连与隧道延迟")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                Task { await viewModel.probeConnectivity() }
                            } label: {
                                if viewModel.isProbingConnectivity {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Label("测速", systemImage: "bolt.horizontal.circle")
                                        .font(.caption2)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(viewModel.isProbingConnectivity)
                        }
                    }
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            } else {
                HStack {
                    Text("尚未配置任何隧道线路")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("配置线路") {
                        viewModel.selectedTab = .tunnels
                        openMainWindow()
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }

            // 全局模式快捷切换
            VStack(alignment: .leading, spacing: 6) {
                Text("全局分流模式")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("全局模式", selection: Binding(
                    get: { viewModel.config.globalMode },
                    set: { viewModel.setGlobalMode($0) }
                )) {
                    Text("白名单（选中走隧道）").tag(GlobalSplitMode.whitelist)
                    Text("黑名单（全局走隧道）").tag(GlobalSplitMode.blacklist)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // 已配置应用摘要
            if !viewModel.config.appPolicies.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("已配置应用（\(viewModel.config.appPolicies.filter(\.enabled).count)）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if viewModel.hasUnappliedChanges {
                            Button("立即生效") {
                                Task { await viewModel.reloadEngine() }
                            }
                            .controlSize(.mini)
                            .buttonStyle(.borderedProminent)
                        }
                    }

                    ForEach(viewModel.config.appPolicies.prefix(5)) { policy in
                        HStack(spacing: 8) {
                            policyIcon(policy)
                                .resizable()
                                .frame(width: 18, height: 18)
                            Text(policy.displayName)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text(policyBadgeText(policy))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(policyBadgeColor(policy).opacity(0.15), in: Capsule())
                                .foregroundStyle(policyBadgeColor(policy))
                        }
                        .opacity(policy.enabled ? 1 : 0.45)
                    }
                }
            }

            Divider()

            // 底部按钮
            HStack {
                Button {
                    openMainWindow()
                } label: {
                    Label("打开主控制面板", systemImage: "macwindow")
                }
                .buttonStyle(.borderless)

                Spacer()

                Button(role: .destructive) {
                    Task {
                        if viewModel.isEngineRunning {
                            await viewModel.stopEngine()
                        }
                        NSApp.terminate(nil)
                    }
                } label: {
                    Text(viewModel.isEngineRunning ? "断开并退出" : "退出")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .padding(14)
        .frame(width: 345)
        .onAppear {
            viewModel.setMenuBarPopoverVisible(true)
        }
        .onDisappear {
            viewModel.setMenuBarPopoverVisible(false)
        }
    }

    private func protocolBadge(_ proto: TunnelProtocol) -> some View {
        let color: Color = proto == .vlessReality ? .purple : .blue
        return Text(proto.shortBadge)
            .font(.system(size: 9, weight: .bold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var statusColor: Color {
        if !viewModel.daemonConnected { return .orange }
        switch viewModel.daemonStatus.engineState {
        case .running: return .green
        case .starting, .stopping: return .yellow
        case .error: return .red
        case .stopped: return .secondary
        }
    }

    private var statusSummaryText: String {
        if !viewModel.daemonConnected { return "后台服务未连接" }
        return viewModel.daemonStatus.engineState.displayTitle
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func policyIcon(_ policy: AppPolicy) -> Image {
        switch policy.matchType {
        case .appBundlePath(let path):
            return Image(nsImage: InstalledAppScanner.shared.icon(forAppPath: path))
        case .processName(let name):
            return Image(nsImage: InstalledAppScanner.shared.icon(forProcessName: name))
        case .processPathRegex:
            return Image(systemName: "slider.horizontal.3")
        }
    }

    private func policyBadgeText(_ policy: AppPolicy) -> String {
        switch policy.mode {
        case .followGlobal: return "跟随全局"
        case .direct: return "直连"
        case .tunnel(let id):
            return RouteTarget.tunnel(id).displayName(tunnels: viewModel.config.tunnels)
        case .custom(_, let rules):
            let activeCount = rules.filter(\.enabled).count
            return "叠加分流 · \(activeCount)条"
        }
    }

    private func policyBadgeColor(_ policy: AppPolicy) -> Color {
        switch policy.mode {
        case .followGlobal: return .secondary
        case .direct: return .green
        case .tunnel: return .blue
        case .custom: return .purple
        }
    }
}
