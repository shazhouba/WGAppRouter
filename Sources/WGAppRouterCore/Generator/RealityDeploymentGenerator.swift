import Foundation
import Security

/// Reality X25519 密钥对（由 sing-box generate reality-keypair 生成）
public struct RealityKeypair: Equatable, Sendable {
    public let privateKey: String
    public let publicKey: String

    public init(privateKey: String, publicKey: String) {
        self.privateKey = privateKey
        self.publicKey = publicKey
    }
}

/// 一键生成 Reality 服务端+客户端配置的输入参数
public struct RealityDeploymentRequest: Equatable, Sendable {
    public var tunnelName: String
    public var serverHost: String
    public var serverPort: Int
    public var sni: String
    public var fingerprint: String

    public init(
        tunnelName: String = "Reality 抗封锁主线路",
        serverHost: String,
        serverPort: Int = 443,
        sni: String = "www.apple.com",
        fingerprint: String = "chrome"
    ) {
        self.tunnelName = tunnelName
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.sni = sni
        self.fingerprint = fingerprint
    }
}

/// 一键生成的完整服务端+客户端部署套装
public struct RealityDeploymentBundle: Equatable, Sendable {
    public let keypair: RealityKeypair
    public let uuid: String
    public let shortId: String
    public let serverConfigJSON: String
    public let ubuntuInstallScript: String
    public let clientTunnel: WireGuardTunnel
    public let clientShareLink: String

    public init(
        keypair: RealityKeypair,
        uuid: String,
        shortId: String,
        serverConfigJSON: String,
        ubuntuInstallScript: String,
        clientTunnel: WireGuardTunnel,
        clientShareLink: String
    ) {
        self.keypair = keypair
        self.uuid = uuid
        self.shortId = shortId
        self.serverConfigJSON = serverConfigJSON
        self.ubuntuInstallScript = ubuntuInstallScript
        self.clientTunnel = clientTunnel
        self.clientShareLink = clientShareLink
    }
}

/// 生成 Reality 配置过程中的错误
public enum RealityGeneratorError: LocalizedError, Equatable, Sendable {
    case singBoxNotFound
    case keypairGenerationFailed(String)
    case invalidInput(String)
    case serializationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .singBoxNotFound:
            return "未找到 sing-box 二进制文件，无法生成 Reality 密钥对"
        case .keypairGenerationFailed(let detail):
            return "生成 Reality 密钥对失败：\(detail)"
        case .invalidInput(let msg):
            return msg
        case .serializationFailed(let detail):
            return "序列化服务端配置失败：\(detail)"
        }
    }
}

