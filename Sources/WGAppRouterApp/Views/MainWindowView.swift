import SwiftUI
import AppKit
import WGAppRouterCore

/// 主管理窗口框架（NavigationSplitView + 底部实时状态栏 + 全局提示横幅）
struct MainWindowView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(NavigationTab.allCases, selection: $viewModel.selectedTab) { tab in
                    HStack {
                        Label(tab.rawValue, systemImage: tab.iconName)
                        Spacer()
                        if tab == .connections && viewModel.isEngineRunning {
                            Text("\(viewModel.liveConnectionCount)")
                                .font(.caption2.monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.secondary.opacity(0.18), in: Capsule())
                        } else if tab == .globalRules {
                            let activeGlobalCount = viewModel.config.globalTargetRules.filter(\.enabled).count
                            if activeGlobalCount > 0 {
                                Text("\(activeGlobalCount)")
                                    .font(.caption2.monospacedDigit())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.purple)
                            }
                        }
                    }
                    .tag(tab)
                }
                .listStyle(.sidebar)

                Divider()

                // 侧边栏底部常驻引擎状态卡片
                sidebarStatusCard
                    .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 220, max: 250)
        } detail: {
            VStack(spacing: 0) {
                // 顶部全局消息提示条
                if let banner = viewModel.bannerMessage {
                    HStack(spacing: 8) {
                        Image(systemName: viewModel.bannerIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(viewModel.bannerIsError ? .red : .green)
                        Text(banner)
                            .font(.subheadline)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            viewModel.clearBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(viewModel.bannerIsError ? Color.red.opacity(0.10) : Color.green.opacity(0.10))
                    Divider()
                }

                // 后台守护进程版本升级提示条
                if viewModel.daemonConnected && viewModel.daemonStatus.daemonVersion != AppPaths.daemonVersion {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.up.circle.fill")
                            .foregroundStyle(.orange)
                        Text("检测到新版后台分流引擎（v\(AppPaths.daemonVersion)，当前运行 v\(viewModel.daemonStatus.daemonVersion)），请更新后台服务以启用自动日志轮转、全局域名规则与最新修复")
                            .font(.subheadline)
                        Spacer()
                        Button("一键更新后台服务") {
                            Task { await viewModel.installBackgroundDaemon() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.12))
                    Divider()
                }

                // 未应用规则提示条
                if viewModel.hasUnappliedChanges && viewModel.isEngineRunning {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.blue)
                        Text("分流规则已修改并保存，点击右侧按钮立即热重载到当前隧道")
                            .font(.subheadline)
                        Spacer()
                        Button("立即应用规则") {
                            Task { await viewModel.reloadEngine() }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(viewModel.isBusy)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Color.accentColor.opacity(0.10))
                    Divider()
                }

                // 主页面内容切换
                Group {
                    switch viewModel.selectedTab {
                    case .appRouting:
                        AppRoutingView(viewModel: viewModel)
                    case .globalRules:
                        GlobalDomainRulesView(viewModel: viewModel)
                    case .tunnels:
                        TunnelConfigView(viewModel: viewModel)
                    case .connections:
                        LiveConnectionsView(viewModel: viewModel)
                    case .settings:
                        SettingsView(viewModel: viewModel)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            viewModel.setMainWindowVisible(true)
        }
        .onDisappear {
            viewModel.setMainWindowVisible(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in
            viewModel.setMainWindowVisible(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in
            viewModel.setMainWindowVisible(true)
        }
    }

    private var sidebarStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 9, height: 9)
                    Text(viewModel.daemonConnected ? viewModel.daemonStatus.engineState.displayTitle : "后台服务未连接")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let tunnel = viewModel.config.activeDefaultTunnel {
                        let color: Color = tunnel.protocolType == .vlessReality ? .purple : .blue
                        Text(tunnel.protocolType.shortBadge)
                            .font(.system(size: 8.5, weight: .bold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(color.opacity(0.15), in: Capsule())
                            .foregroundStyle(color)
                    }
                }

                if let tunnel = viewModel.config.activeDefaultTunnel {
                    if viewModel.config.tunnels.count > 1 {
                        Menu {
                            ForEach(viewModel.config.tunnels) { item in
                                Button {
                                    viewModel.switchActiveTunnel(id: item.id, autoReloadIfRunning: true)
                                } label: {
                                    let mark = item.id == tunnel.id ? "✓ " : ""
                                    Text("\(mark)[\(item.protocolType.shortBadge)] \(item.name)")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(tunnel.name)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8.5))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(tunnel.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                } else {
                    Text("未配置隧道")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if viewModel.isEngineRunning {
                HStack(spacing: 10) {
                    Label(ByteFormatter.speed(viewModel.uploadSpeedBytes), systemImage: "arrow.up")
                    Spacer()
                    Label(ByteFormatter.speed(viewModel.downloadSpeedBytes), systemImage: "arrow.down")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    if let probe = viewModel.lastProbeResult {
                        Text(probe.shortSummary)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(probe.isTunnelOK ? .green : .orange)
                            .lineLimit(1)
                    } else {
                        Text("点击检测隧道连通性")
                            .font(.system(size: 10))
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
                            Image(systemName: "bolt.horizontal.circle")
                                .font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    .help("一键测试本地直连与当前主隧道延迟")
                    .disabled(viewModel.isProbingConnectivity)
                }
            }

            Button {
                Task { await viewModel.toggleEngine() }
            } label: {
                HStack {
                    if viewModel.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: viewModel.isEngineRunning ? "stop.fill" : "play.fill")
                    }
                    Text(viewModel.isEngineRunning ? "停止分流" : "启动分流")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(viewModel.isEngineRunning ? .red : .accentColor)
            .controlSize(.regular)
            .disabled(viewModel.isBusy)
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private var statusDotColor: Color {
        if !viewModel.daemonConnected { return .orange }
        switch viewModel.daemonStatus.engineState {
        case .running: return .green
        case .starting, .stopping: return .yellow
        case .error: return .red
        case .stopped: return .gray
        }
    }
}
