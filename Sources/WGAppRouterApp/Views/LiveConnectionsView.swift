import SwiftUI
import WGAppRouterCore

/// 实时活跃连接监控（支持按 App 过滤，以及右键一键将域名/IP 加入该 App 的叠加规则）
struct LiveConnectionsView: View {
    @Bindable var viewModel: AppViewModel

    enum RouteFilter: String, CaseIterable {
        case all = "全部"
        case tunnel = "仅走隧道"
        case direct = "仅直连"
    }

    @State private var searchText: String = ""
    @State private var selectedAppFilter: String = "__ALL__"
    @State private var routeFilter: RouteFilter = .all

    private var availableAppNames: [String] {
        Array(Set(viewModel.liveConnections.map(\.displayAppName))).sorted()
    }

    private var filteredConnections: [LiveConnection] {
        viewModel.liveConnections.filter { conn in
            if selectedAppFilter != "__ALL__" && conn.displayAppName != selectedAppFilter {
                return false
            }
            switch routeFilter {
            case .all: break
            case .tunnel: if !conn.isViaTunnel { return false }
            case .direct: if conn.isViaTunnel || conn.isRejected { return false }
            }
            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty {
                let hay = "\(conn.displayAppName) \(conn.host) \(conn.destinationIP) \(conn.processPath)"
                if !hay.localizedCaseInsensitiveContains(q) {
                    return false
                }
            }
            return true
        }
        .sorted { ($0.uploadBytes + $0.downloadBytes) > ($1.uploadBytes + $1.downloadBytes) }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部统计与筛选栏
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("实时连接监控")
                            .font(.title2.weight(.bold))
                        Text("可实时验证每个 App（例如 Chrome）发出的每个域名/IP 究竟走了隧道还是直连；右键任意条目可一键加规则")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if viewModel.isEngineRunning {
                        HStack(spacing: 14) {
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("↑ \(ByteFormatter.speed(viewModel.uploadSpeedBytes))")
                                    .font(.caption.monospacedDigit())
                                Text("↓ \(ByteFormatter.speed(viewModel.downloadSpeedBytes))")
                                    .font(.caption.monospacedDigit())
                            }
                            .foregroundStyle(.secondary)

                            Button {
                                Task { await viewModel.closeAllLiveConnections() }
                            } label: {
                                Label("断开旧连接", systemImage: "bolt.slash")
                            }
                            .controlSize(.small)
                            .help("修改分流规则后，可主动断开已有长连接，让新请求立即按新规则分流")
                        }
                    }
                }

                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("搜索域名、目标 IP 或进程名…", text: $searchText)
                            .textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))

                    Picker("按应用筛选", selection: $selectedAppFilter) {
                        Text("全部应用 (\(viewModel.liveConnections.count))").tag("__ALL__")
                        ForEach(availableAppNames, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)

                    Picker("按策略筛选", selection: $routeFilter) {
                        ForEach(RouteFilter.allCases, id: \.self) { f in
                            Text(f.rawValue).tag(f)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
            }
            .padding(18)

            Divider()

            if !viewModel.isEngineRunning {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("分流引擎尚未启动")
                        .font(.headline)
                    Text("启动分流引擎后，这里将实时显示本机每个 App 的活跃网络连接、嗅探到的目标域名及命中策略。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Spacer()
                }
            } else if filteredConnections.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Text("当前筛选条件下暂无活跃连接")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                List(filteredConnections) { conn in
                    connectionRow(conn)
                        .contextMenu {
                            if !conn.host.isEmpty {
                                Button("让「\(conn.displayAppName)」访问 \(conn.host) 走主隧道") {
                                    viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .tunnel(nil))
                                }
                                Button("让「\(conn.displayAppName)」访问 \(conn.host) 直连") {
                                    viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .direct)
                                }
                                Button("全局：所有应用访问 \(conn.host) 走主隧道") {
                                    viewModel.quickAddGlobalRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .tunnel(nil))
                                }
                                Button("全局：所有应用访问 \(conn.host) 直连") {
                                    viewModel.quickAddGlobalRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .direct)
                                }
                                Divider()
                            }
                            if !conn.destinationIP.isEmpty {
                                Button("让「\(conn.displayAppName)」访问 IP \(conn.destinationIP) 走主隧道") {
                                    viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: true, target: .tunnel(nil))
                                }
                                Button("让「\(conn.displayAppName)」访问 IP \(conn.destinationIP) 直连") {
                                    viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: true, target: .direct)
                                }
                                Button("全局：所有应用访问 IP \(conn.destinationIP) 走主隧道") {
                                    viewModel.quickAddGlobalRuleFromConnection(conn, useIPInsteadOfDomain: true, target: .tunnel(nil))
                                }
                                Divider()
                            }
                            Button("关闭此连接", role: .destructive) {
                                Task { await viewModel.closeLiveConnection(conn) }
                            }
                        }
                }
                .listStyle(.inset)
            }
        }
    }

    private func connectionRow(_ conn: LiveConnection) -> some View {
        HStack(spacing: 12) {
            if let appPath = conn.owningAppBundlePath {
                Image(nsImage: InstalledAppScanner.shared.icon(forAppPath: appPath))
                    .resizable()
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "terminal")
                    .frame(width: 24, height: 24)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(conn.displayAppName)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(conn.processPath.isEmpty ? conn.processName : conn.processPath)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: 170, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(conn.displayTarget)
                    .font(.subheadline.monospaced())
                    .lineLimit(1)
                if !conn.host.isEmpty && !conn.destinationIP.isEmpty {
                    Text(conn.destinationIP)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Text(conn.network)
                .font(.caption2.monospaced().weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))

            Text(routeLabel(for: conn))
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(routeColor(for: conn).opacity(0.16), in: Capsule())
                .foregroundStyle(routeColor(for: conn))
                .frame(minWidth: 84)

            VStack(alignment: .trailing, spacing: 1) {
                Text("↑ \(ByteFormatter.size(conn.uploadBytes))")
                Text("↓ \(ByteFormatter.size(conn.downloadBytes))")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 78, alignment: .trailing)

            Menu {
                if !conn.host.isEmpty {
                    Button("此应用：此域名走主隧道") {
                        viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .tunnel(nil))
                    }
                    Button("此应用：此域名直连") {
                        viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .direct)
                    }
                    Button("全局：所有应用此域名走主隧道") {
                        viewModel.quickAddGlobalRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .tunnel(nil))
                    }
                    Button("全局：所有应用此域名直连") {
                        viewModel.quickAddGlobalRuleFromConnection(conn, useIPInsteadOfDomain: false, target: .direct)
                    }
                    Divider()
                }
                if !conn.destinationIP.isEmpty {
                    Button("此应用：此 IP 走主隧道") {
                        viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: true, target: .tunnel(nil))
                    }
                    Button("此应用：此 IP 直连") {
                        viewModel.quickAddRuleFromConnection(conn, useIPInsteadOfDomain: true, target: .direct)
                    }
                    Button("全局：所有应用此 IP 走主隧道") {
                        viewModel.quickAddGlobalRuleFromConnection(conn, useIPInsteadOfDomain: true, target: .tunnel(nil))
                    }
                    Divider()
                }
                Button("关闭连接", role: .destructive) {
                    Task { await viewModel.closeLiveConnection(conn) }
                }
            } label: {
                Image(systemName: "plus.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 24)
            .help("一键添加到该应用的分流规则")
        }
        .padding(.vertical, 3)
    }

    private func routeLabel(for conn: LiveConnection) -> String {
        if conn.isRejected { return "已阻止" }
        if let tag = conn.matchedTunnelTag {
            if let tunnel = viewModel.config.tunnels.first(where: { $0.outboundTag == tag }) {
                if viewModel.config.tunnels.count > 1 {
                    return "\(tunnel.protocolType.shortBadge): \(tunnel.name)"
                }
                return tunnel.protocolType.displayName
            }
            return tag.hasPrefix("vless-") ? "REALITY" : "WireGuard"
        }
        return "直连"
    }

    private func routeColor(for conn: LiveConnection) -> Color {
        if conn.isRejected { return .red }
        if let tag = conn.matchedTunnelTag {
            return tag.hasPrefix("vless-") ? .purple : .blue
        }
        return .green
    }
}