/// 一键生成 VLESS + Reality 服务端配置（Ubuntu sing-box）与客户端配置的工具
public enum RealityDeploymentGenerator {
    /// 调用本地 sing-box 生成标准 X25519 Reality 密钥对
    public static func generateKeypair(singBoxPath: String? = nil) throws -> RealityKeypair {
        guard let bin = AppPaths.discoverSingBoxBinary(preferredPath: singBoxPath) else {
            throw RealityGeneratorError.singBoxNotFound
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = ["generate", "reality-keypair"]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            throw RealityGeneratorError.keypairGenerationFailed(error.localizedDescription)
        }

        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard proc.terminationStatus == 0 else {
            throw RealityGeneratorError.keypairGenerationFailed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        var privateKey: String?
        var publicKey: String?
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("PrivateKey:") {
                privateKey = String(line.dropFirst("PrivateKey:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if line.hasPrefix("PublicKey:") {
                publicKey = String(line.dropFirst("PublicKey:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        guard let priv = privateKey, !priv.isEmpty, let pub = publicKey, !pub.isEmpty else {
            throw RealityGeneratorError.keypairGenerationFailed("输出解析失败：\(output)")
        }
        return RealityKeypair(privateKey: priv, publicKey: pub)
    }

    /// 使用系统安全随机数生成偶数长度的十六进制 short_id（默认 4 字节 = 8 位十六进制）
    public static func generateRandomShortId(byteCount: Int = 4) -> String {
        let count = max(1, min(8, byteCount))
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for i in 0..<count {
                bytes[i] = UInt8.random(in: 0...255)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// 一键生成完整套件（自动生成密钥对、UUID 与 short_id）
    public static func generateBundle(
        request: RealityDeploymentRequest,
        singBoxPath: String? = nil
    ) throws -> RealityDeploymentBundle {
        let keypair = try generateKeypair(singBoxPath: singBoxPath)
        let uuid = UUID().uuidString.lowercased()
        let shortId = generateRandomShortId(byteCount: 4)
        return try buildBundle(request: request, keypair: keypair, uuid: uuid, shortId: shortId)
    }

    /// 使用给定密钥与参数组装服务端配置、Ubuntu 一键部署脚本与客户端线路（便于单元测试确定性校验）
    public static func buildBundle(
        request: RealityDeploymentRequest,
        keypair: RealityKeypair,
        uuid: String,
        shortId: String
    ) throws -> RealityDeploymentBundle {
        let host = request.serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw RealityGeneratorError.invalidInput("请填写服务器公网 IP 或域名")
        }
        guard (1...65535).contains(request.serverPort) else {
            throw RealityGeneratorError.invalidInput("监听端口需在 1-65535 之间（推荐 443 或 8443）")
        }
        let sni = request.sni.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sni.isEmpty else {
            throw RealityGeneratorError.invalidInput("请填写伪装目标域名（SNI），例如 www.apple.com")
        }
        let fingerprint = request.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "chrome"
            : request.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        let tunnelName = request.tunnelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Reality (\(host))"
            : request.tunnelName.trimmingCharacters(in: .whitespacesAndNewlines)

        // 若填写的是 IPv6 地址则监听双栈 "::"，否则监听 "0.0.0.0" 避免禁用 IPv6 的 Ubuntu VPS 绑定失败
        let listenAddress = host.contains(":") ? "::" : "0.0.0.0"

        let serverConfigDict: [String: Any] = [
            "log": [
                "level": "info",
                "timestamp": true
            ],
            "inbounds": [
                [
                    "type": "vless",
                    "tag": "vless-in",
                    "listen": listenAddress,
                    "listen_port": request.serverPort,
                    "users": [
                        [
                            "name": "wgapprouter",
                            "uuid": uuid,
                            "flow": "xtls-rprx-vision"
                        ]
                    ],
                    "tls": [
                        "enabled": true,
                        "server_name": sni,
                        "reality": [
                            "enabled": true,
                            "handshake": [
                                "server": sni,
                                "server_port": 443
                            ],
                            "private_key": keypair.privateKey,
                            "short_id": [shortId]
                        ]
                    ]
                ]
            ],
            "outbounds": [
                [
                    "type": "direct",
                    "tag": "direct"
                ]
            ]
        ]

        let serverConfigJSON: String
        do {
            let data = try JSONSerialization.data(
                withJSONObject: serverConfigDict,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            guard let json = String(data: data, encoding: .utf8) else {
                throw RealityGeneratorError.serializationFailed("UTF-8 编码失败")
            }
            serverConfigJSON = json
        } catch let err as RealityGeneratorError {
            throw err
        } catch {
            throw RealityGeneratorError.serializationFailed(error.localizedDescription)
        }

        let realityConfig = VLESSRealityConfig(
            uuid: uuid,
            flow: "xtls-rprx-vision",
            sni: sni,
            publicKey: keypair.publicKey,
            shortId: shortId,
            fingerprint: fingerprint,
            packetEncoding: "xudp"
        )

        var clientTunnel = WireGuardTunnel.makeVLESSReality(
            name: tunnelName,
            enabled: true,
            serverHost: host,
            serverPort: request.serverPort,
            reality: realityConfig,
            dnsServers: ["1.1.1.1"]
        )
        let shareLink = VLESSLinkParser.export(clientTunnel) ?? ""
        clientTunnel.rawConfig = shareLink

        let script = buildUbuntuInstallScript(
            port: request.serverPort,
            sni: sni,
            serverConfigJSON: serverConfigJSON
        )

        return RealityDeploymentBundle(
            keypair: keypair,
            uuid: uuid,
            shortId: shortId,
            serverConfigJSON: serverConfigJSON,
            ubuntuInstallScript: script,
            clientTunnel: clientTunnel,
            clientShareLink: shareLink
        )
    }

    private static func buildUbuntuInstallScript(
        port: Int,
        sni: String,
        serverConfigJSON: String
    ) -> String {
        """
        #!/usr/bin/env bash
        # WGAppRouter VLESS + Reality 服务端一键部署脚本（适用于 Ubuntu 20.04 / 22.04 / 24.04）
        # 说明：不修改也不影响本机已有的 WireGuard 服务；部署前会先检查目标 TCP 端口是否被占用。
        set -euo pipefail

        PORT=\(port)
        SNI="\(sni)"

        if [[ $EUID -ne 0 ]]; then
          echo "请使用 root 权限执行（例如：sudo bash deploy-reality.sh）" >&2
          exit 1
        fi

        echo "==> 1/5 检查 TCP 端口 ${PORT} 占用情况..."
        if command -v ss >/dev/null 2>&1; then
          OCCUPIED="$(ss -tlnp "sport = :${PORT}" 2>/dev/null | tail -n +2 | grep -v 'sing-box' || true)"
          if [[ -n "$OCCUPIED" ]]; then
            echo "❌ 错误：TCP 端口 ${PORT} 已被其他进程占用：" >&2
            echo "$OCCUPIED" >&2
            echo "" >&2
            echo "👉 解决方法：不要强停现有服务，请回到 WGAppRouter 的「一键生成 Reality 配置」窗口，将端口改为 8443 或 2053 重新生成并执行即可。" >&2
            exit 1
          fi
        fi
        echo "    端口 TCP/${PORT} 可用。"

        echo "==> 2/5 检查并安装 sing-box..."
        if ! command -v sing-box >/dev/null 2>&1; then
          apt-get update -y
          apt-get install -y curl ca-certificates gnupg
          mkdir -p /etc/apt/keyrings
          curl -fsSL https://sing-box.app/gpg.key -o /etc/apt/keyrings/sagernet.asc
          chmod a+r /etc/apt/keyrings/sagernet.asc
          echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/sagernet.asc] https://deb.sagernet.org/ * *" > /etc/apt/sources.list.d/sagernet.list
          apt-get update -y
          apt-get install -y sing-box
        fi
        echo "    已就绪：$(sing-box version | head -n 1)"

        echo "==> 3/5 写入 /etc/sing-box/config.json 并校验配置..."
        mkdir -p /etc/sing-box
        if [[ -f /etc/sing-box/config.json ]]; then
          cp /etc/sing-box/config.json "/etc/sing-box/config.json.bak.$(date +%Y%m%d%H%M%S)"
        fi

        cat <<'WGAPPROUTER_EOF' > /etc/sing-box/config.json
        \(serverConfigJSON)
        WGAPPROUTER_EOF

        chmod 600 /etc/sing-box/config.json
        sing-box check -c /etc/sing-box/config.json
        echo "    配置校验通过。"

        echo "==> 4/5 启动并设置 sing-box 开机自启..."
        if [[ ! -f /etc/systemd/system/sing-box.service && ! -f /lib/systemd/system/sing-box.service && ! -f /usr/lib/systemd/system/sing-box.service ]]; then
          cat <<'UNIT_EOF' > /etc/systemd/system/sing-box.service
        [Unit]
        Description=sing-box VLESS Reality Service
        After=network-online.target nss-lookup.target
        Wants=network-online.target

        [Service]
        ExecStart=/usr/bin/sing-box run -c /etc/sing-box/config.json
        Restart=on-failure
        RestartSec=5s
        LimitNOFILE=infinity

        [Install]
        WantedBy=multi-user.target
        UNIT_EOF
        fi

        systemctl daemon-reload
        systemctl enable --now sing-box
        systemctl restart sing-box

        echo "==> 5/5 检查防火墙与运行状态..."
        if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
          ufw allow "${PORT}/tcp" >/dev/null 2>&1 || true
          echo "    已自动在 UFW 防火墙放行 TCP/${PORT}。"
        fi

        sleep 1
        systemctl is-active --quiet sing-box
        echo ""
        echo "✅ VLESS + Reality 服务端部署并启动成功！"
        echo "   监听端口：TCP/${PORT}（伪装域名：${SNI}）"
        echo "   提示：如果云服务商（如阿里云/AWS/Vultr/GCP）有外部安全组，请确认已放行入站 TCP/${PORT}。"
        echo "   查看日志命令：journalctl -u sing-box -n 30 --no-pager"
        """
    }
}
