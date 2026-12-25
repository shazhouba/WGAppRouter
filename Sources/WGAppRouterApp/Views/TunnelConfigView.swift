import SwiftUI
import AppKit
import UniformTypeIdentifiers
import WGAppRouterCore

/// 多协议隧道配置与管理（支持 WireGuard .conf 与抗 DPI 的 VLESS + Reality）
struct TunnelConfigView: View {
    @Bindable var viewModel: AppViewModel

    @State private var selectedTunnelID: UUID?
    @State private var showingPasteSheet: Bool = false
    @State private var pasteModeIsAddNew: Bool = false
    @State private var pastedConfText: String = ""
    @State private var pastedTunnelName: String = ""
    @State private var showSecretField: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var showingJSONPreview: Bool = false
    @State private var showingRealityGenerator: Bool = false

    private var activeSelectionID: UUID? {
        if let selectedTunnelID, viewModel.config.tunnels.contains(where: { $0.id == selectedTunnelID }) {
            return selectedTunnelID
        }
        return viewModel.config.defaultTunnelId ?? viewModel.config.tunnels.first?.id
    }

    private var defaultSuggestedHost: String {
        viewModel.config.activeDefaultTunnel?.endpointHost
            ?? viewModel.config.tunnels.first?.endpointHost
            ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部栏
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("隧道与线路配置")
                        .font(.title2.weight(.bold))
                    Text("支持 WireGuard (.conf) 与抗运营商阻断的 VLESS + Reality (TCP/TLS 1.3)，多线路自由切换")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                Button {
                    viewModel.refreshCompiledConfigPreview()
                    showingJSONPreview = true
                } label: {
                    Label("预览配置", systemImage: "doc.text.magnifyingglass")
                }

                Button {
                    pasteModeIsAddNew = !viewModel.config.tunnels.isEmpty
                    pastedConfText = ""
                    pastedTunnelName = ""
                    showingPasteSheet = true
                } label: {
                    Label("粘贴导入", systemImage: "doc.on.clipboard")
                }

                Button {
                    openConfFileDialog(addNew: !viewModel.config.tunnels.isEmpty)
                } label: {
                    Label("导入 .conf", systemImage: "square.and.arrow.down")
                }

                Button {
                    showingRealityGenerator = true
                } label: {
                    Label("一键生成 Reality", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(18)

            Divider()

            if viewModel.config.tunnels.isEmpty {
                emptyImportDropZone
            } else {
                HStack(spacing: 0) {
                    // 左侧线路列表
                    VStack(alignment: .leading, spacing: 0) {
                        List(selection: Binding(
                            get: { activeSelectionID },
                            set: {
                                selectedTunnelID = $0
                                showSecretField = false
                            }
                        )) {
                            ForEach(viewModel.config.tunnels) { tunnel in
                                tunnelListRow(tunnel)
                                    .tag(tunnel.id)
                                    .contextMenu {
                                        if viewModel.config.activeDefaultTunnel?.id != tunnel.id {
                                            Button("设为主线路\(viewModel.isEngineRunning ? "并热重载" : "")") {
                                                viewModel.switchActiveTunnel(id: tunnel.id, autoReloadIfRunning: true)
                                            }
                                        }
                                        if tunnel.protocolType == .vlessReality,
                                           let link = VLESSLinkParser.export(tunnel) {
                                            Button("复制 vless:// 分享链接") {
                                                copyToClipboard(link, notice: "已复制「\(tunnel.name)」的 vless:// 链接")
                                            }
                                        }
                                        Divider()
                                        Button("删除线路", role: .destructive) {
                                            viewModel.deleteTunnel(id: tunnel.id)
                                            selectedTunnelID = viewModel.config.tunnels.first?.id
                                        }
                                    }
                            }
                        }
                        .listStyle(.inset)

                        Divider()

                        HStack {
                            Menu {
                                Button {
                                    showingRealityGenerator = true
                                } label: {
                                    Label("一键生成 Reality 服务端+客户端", systemImage: "sparkles")
                                }
                                Button {
                                    pasteModeIsAddNew = true
                                    pastedConfText = ""
                                    pastedTunnelName = ""
                                    showingPasteSheet = true
                                } label: {
                                    Label("粘贴 vless:// 或 .conf", systemImage: "doc.on.clipboard")
                                }
                                Button {
                                    openConfFileDialog(addNew: true)
                                } label: {
                                    Label("导入 WireGuard .conf 文件", systemImage: "folder")
                                }
                            } label: {
                                Label("新增线路", systemImage: "plus")
                                    .font(.caption)
                            }
                            .menuStyle(.borderlessButton)

                            Spacer()
                            Text("共 \(viewModel.config.tunnels.count) 条")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                    }
                    .frame(width: 245)

                    Divider()

                    // 右侧详情编辑面板
                    if let tunnelID = activeSelectionID,
                       let idx = viewModel.config.tunnels.firstIndex(where: { $0.id == tunnelID }) {
                        tunnelEditor(index: idx)
                    }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
        .sheet(isPresented: $showingPasteSheet) {
            pasteImportSheet
        }
        .sheet(isPresented: $showingJSONPreview) {
            CompiledJSONPreviewSheet(jsonText: viewModel.compiledConfigPreview)
        }
        .sheet(isPresented: $showingRealityGenerator) {
            RealityGeneratorSheet(
                viewModel: viewModel,
                defaultServerHost: defaultSuggestedHost,
                onImported: { imported in
                    selectedTunnelID = imported.id
                }
            )
        }
    }

    private func tunnelListRow(_ tunnel: WireGuardTunnel) -> some View {
        let isDefault = viewModel.config.activeDefaultTunnel?.id == tunnel.id
        return HStack(spacing: 8) {
            Image(systemName: isDefault ? "star.fill" : "network")
                .foregroundStyle(isDefault ? .yellow : .secondary)
                .font(.caption)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(tunnel.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    protocolBadge(tunnel.protocolType)
                }
                Text(tunnel.endpointDisplay)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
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

    private var emptyImportDropZone: some View {
        VStack(spacing: 16) {
            Spacer()
            VStack(spacing: 14) {
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 46))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
                Text("添加你的第一条隧道线路")
                    .font(.title3.weight(.semibold))
                Text("可直接拖入标准 WireGuard .conf 文件、粘贴 vless:// 链接，或一键生成 Ubuntu 服务端 VLESS + Reality 部署脚本与客户端配置。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)

                HStack(spacing: 12) {
                    Button {
                        showingRealityGenerator = true
                    } label: {
                        Label("一键生成 Reality 配置", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        openConfFileDialog(addNew: false)
                    } label: {
                        Label("选择 .conf 文件", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        pasteModeIsAddNew = false
                        pastedConfText = ""
                        pastedTunnelName = ""
                        showingPasteSheet = true
                    } label: {
                        Label("粘贴 .conf / vless://", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(36)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(
                        isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                    )
            )
            Spacer()
        }
        .padding(32)
    }

    private func tunnelEditor(index: Int) -> some View {
        let tunnel = viewModel.config.tunnels[index]
        let isDefault = viewModel.config.activeDefaultTunnel?.id == tunnel.id

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 头部信息与快捷操作
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(tunnel.name)
                                .font(.title3.weight(.bold))
                            protocolBadge(tunnel.protocolType)
                            if isDefault {
                                Text("默认主线路")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text("协议：\(tunnel.protocolType.displayName) (\(tunnel.protocolType.transportSummary))  ·  内核标签：\(tunnel.outboundTag)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if !isDefault {
                        Button(viewModel.isEngineRunning ? "设为主线路并生效" : "设为主线路") {
                            viewModel.switchActiveTunnel(id: tunnel.id, autoReloadIfRunning: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else if viewModel.isEngineRunning {
                        Button {
                            Task { await viewModel.probeConnectivity() }
                        } label: {
                            if viewModel.isProbingConnectivity {
                                HStack(spacing: 4) {
                                    ProgressView().controlSize(.mini)
                                    Text("测速中…")
                                }
                            } else {
                                Label("检测连通性", systemImage: "bolt.horizontal.circle")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(viewModel.isProbingConnectivity)
                    }

                    if tunnel.protocolType == .wireguard {
                        Button("导出 .conf") {
                            exportTunnelConf(tunnel)
                        }
                        .controlSize(.small)
                    } else if let shareLink = VLESSLinkParser.export(tunnel) {
                        Button("复制 vless://") {
                            copyToClipboard(shareLink, notice: "已复制「\(tunnel.name)」的 vless:// 分享链接")
                        }
                        .controlSize(.small)
                    }

                    Button(role: .destructive) {
                        viewModel.deleteTunnel(id: tunnel.id)
                        selectedTunnelID = viewModel.config.tunnels.first?.id
                    } label: {
                        Image(systemName: "trash")
                    }
                    .controlSize(.small)
                    .help("删除此线路")
                }

                // 若当前为主线路且有最近连通性探测结果，直接展示诊断条
                if isDefault, let probe = viewModel.lastProbeResult {
                    let bannerColor: Color = probe.isTunnelOK ? .green : (probe.isDirectOK ? .orange : .red)
                    HStack(spacing: 8) {
                        Image(systemName: probe.isTunnelOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(bannerColor)
                        Text(probe.diagnosisDetail)
                            .font(.caption)
                        Spacer()
                    }
                    .padding(10)
                    .background(bannerColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }

                // 完整性校验提示
                if !tunnel.validationErrors.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        Text(tunnel.validationErrors.joined(separator: "；"))
                            .font(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                }

                switch tunnel.protocolType {
                case .wireguard:
                    wireGuardEditorSections(index: index)
                case .vlessReality:
                    vlessRealityEditorSections(index: index)
                }
            }
            .padding(18)
        }
    }

    // MARK: - WireGuard Editor Sections

    @ViewBuilder
    private func wireGuardEditorSections(index: Int) -> some View {
        let tunnel = viewModel.config.tunnels[index]
        let binding = $viewModel.config.tunnels[index]

        GroupBox("[Interface] 本地接口参数") {
            VStack(spacing: 10) {
                labeledField("线路名称") {
                    TextField("线路名称", text: binding.name)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: tunnel.name) { _, _ in viewModel.saveConfig() }
                }

                labeledField("本地地址 (Address)") {
                    TextField("例如：10.8.0.2/32", text: Binding(
                        get: { tunnel.addresses.joined(separator: ", ") },
                        set: { newVal in
                            viewModel.config.tunnels[index].addresses = newVal
                                .split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                            viewModel.saveConfig()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                }

                labeledField("隧道内 DNS") {
                    TextField("例如：1.1.1.1, 8.8.8.8", text: Binding(
                        get: { tunnel.dnsServers.joined(separator: ", ") },
                        set: { newVal in
                            viewModel.config.tunnels[index].dnsServers = newVal
                                .split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                            viewModel.saveConfig()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                }

                labeledField("私钥 (PrivateKey)") {
                    HStack {
                        if showSecretField {
                            TextField("PrivateKey", text: binding.privateKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.body.monospaced())
                                .onChange(of: tunnel.privateKey) { _, _ in viewModel.saveConfig() }
                        } else {
                            Text(tunnel.maskedPrivateKey)
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                        }
                        Button(showSecretField ? "隐藏" : "显示") {
                            showSecretField.toggle()
                        }
                        .controlSize(.small)
                    }
                }

                labeledField("MTU") {
                    TextField("1420", value: binding.mtu, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .onChange(of: tunnel.mtu) { _, _ in viewModel.saveConfig() }
                    Spacer()
                }
            }
            .padding(8)
        }

        GroupBox("[Peer] 远端 WireGuard 节点") {
            VStack(spacing: 10) {
                labeledField("服务器地址 (Endpoint)") {
                    HStack(spacing: 8) {
                        TextField("IP 或域名", text: binding.endpointHost)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .onChange(of: tunnel.endpointHost) { _, _ in viewModel.saveConfig() }
                        Text(":")
                        TextField("端口", value: binding.endpointPort, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 85)
                            .onChange(of: tunnel.endpointPort) { _, _ in viewModel.saveConfig() }
                    }
                }

                labeledField("对端公钥 (PublicKey)") {
                    TextField("Peer PublicKey", text: binding.peerPublicKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onChange(of: tunnel.peerPublicKey) { _, _ in viewModel.saveConfig() }
                }

                labeledField("预共享密钥 (可选)") {
                    TextField("PresharedKey（留空则不启用）", text: Binding(
                        get: { tunnel.preSharedKey ?? "" },
                        set: { newVal in
                            let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                            viewModel.config.tunnels[index].preSharedKey = trimmed.isEmpty ? nil : trimmed
                            viewModel.saveConfig()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                }

                labeledField("AllowedIPs") {
                    TextField("0.0.0.0/0, ::/0", text: Binding(
                        get: { tunnel.allowedIPs.joined(separator: ", ") },
                        set: { newVal in
                            viewModel.config.tunnels[index].allowedIPs = newVal
                                .split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                            viewModel.saveConfig()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                }

                labeledField("心跳保活 (Keepalive)") {
                    TextField("25", text: Binding(
                        get: { tunnel.persistentKeepalive.map(String.init) ?? "" },
                        set: { newVal in
                            viewModel.config.tunnels[index].persistentKeepalive = Int(newVal.trimmingCharacters(in: .whitespaces))
                            viewModel.saveConfig()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                    Text("秒（NAT 环境下建议填 25）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(8)
        }
    }

    // MARK: - VLESS + Reality Editor Sections

    @ViewBuilder
    private func vlessRealityEditorSections(index: Int) -> some View {
        let tunnel = viewModel.config.tunnels[index]
        let binding = $viewModel.config.tunnels[index]
        let reality = tunnel.vlessReality ?? VLESSRealityConfig(uuid: "", publicKey: "")

        GroupBox("VLESS + Reality 服务器连接") {
            VStack(spacing: 10) {
                labeledField("线路名称") {
                    TextField("线路名称", text: binding.name)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: tunnel.name) { _, _ in viewModel.saveConfig() }
                }

                labeledField("服务器地址与端口") {
                    HStack(spacing: 8) {
                        TextField("公网 IP 或域名", text: binding.endpointHost)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .onChange(of: tunnel.endpointHost) { _, _ in viewModel.saveConfig() }
                        Text(":")
                        TextField("443", value: binding.endpointPort, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 85)
                            .onChange(of: tunnel.endpointPort) { _, _ in viewModel.saveConfig() }
                    }
                }

                labeledField("用户 UUID") {
                    HStack {
                        if showSecretField {
                            TextField("UUID", text: realityBinding(index: index, keyPath: \.uuid))
                                .textFieldStyle(.roundedBorder)
                                .font(.body.monospaced())
                        } else {
                            Text(tunnel.maskedUUID)
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                        }
                        Button(showSecretField ? "隐藏" : "显示") {
                            showSecretField.toggle()
                        }
                        .controlSize(.small)
                    }
                }

                labeledField("隧道内 DNS") {
                    TextField("例如：1.1.1.1, 8.8.8.8", text: Binding(
                        get: { tunnel.dnsServers.joined(separator: ", ") },
                        set: { newVal in
                            viewModel.config.tunnels[index].dnsServers = newVal
                                .split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                            viewModel.saveConfig()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                }
            }
            .padding(8)
        }

        GroupBox("TLS Reality 伪装与传输参数") {
            VStack(spacing: 10) {
                labeledField("伪装目标域名 (SNI)") {
                    HStack(spacing: 8) {
                        TextField("www.apple.com", text: realityBinding(index: index, keyPath: \.sni))
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                        Menu("常用") {
                            ForEach(VLESSRealityConfig.recommendedSNIs, id: \.self) { candidate in
                                Button(candidate) {
                                    updateReality(index: index) { $0.sni = candidate }
                                }
                            }
                        }
                        .frame(width: 68)
                    }
                }

                labeledField("Reality 公钥 (pbk)") {
                    TextField("服务端对应的 PublicKey", text: realityBinding(index: index, keyPath: \.publicKey))
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                }

                labeledField("Short ID (sid)") {
                    HStack(spacing: 8) {
                        TextField("8 位十六进制（可选）", text: realityBinding(index: index, keyPath: \.shortId))
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 180)
                        Text("需与服务端 short_id 保持一致")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }

                labeledField("uTLS 浏览器指纹") {
                    HStack(spacing: 8) {
                        Picker("uTLS 指纹", selection: Binding(
                            get: { reality.fingerprint.isEmpty ? "chrome" : reality.fingerprint },
                            set: { newVal in updateReality(index: index) { $0.fingerprint = newVal } }
                        )) {
                            ForEach(VLESSRealityConfig.supportedFingerprints, id: \.self) { fp in
                                Text(fp).tag(fp)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)

                        Text("模拟真实浏览器 TLS 握手特征，降低被识别风险")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }

                labeledField("流控与 UDP 编码") {
                    HStack(spacing: 12) {
                        TextField("xtls-rprx-vision", text: realityBinding(index: index, keyPath: \.flow))
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 175)
                        Text("UDP 编码:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("xudp", text: realityBinding(index: index, keyPath: \.packetEncoding))
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                            .frame(width: 85)
                        Spacer()
                    }
                }
            }
            .padding(8)
        }
    }

    private func realityBinding(
        index: Int,
        keyPath: WritableKeyPath<VLESSRealityConfig, String>
    ) -> Binding<String> {
        Binding(
            get: {
                (viewModel.config.tunnels[index].vlessReality ?? VLESSRealityConfig(uuid: "", publicKey: ""))[keyPath: keyPath]
            },
            set: { newValue in
                updateReality(index: index) { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private func updateReality(index: Int, mutate: (inout VLESSRealityConfig) -> Void) {
        var current = viewModel.config.tunnels[index].vlessReality ?? VLESSRealityConfig(uuid: "", publicKey: "")
        mutate(&current)
        viewModel.config.tunnels[index].vlessReality = current
        viewModel.saveConfig()
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 150, alignment: .trailing)
            content()
        }
    }

    // MARK: - Smart Paste Sheet (WireGuard .conf + vless://)

    private var pasteImportSheet: some View {
        let detectedVLESS = VLESSLinkParser.looksLikeVLESSLink(pastedConfText)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("粘贴配置（自动识别 WireGuard .conf 或 vless:// 链接）")
                    .font(.headline)
                Spacer()
                if !pastedConfText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(detectedVLESS ? "识别为：VLESS + Reality" : "识别为：WireGuard .conf")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((detectedVLESS ? Color.purple : Color.blue).opacity(0.15), in: Capsule())
                        .foregroundStyle(detectedVLESS ? .purple : .blue)
                }
            }

            TextField(detectedVLESS ? "线路名称（留空则自动使用链接 # 后的名称）" : "线路名称（例如：主 WireGuard 隧道）", text: $pastedTunnelName)
                .textFieldStyle(.roundedBorder)

            TextEditor(text: $pastedConfText)
                .font(.system(.body, design: .monospaced))
                .frame(height: 240)
                .overlay(
                    RoundedRectangle(cornerRadius: 6).stroke(.quaternary, lineWidth: 1)
                )

            HStack {
                Text("支持标准 WireGuard INI 配置，或 vless://uuid@host:port?security=reality&sni=...&pbk=...#名称")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { showingPasteSheet = false }
                Button("解析并导入") {
                    do {
                        let imported = try viewModel.importSmartPastedConfig(
                            pastedConfText,
                            preferredName: pastedTunnelName,
                            addNew: pasteModeIsAddNew
                        )
                        selectedTunnelID = imported.id
                        showingPasteSheet = false
                    } catch {
                        viewModel.showBanner(error.localizedDescription, isError: true)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pastedConfText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 600)
    }

    // MARK: - File & Clipboard Helpers

    private func openConfFileDialog(addNew: Bool) {
        let panel = NSOpenPanel()
        panel.title = "选择 WireGuard 配置文件（.conf）"
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "conf") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            importFromURL(url, addNew: addNew)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let first = providers.first else { return false }
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
            Task { @MainActor in
                importFromURL(url, addNew: !viewModel.config.tunnels.isEmpty)
            }
        }
        return true
    }

    private func importFromURL(_ url: URL, addNew: Bool) {
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            let name = url.deletingPathExtension().lastPathComponent
            let imported = try viewModel.importSmartPastedConfig(content, preferredName: name, addNew: addNew)
            selectedTunnelID = imported.id
        } catch {
            viewModel.showBanner("导入失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func exportTunnelConf(_ tunnel: WireGuardTunnel) {
        let panel = NSSavePanel()
        panel.title = "导出 WireGuard 配置文件"
        panel.nameFieldStringValue = "\(tunnel.name).conf"
        if panel.runModal() == .OK, let url = panel.url {
            let text = WireGuardConfigParser.export(tunnel)
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                viewModel.showBanner("已导出到 \(url.lastPathComponent)", isError: false)
            } catch {
                viewModel.showBanner("导出失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    private func copyToClipboard(_ text: String, notice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        viewModel.showBanner(notice, isError: false)
    }
}

/// 一键生成 VLESS + Reality 服务端（Ubuntu）与客户端配置向导弹窗
struct RealityGeneratorSheet: View {
    @Bindable var viewModel: AppViewModel
    let onImported: (WireGuardTunnel) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum OutputTab: String, CaseIterable, Identifiable {
        case ubuntuScript = "Ubuntu 一键部署脚本"
        case serverJSON = "服务端 config.json"
        case shareLink = "客户端 vless:// 链接"
        var id: String { rawValue }
    }

    @State private var tunnelName: String = "Reality 抗封锁主线路"
    @State private var serverHost: String
    @State private var serverPortText: String = "443"
    @State private var sni: String = "www.apple.com"
    @State private var fingerprint: String = "chrome"

    @State private var generatedBundle: RealityDeploymentBundle?
    @State private var errorMessage: String?
    @State private var outputTab: OutputTab = .ubuntuScript
    @State private var copiedHint: String?

    init(
        viewModel: AppViewModel,
        defaultServerHost: String,
        onImported: @escaping (WireGuardTunnel) -> Void
    ) {
        self.viewModel = viewModel
        self.onImported = onImported
        _serverHost = State(initialValue: defaultServerHost)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label("一键生成 VLESS + Reality 服务端与客户端配置", systemImage: "sparkles")
                        .font(.headline)
                    Text("自动调用本机 sing-box 生成全新 X25519 密钥对、UUID 与 Ubuntu 部署脚本；完全不影响现有 WireGuard 服务。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 第一步：填写服务器参数
                    GroupBox("第 1 步：服务器与伪装参数") {
                        VStack(spacing: 10) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("线路名称").font(.caption).foregroundStyle(.secondary)
                                    TextField("Reality 抗封锁主线路", text: $tunnelName)
                                        .textFieldStyle(.roundedBorder)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Ubuntu 服务器公网 IP / 域名").font(.caption).foregroundStyle(.secondary)
                                    TextField("例如：203.0.113.1", text: $serverHost)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.body.monospaced())
                                }
                            }

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("TCP 监听端口（若 443 被占用可改 8443）").font(.caption).foregroundStyle(.secondary)
                                    HStack(spacing: 6) {
                                        TextField("443", text: $serverPortText)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.body.monospaced())
                                            .frame(width: 90)
                                        ForEach(["443", "8443", "2053"], id: \.self) { preset in
                                            Button(preset) {
                                                serverPortText = preset
                                            }
                                            .controlSize(.small)
                                            .buttonStyle(.bordered)
                                        }
                                    }
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("伪装目标域名 (SNI)").font(.caption).foregroundStyle(.secondary)
                                    HStack(spacing: 6) {
                                        TextField("www.apple.com", text: $sni)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.body.monospaced())
                                        Menu("预设") {
                                            ForEach(VLESSRealityConfig.recommendedSNIs, id: \.self) { item in
                                                Button(item) { sni = item }
                                            }
                                        }
                                        .frame(width: 64)
                                    }
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("uTLS 指纹").font(.caption).foregroundStyle(.secondary)
                                    Picker("指纹", selection: $fingerprint) {
                                        ForEach(VLESSRealityConfig.supportedFingerprints, id: \.self) { fp in
                                            Text(fp).tag(fp)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 110)
                                }
                            }

                            HStack {
                                Text("提示：部署脚本执行前会自动检查目标端口是否被 Nginx/其他服务占用，不会覆盖现有服务。")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    runGeneration()
                                } label: {
                                    Label(
                                        generatedBundle == nil ? "立即生成密钥对与部署脚本" : "重新生成新密钥与脚本",
                                        systemImage: "key.fill"
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                        .padding(8)
                    }

                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            Text(errorMessage).font(.caption)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }

                    // 第二步：展示生成结果
                    if let bundle = generatedBundle {
                        GroupBox("第 2 步：在 Ubuntu 服务器执行部署，并导入客户端线路") {
                            VStack(alignment: .leading, spacing: 10) {
                                // 关键参数速览
                                HStack(spacing: 14) {
                                    keyInfoBadge(title: "UUID", value: bundle.uuid)
                                    keyInfoBadge(title: "Short ID", value: bundle.shortId)
                                    keyInfoBadge(title: "PublicKey", value: bundle.keypair.publicKey)
                                }

                                HStack {
                                    Picker("输出内容", selection: $outputTab) {
                                        ForEach(OutputTab.allCases) { tab in
                                            Text(tab.rawValue).tag(tab)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()

                                    Spacer()

                                    if let copiedHint {
                                        Text(copiedHint)
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                    }

                                    Button {
                                        copyCurrentTab(bundle: bundle)
                                    } label: {
                                        Label("一键复制当前内容", systemImage: "doc.on.doc")
                                    }
                                    .controlSize(.small)
                                    .buttonStyle(.borderedProminent)
                                }

                                if outputTab == .ubuntuScript {
                                    Text("用法：SSH 登录 Ubuntu（ssh root@\(bundle.clientTunnel.endpointHost) 或登录后 sudo -i），把下方脚本粘贴进终端回车即可自动安装并启动 sing-box。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                ScrollView {
                                    Text(currentTabText(bundle: bundle))
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                }
                                .frame(height: 235)
                                .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .padding(8)
                        }
                    }
                }
                .padding(16)
            }

            Divider()

            // 底部导入操作栏
            HStack {
                if generatedBundle != nil {
                    Text("建议顺序：先在 Ubuntu 跑完脚本看到「部署并启动成功」，再点击右侧导入并在 WGAppRouter 中切换生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { dismiss() }
                if let bundle = generatedBundle {
                    Button("仅添加到线路列表") {
                        viewModel.addGeneratedRealityTunnel(bundle.clientTunnel, setAsDefault: false)
                        onImported(bundle.clientTunnel)
                        dismiss()
                    }
                    Button("导入并设为主线路") {
                        viewModel.addGeneratedRealityTunnel(bundle.clientTunnel, setAsDefault: true)
                        onImported(bundle.clientTunnel)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(14)
        }
        .frame(width: 780, height: 670)
    }

    private func keyInfoBadge(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
    }

    private func runGeneration() {
        errorMessage = nil
        copiedHint = nil
        guard let port = Int(serverPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(port) else {
            errorMessage = "请输入有效的 TCP 端口号（1-65535，推荐 443 或 8443）"
            return
        }
        let req = RealityDeploymentRequest(
            tunnelName: tunnelName,
            serverHost: serverHost,
            serverPort: port,
            sni: sni,
            fingerprint: fingerprint
        )
        do {
            generatedBundle = try viewModel.generateRealityDeploymentBundle(request: req)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func currentTabText(bundle: RealityDeploymentBundle) -> String {
        switch outputTab {
        case .ubuntuScript: return bundle.ubuntuInstallScript
        case .serverJSON: return bundle.serverConfigJSON
        case .shareLink: return bundle.clientShareLink
        }
    }

    private func copyCurrentTab(bundle: RealityDeploymentBundle) {
        let content = currentTabText(bundle: bundle)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        copiedHint = "已复制到剪贴板"
    }
}

/// 预览编译后的 sing-box JSON 配置
struct CompiledJSONPreviewSheet: View {
    let jsonText: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("编译后的 sing-box 运行配置预览")
                    .font(.headline)
                Spacer()
                Button("复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(jsonText, forType: .string)
                }
                Button("关闭") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(14)
            Divider()
            ScrollView {
                Text(jsonText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
        }
        .frame(width: 720, height: 560)
    }
}
