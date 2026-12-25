import Foundation

/// 配置编译错误
public enum ConfigCompileError: LocalizedError, Equatable, Sendable {
    case noActiveTunnel
    case invalidTunnel(String, [String])
    case missingRuleSet(String)
    case jsonSerializationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noActiveTunnel:
            return "尚未配置或启用任何隧道线路，请先导入 WireGuard .conf 或配置 VLESS + Reality 线路"
        case .invalidTunnel(let name, let reasons):
            return "隧道「\(name)」配置不完整：\(reasons.joined(separator: "；"))"
        case .missingRuleSet(let tag):
            return "未找到规则集文件「\(tag).srs」，请前往「设置与日志」点击「立即更新规则集」或重新安装后台服务"
        case .jsonSerializationFailed(let reason):
            return "生成 sing-box 配置失败：\(reason)"
        }
    }
}

/// 将 AppRouterConfig 编译为兼容 sing-box 1.14+ 的零警告 JSON 配置
public enum SingBoxConfigCompiler {
    /// 编译配置并返回格式化后的 JSON 字符串
    public static func compile(
        config: AppRouterConfig,
        detectedLocalDNS: String? = nil,
        ruleSetDir: String? = nil
    ) throws -> String {
        let dict = try compileDictionary(
            config: config,
            detectedLocalDNS: detectedLocalDNS,
            ruleSetDir: ruleSetDir
        )
        do {
            let data = try JSONSerialization.data(
                withJSONObject: dict,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            guard let json = String(data: data, encoding: .utf8) else {
                throw ConfigCompileError.jsonSerializationFailed("UTF-8 编码失败")
            }
            return json
        } catch let err as ConfigCompileError {
            throw err
        } catch {
            throw ConfigCompileError.jsonSerializationFailed(error.localizedDescription)
        }
    }

    /// 生成顶层 JSON 字典对象
    public static func compileDictionary(
        config: AppRouterConfig,
        detectedLocalDNS: String? = nil,
        ruleSetDir: String? = nil
    ) throws -> [String: Any] {
        // 1. 仅按需编译「当前默认主线路 + 被任意启用规则显式引用的线路」；
        //    闲置备用线路保持 enabled=true 可随时一键切换，但不编译进 sing-box，避免后台空跑 25s WireGuard 保活心跳
        guard let defaultTunnel = config.activeDefaultTunnel, defaultTunnel.enabled else {
            throw ConfigCompileError.noActiveTunnel
        }
        let activeTunnels = collectReferencedActiveTunnels(config: config, defaultTunnel: defaultTunnel)
        guard !activeTunnels.isEmpty else {
            throw ConfigCompileError.noActiveTunnel
        }

        for tunnel in activeTunnels {
            let errors = tunnel.validationErrors
            if !errors.isEmpty {
                throw ConfigCompileError.invalidTunnel(tunnel.name, errors)
            }
        }

        // 1.5 解析并校验配置中实际引用到的本地二进制规则集（geosite-cn / geoip-cn）
        let resolvedRuleSets = try resolveReferencedRuleSets(config: config, preferredDir: ruleSetDir)

        // 2. 确定本地上游 DNS（优先物理网卡探测值，否则使用兜底 DNS）
        let localDNSServer = selectSafeLocalDNS(
            detected: detectedLocalDNS,
            fallback: config.networkSettings.fallbackLocalDNS
        )

        // 3. 按协议分别构建 WireGuard endpoints 与 VLESS + Reality outbounds
        var wireguardEndpoints: [[String: Any]] = []
        var outbounds: [[String: Any]] = []
        for tunnel in activeTunnels {
            switch tunnel.protocolType {
            case .wireguard:
                wireguardEndpoints.append(
                    buildWireGuardEndpoint(tunnel: tunnel, enableIPv6: config.networkSettings.enableIPv6)
                )
            case .vlessReality:
                outbounds.append(buildVLESSRealityOutbound(tunnel: tunnel))
            }
        }
        outbounds.append([
            "type": "direct",
            "tag": "direct"
        ])

        // 4. 构建 DNS 服务器与规则（联动单 App 域名子规则，并保护隧道域名 Endpoint 不死锁）
        let dnsConfig = buildDNSConfig(
            config: config,
            enabledTunnels: activeTunnels,
            defaultTunnel: defaultTunnel,
            localDNSServer: localDNSServer
        )

        // 5. 构建 TUN 入站
        let tunInbound = buildTUNInbound(config: config, defaultTunnel: defaultTunnel)

        // 6. 构建 3 层优先级路由规则（含按需挂载的本地二进制 rule_set）
        let routeConfig = buildRouteConfig(
            config: config,
            enabledTunnels: activeTunnels,
            defaultTunnel: defaultTunnel,
            resolvedRuleSets: resolvedRuleSets
        )

        // 7. 构建 Clash API 与 FakeIP 持久化缓存（保证热重载后已有连接的 FakeIP 映射不丢失）
        var experimental: [String: Any] = [
            "clash_api": [
                "external_controller": "127.0.0.1:\(config.networkSettings.clashAPIPort)",
                "secret": config.networkSettings.clashAPISecret
            ]
        ]
        if config.networkSettings.dnsStrategy == .smartFakeIP {
            experimental["cache_file"] = [
                "enabled": true,
                "path": "cache.db",
                "store_fakeip": true
            ]
        }

        var root: [String: Any] = [
            "log": [
                "level": config.networkSettings.singBoxLogLevel.rawValue,
                "timestamp": true
            ],
            "dns": dnsConfig,
            "inbounds": [tunInbound],
            "outbounds": outbounds,
            "route": routeConfig,
            "experimental": experimental
        ]
        if !wireguardEndpoints.isEmpty {
            root["endpoints"] = wireguardEndpoints
        }
        return root
    }

    // MARK: - WireGuard Endpoint

    private static func buildWireGuardEndpoint(tunnel: WireGuardTunnel, enableIPv6: Bool) -> [String: Any] {
        let filteredAddresses: [String]
        if enableIPv6 {
            filteredAddresses = tunnel.addresses
        } else {
            let v4 = tunnel.addresses.filter { !$0.contains(":") }
            filteredAddresses = v4.isEmpty ? tunnel.addresses : v4
        }

        var peer: [String: Any] = [
            "address": tunnel.endpointHost,
            "port": tunnel.endpointPort,
            "public_key": tunnel.peerPublicKey,
            "allowed_ips": tunnel.allowedIPs.isEmpty ? ["0.0.0.0/0", "::/0"] : tunnel.allowedIPs
        ]
        if let psk = tunnel.preSharedKey, !psk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            peer["pre_shared_key"] = psk.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let keepalive = tunnel.persistentKeepalive, keepalive > 0 {
            peer["persistent_keepalive_interval"] = keepalive
        }

        var endpoint: [String: Any] = [
            "type": "wireguard",
            "tag": tunnel.outboundTag,
            "mtu": max(1280, min(1500, tunnel.mtu)),
            "address": filteredAddresses,
            "private_key": tunnel.privateKey,
            "peers": [peer]
        ]
        if let listenPort = tunnel.listenPort, listenPort > 0 {
            endpoint["listen_port"] = listenPort
        }
        return endpoint
    }

    // MARK: - VLESS + Reality Outbound

    private static func buildVLESSRealityOutbound(tunnel: WireGuardTunnel) -> [String: Any] {
        let reality = tunnel.vlessReality ?? VLESSRealityConfig(uuid: "", publicKey: "")

        var realityDict: [String: Any] = [
            "enabled": true,
            "public_key": reality.publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
        let shortId = reality.shortId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shortId.isEmpty {
            realityDict["short_id"] = shortId
        }

        let fingerprint = reality.fingerprint.trimmingCharacters(in: .whitespacesAndNewlines)
        let tlsDict: [String: Any] = [
            "enabled": true,
            "server_name": reality.sni.trimmingCharacters(in: .whitespacesAndNewlines),
            "utls": [
                "enabled": true,
                "fingerprint": fingerprint.isEmpty ? "chrome" : fingerprint
            ],
            "reality": realityDict
        ]

        var outbound: [String: Any] = [
            "type": "vless",
            "tag": tunnel.outboundTag,
            "server": tunnel.endpointHost.trimmingCharacters(in: .whitespacesAndNewlines),
            "server_port": tunnel.endpointPort,
            "uuid": reality.uuid.trimmingCharacters(in: .whitespacesAndNewlines),
            "tls": tlsDict
        ]

        let flow = reality.flow.trimmingCharacters(in: .whitespacesAndNewlines)
        if !flow.isEmpty {
            outbound["flow"] = flow
        }
        let packetEncoding = reality.packetEncoding.trimmingCharacters(in: .whitespacesAndNewlines)
        if !packetEncoding.isEmpty {
            outbound["packet_encoding"] = packetEncoding
        }

        return outbound
    }

    // MARK: - TUN Inbound

    private static func buildTUNInbound(config: AppRouterConfig, defaultTunnel: WireGuardTunnel) -> [String: Any] {
        var addresses = [config.networkSettings.tunAddressIPv4]
        if config.networkSettings.enableIPv6 {
            addresses.append("fdfe:dcba:9876::1/126")
        }

        // WireGuard 时 TUN MTU 略小于或等于 WG MTU 避免外层二次分片；VLESS + Reality 走 TCP 直接取 1400
        let tunMTU: Int
        switch defaultTunnel.protocolType {
        case .wireguard:
            tunMTU = max(1280, min(defaultTunnel.mtu, 1400))
        case .vlessReality:
            tunMTU = 1400
        }

        var inbound: [String: Any] = [
            "type": "tun",
            "tag": "tun-in",
            "address": addresses,
            "mtu": tunMTU,
            "auto_route": true,
            "strict_route": config.networkSettings.strictRoute,
            "stack": "mixed"
        ]

        // 在操作系统路由层直接排除局域网私有段，防止本地路由器（192.168.0.1）及内网设备被吸入 TUN 导致不可达或超时；
        // 同时智能避让用户在单 App 子规则中显式指定走 WireGuard 的私有网段，且绝不排除 TUN 自身 172.19.0.0/30（保护 TUN DNS）
        if config.networkSettings.bypassPrivateNetworks {
            let excluded = computeTUNRouteExcludeAddresses(config: config)
            if !excluded.isEmpty {
                inbound["route_exclude_address"] = excluded
            }
        }

        return inbound
    }

    private static func computeTUNRouteExcludeAddresses(config: AppRouterConfig) -> [String] {
        // 检查是否有启用中的子规则显式将某个私有网段指向 WireGuard 隧道
        var tunnelUses10 = false
        var tunnelUses172 = false
        var tunnelUses192 = false

        for policy in config.appPolicies where policy.enabled {
            guard case .custom(_, let subRules) = policy.mode else { continue }
            for subRule in subRules where subRule.enabled {
                guard case .tunnel = subRule.target else { continue }
                for matcher in subRule.matchers where matcher.type == .ipCIDR {
                    let ip = matcher.normalizedValue.split(separator: "/").first.map(String.init) ?? ""
                    let octets = ip.split(separator: ".").compactMap { Int($0) }
                    guard octets.count == 4 else { continue }
                    if octets[0] == 10 {
                        tunnelUses10 = true
                    } else if octets[0] == 172 && (16...31).contains(octets[1]) {
                        tunnelUses172 = true
                    } else if octets[0] == 192 && octets[1] == 168 {
                        tunnelUses192 = true
                    }
                }
            }
        }

        var excluded: [String] = []
        if !tunnelUses10 {
            excluded.append("10.0.0.0/8")
        }
        excluded.append("169.254.0.0/16")
        if !tunnelUses172 {
            // 排除除 TUN 所在 172.19.x.x 外的全部 172.16.0.0/12，确保 172.19.0.2（TUN DNS）仍走 TUN
            excluded.append(contentsOf: [
                "172.16.0.0/15",
                "172.18.0.0/16",
                "172.20.0.0/14",
                "172.24.0.0/13"
            ])
        }
        if !tunnelUses192 {
            excluded.append("192.168.0.0/16")
        }
        excluded.append(contentsOf: [
            "224.0.0.0/4",
            "255.255.255.255/32"
        ])
        if config.networkSettings.enableIPv6 {
            // 不排除 fc00::/18（保留给 FakeIP IPv6 范围）
            excluded.append(contentsOf: [
                "fe80::/10",
                "ff00::/8"
            ])
        }
        return excluded
    }

    // MARK: - DNS Config

    private static func buildDNSConfig(
        config: AppRouterConfig,
        enabledTunnels: [WireGuardTunnel],
        defaultTunnel: WireGuardTunnel,
        localDNSServer: String
    ) -> [String: Any] {
        var servers: [[String: Any]] = [
            buildDNSServerEntry(tag: "dns-local", address: localDNSServer, detour: nil)
        ]

        for tunnel in enabledTunnels {
            let preferredDNS = selectTunnelDNS(from: tunnel.dnsServers, enableIPv6: config.networkSettings.enableIPv6)
            servers.append(
                buildDNSServerEntry(
                    tag: dnsTag(for: tunnel),
                    address: preferredDNS,
                    detour: tunnel.outboundTag
                )
            )
        }

        if config.networkSettings.dnsStrategy == .smartFakeIP {
            var fakeIPServer: [String: Any] = [
                "tag": "dns-fakeip",
                "type": "fakeip",
                "inet4_range": "198.18.0.0/15"
            ]
            if config.networkSettings.enableIPv6 {
                fakeIPServer["inet6_range"] = "fc00::/18"
            }
            servers.append(fakeIPServer)
        }

        var dnsRules: [[String: Any]] = []

        // 1. 所有 WireGuard 隧道如果使用域名 Endpoint，强制走本地 DNS 解析（防止先有鸡还是先有蛋的死锁）
        let endpointDomains = enabledTunnels
            .map(\.endpointHost)
            .filter { !isIPAddress($0) }
        if !endpointDomains.isEmpty {
            dnsRules.append([
                "domain": Array(Set(endpointDomains)).sorted(),
                "server": "dns-local"
            ])
        }

        if config.networkSettings.dnsStrategy == .smartFakeIP {
            // 私有网段反向 PTR / Bonjour 服务发现查询直接快速返回 NXDOMAIN，避免发往公网或失效网关引发 10s 超时刷屏
            dnsRules.append([
                "domain_suffix": [
                    "168.192.in-addr.arpa",
                    "10.in-addr.arpa",
                    "16.172.in-addr.arpa",
                    "17.172.in-addr.arpa",
                    "18.172.in-addr.arpa",
                    "19.172.in-addr.arpa",
                    "20.172.in-addr.arpa",
                    "21.172.in-addr.arpa",
                    "22.172.in-addr.arpa",
                    "23.172.in-addr.arpa",
                    "24.172.in-addr.arpa",
                    "25.172.in-addr.arpa",
                    "26.172.in-addr.arpa",
                    "27.172.in-addr.arpa",
                    "28.172.in-addr.arpa",
                    "29.172.in-addr.arpa",
                    "30.172.in-addr.arpa",
                    "31.172.in-addr.arpa",
                    "254.169.in-addr.arpa"
                ],
                "action": "predefined",
                "rcode": "NXDOMAIN"
            ])
            // 局域网与本地保留域名不走 FakeIP，直接返回真实局域网 IP
            dnsRules.append([
                "domain_suffix": ["local", "lan", "home.arpa", "arpa", "localhost"],
                "server": "dns-local"
            ])
            if config.networkSettings.enableIPv6 {
                dnsRules.append([
                    "query_type": ["A", "AAAA"],
                    "server": "dns-fakeip"
                ])
            } else {
                // 未开启 IPv6 时仅对 A 记录返回 FakeIP，对 AAAA 返回空 NOERROR 避免本地 DNS 污染 IPv6 或 Happy Eyeballs 延迟
                dnsRules.append([
                    "query_type": ["A"],
                    "server": "dns-fakeip"
                ])
                dnsRules.append([
                    "query_type": ["AAAA"],
                    "action": "predefined",
                    "rcode": "NOERROR"
                ])
            }

            return [
                "servers": servers,
                "rules": dnsRules,
                "final": "dns-local"
            ]
        }

        // 2. 传统真实 IP 模式：联动单 App 叠加子规则与全局域名规则中的域名条件
        for policy in config.appPolicies where policy.enabled {
            guard case .custom(_, let subRules) = policy.mode else { continue }
            for subRule in subRules where subRule.enabled {
                appendDNSRules(
                    for: subRule,
                    config: config,
                    defaultTunnel: defaultTunnel,
                    to: &dnsRules
                )
            }
        }

        for globalRule in config.globalTargetRules where globalRule.enabled {
            appendDNSRules(
                for: globalRule,
                config: config,
                defaultTunnel: defaultTunnel,
                to: &dnsRules
            )
        }

        let finalDNS: String
        switch config.networkSettings.dnsStrategy {
        case .smartFakeIP, .ruleLinkedLocalDefault:
            finalDNS = "dns-local"
        case .ruleLinkedTunnelDefault:
            finalDNS = dnsTag(for: defaultTunnel)
        }

        return [
            "servers": servers,
            "rules": dnsRules,
            "final": finalDNS
        ]
    }

    private static func buildDNSServerEntry(tag: String, address: String, detour: String?) -> [String: Any] {
        // 支持纯 IP（默认 UDP/53）或带端口 IP（如 1.1.1.1:5353）
        var host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var port: Int? = nil

        if host.hasPrefix("["), let closeIdx = host.firstIndex(of: "]") {
            let inner = String(host[host.index(after: host.startIndex)..<closeIdx])
            let tail = host[host.index(after: closeIdx)...]
            if tail.hasPrefix(":"), let parsedPort = Int(tail.dropFirst()) {
                port = parsedPort
            }
            host = inner
        } else if host.filter({ $0 == ":" }).count == 1, let colon = host.firstIndex(of: ":") {
            let portCandidate = String(host[host.index(after: colon)...])
            if let parsedPort = Int(portCandidate) {
                host = String(host[..<colon])
                port = parsedPort
            }
        }

        var entry: [String: Any] = [
            "tag": tag,
            "type": "udp",
            "server": host
        ]
        if let port, port != 53 {
            entry["server_port"] = port
        }
        if let detour {
            entry["detour"] = detour
        }
        return entry
    }

    private static func dnsTag(for tunnel: WireGuardTunnel) -> String {
        "dns-\(tunnel.outboundTag)"
    }

    private static func appendDNSRules(
        for subRule: TargetSubRule,
        config: AppRouterConfig,
        defaultTunnel: WireGuardTunnel,
        to dnsRules: inout [[String: Any]]
    ) {
        let targetDNSTag: String?
        switch subRule.target {
        case .direct:
            targetDNSTag = "dns-local"
        case .tunnel(let tunnelId):
            if let resolved = config.resolveTunnel(for: tunnelId) {
                targetDNSTag = dnsTag(for: resolved)
            } else {
                targetDNSTag = dnsTag(for: defaultTunnel)
            }
        case .reject:
            targetDNSTag = nil
        }

        guard let serverTag = targetDNSTag else { return }
        let grouped = groupMatchers(subRule.matchers)
        // 按匹配器类型拆分为独立 DNS 规则，避免同一条规则中多字段变成 AND 关系
        if !grouped.domainSuffix.isEmpty {
            dnsRules.append([
                "domain_suffix": grouped.domainSuffix,
                "server": serverTag
            ])
        }
        if !grouped.domainExact.isEmpty {
            dnsRules.append([
                "domain": grouped.domainExact,
                "server": serverTag
            ])
        }
        if !grouped.domainKeyword.isEmpty {
            dnsRules.append([
                "domain_keyword": grouped.domainKeyword,
                "server": serverTag
            ])
        }
        if !grouped.domainRuleSets.isEmpty {
            dnsRules.append([
                "rule_set": grouped.domainRuleSets,
                "server": serverTag
            ])
        }
    }

    // MARK: - Route Config (3 层优先级路由引擎)

    private struct ResolvedRuleSetEntry {
        let tag: String
        let path: String
    }

    private static func resolveReferencedRuleSets(
        config: AppRouterConfig,
        preferredDir: String?
    ) throws -> [ResolvedRuleSetEntry] {
        var needed = Set<String>()
        for policy in config.appPolicies where policy.enabled {
            guard case .custom(_, let subRules) = policy.mode else { continue }
            for subRule in subRules where subRule.enabled {
                for matcher in subRule.matchers where matcher.type == .ruleSet {
                    let tag = matcher.normalizedValue
                    if !tag.isEmpty {
                        needed.insert(tag)
                    }
                }
            }
        }

        for globalRule in config.globalTargetRules where globalRule.enabled {
            for matcher in globalRule.matchers where matcher.type == .ruleSet {
                let tag = matcher.normalizedValue
                if !tag.isEmpty {
                    needed.insert(tag)
                }
            }
        }

        var entries: [ResolvedRuleSetEntry] = []
        for tag in needed.sorted() {
            if let builtIn = BuiltInRuleSet(rawValue: tag) {
                guard let path = AppPaths.discoverRuleSetFile(for: builtIn, preferredDir: preferredDir) else {
                    throw ConfigCompileError.missingRuleSet(tag)
                }
                entries.append(ResolvedRuleSetEntry(tag: tag, path: path))
            } else if let preferredDir {
                let customPath = URL(fileURLWithPath: preferredDir, isDirectory: true)
                    .appendingPathComponent("\(tag).srs").path
                guard FileManager.default.isReadableFile(atPath: customPath) else {
                    throw ConfigCompileError.missingRuleSet(tag)
                }
                entries.append(ResolvedRuleSetEntry(tag: tag, path: customPath))
            } else {
                throw ConfigCompileError.missingRuleSet(tag)
            }
        }
        return entries
    }

    private static func buildRouteConfig(
        config: AppRouterConfig,
        enabledTunnels: [WireGuardTunnel],
        defaultTunnel: WireGuardTunnel,
        resolvedRuleSets: [ResolvedRuleSetEntry]
    ) -> [String: Any] {
        var rules: [[String: Any]] = []

        // === 第 0 层：协议嗅探、DNS 劫持、系统防环路 ===
        rules.append(["action": "sniff"])
        rules.append([
            "protocol": "dns",
            "action": "hijack-dns"
        ])
        rules.append([
            "port": 53,
            "action": "hijack-dns"
        ])

        // 仅放行各隧道服务端自身的传输层端口，避免死循环：
        // - WireGuard 仅放行 UDP + endpointPort
        // - VLESS + Reality 仅放行 TCP + endpointPort
        // 不拦截同一台服务器上的其他业务端口（如 TCP 4991、SSH 22 等），使其仍可按 App 规则走隧道
        var seenEndpointKeys = Set<String>()
        for tunnel in enabledTunnels where isIPAddress(tunnel.endpointHost) {
            let cidr = tunnel.endpointHost.contains(":") ? "\(tunnel.endpointHost)/128" : "\(tunnel.endpointHost)/32"
            let network = tunnel.protocolType == .wireguard ? "udp" : "tcp"
            let key = "\(network):\(cidr):\(tunnel.endpointPort)"
            guard seenEndpointKeys.insert(key).inserted else { continue }
            rules.append([
                "ip_cidr": [cidr],
                "network": network,
                "port": tunnel.endpointPort,
                "outbound": "direct"
            ])
        }

        // 本机回环与组播/广播地址始终直连（不干扰本机服务与 AirDrop/mDNS）
        rules.append([
            "ip_cidr": [
                "127.0.0.0/8",
                "169.254.0.0/16",
                "224.0.0.0/4",
                "255.255.255.255/32",
                "::1/128",
                "fe80::/10",
                "ff00::/8"
            ],
            "outbound": "direct"
        ])

        let useSmartFakeIP = (config.networkSettings.dnsStrategy == .smartFakeIP)
        let resolveStrategy = config.networkSettings.enableIPv6 ? "prefer_ipv4" : "ipv4_only"

        // === 第 1 层：单 App 专属增强（QUIC 回落）与单 App 内部叠加子规则（App AND 目标域名/IP） ===
        // 放在私有网段放行之前，确保如果用户在 Chrome 里显式指定了公司内网 IP 走 WG，不会被私有网段放行提前截胡！
        for policy in config.appPolicies where policy.enabled {
            guard let appCondition = buildAppMatchRule(policy.matchType) else { continue }

            // 可选：针对 Chrome 等浏览器，禁用 UDP/443（QUIC），让其无感回落至 TCP/TLS 以保证 100% SNI 识别
            if policy.disableQUIC {
                rules.append([
                    "type": "logical",
                    "mode": "and",
                    "rules": [
                        appCondition,
                        [
                            "network": "udp",
                            "port": 443
                        ]
                    ],
                    "action": "reject"
                ])
            }

            if case .custom(let defaultTarget, let subRules) = policy.mode {
                let policyDefaultTunnel: WireGuardTunnel = {
                    if case .tunnel(let tid) = defaultTarget {
                        return config.resolveTunnel(for: tid) ?? defaultTunnel
                    }
                    return defaultTunnel
                }()

                for subRule in subRules where subRule.enabled {
                    let grouped = groupMatchers(subRule.matchers)

                    // 1) 优先编译所有域名类条件（含 geosite-cn）与显式 ip_cidr，零额外解析直接命中
                    if let primaryCondition = buildPrimaryTargetCondition(grouped) {
                        let combinedRule: [String: Any] = [
                            "type": "logical",
                            "mode": "and",
                            "rules": [appCondition, primaryCondition]
                        ]
                        appendTargetRules(
                            baseRule: combinedRule,
                            target: subRule.target,
                            to: &rules,
                            config: config,
                            defaultTunnel: defaultTunnel,
                            useSmartFakeIP: useSmartFakeIP,
                            resolveStrategy: resolveStrategy
                        )
                    }

                    // 2) 编译 IP 规则集条件（如 geoip-cn）：
                    // - 当后续默认走 WireGuard（L3 隧道必须客户端解析 IP）时，先经隧道 DNS 解析再判 geoip-cn；
                    // - 当后续默认走 VLESS + Reality 时，不再强迫所有海外域名先走客户端跨境 UDP DNS 解析
                    //   （geosite-cn 已处理大陆域名直连，geoip-cn 直接匹配纯 IP 连接，其余海外域名直接透传 FQDN 给服务端本地极速解析！）
                    if !grouped.ipRuleSets.isEmpty {
                        if useSmartFakeIP && policyDefaultTunnel.protocolType == .wireguard {
                            var preResolveRule = appCondition
                            preResolveRule["action"] = "resolve"
                            preResolveRule["server"] = dnsTag(for: policyDefaultTunnel)
                            preResolveRule["strategy"] = resolveStrategy
                            rules.append(preResolveRule)
                        }

                        let ipRuleSetCombined: [String: Any] = [
                            "type": "logical",
                            "mode": "and",
                            "rules": [
                                appCondition,
                                ["rule_set": grouped.ipRuleSets]
                            ]
                        ]
                        appendTargetRules(
                            baseRule: ipRuleSetCombined,
                            target: subRule.target,
                            to: &rules,
                            config: config,
                            defaultTunnel: defaultTunnel,
                            useSmartFakeIP: useSmartFakeIP,
                            resolveStrategy: resolveStrategy
                        )
                    }
                }
            }
        }

        // === 第 1.5 层：局域网 / 私有网段默认直连保护 ===
        // 放在单 App 显式子规则之后、全局/整 App 兜底之前
        if config.networkSettings.bypassPrivateNetworks {
            rules.append([
                "ip_is_private": true,
                "outbound": "direct"
            ])
        }

        // === 第 2 层：App 级整体默认策略 ===
        for policy in config.appPolicies where policy.enabled {
            guard let appRule = buildAppMatchRule(policy.matchType) else { continue }

            switch policy.mode {
            case .followGlobal:
                // 跟随全局默认策略，无需生成独立规则
                continue
            case .direct:
                appendTargetRules(
                    baseRule: appRule,
                    target: .direct,
                    to: &rules,
                    config: config,
                    defaultTunnel: defaultTunnel,
                    useSmartFakeIP: useSmartFakeIP,
                    resolveStrategy: resolveStrategy
                )
            case .tunnel(let tunnelId):
                appendTargetRules(
                    baseRule: appRule,
                    target: .tunnel(tunnelId),
                    to: &rules,
                    config: config,
                    defaultTunnel: defaultTunnel,
                    useSmartFakeIP: useSmartFakeIP,
                    resolveStrategy: resolveStrategy
                )
            case .custom(let defaultTarget, _):
                // 自定义叠加分流 App 的未命中流量走其专属默认动作
                appendTargetRules(
                    baseRule: appRule,
                    target: defaultTarget,
                    to: &rules,
                    config: config,
                    defaultTunnel: defaultTunnel,
                    useSmartFakeIP: useSmartFakeIP,
                    resolveStrategy: resolveStrategy
                )
            }
        }

        // === 第 2.5 层：全局域名 / IP 分流规则（跨所有未单独配置的 App 与终端 CLI 进程生效） ===
        var didInsertGlobalPreResolve = false
        for globalRule in config.globalTargetRules where globalRule.enabled {
            let grouped = groupMatchers(globalRule.matchers)

            // 1) 优先编译所有域名类条件（含 geosite-cn）与显式 ip_cidr
            if let primaryCondition = buildPrimaryTargetCondition(grouped) {
                appendTargetRules(
                    baseRule: primaryCondition,
                    target: globalRule.target,
                    to: &rules,
                    config: config,
                    defaultTunnel: defaultTunnel,
                    useSmartFakeIP: useSmartFakeIP,
                    resolveStrategy: resolveStrategy
                )
            }

            // 2) 编译 IP 规则集条件（如 geoip-cn）：
            // 仅在「黑名单模式 + 默认隧道为 WireGuard」时才需要前置远程 DNS 解析；
            // 白名单模式兜底本就直连、VLESS + Reality 则直接把海外域名透传服务端解析，避免多余跨境 DNS 往返与直连超时
            if !grouped.ipRuleSets.isEmpty {
                if useSmartFakeIP
                    && config.globalMode == .blacklist
                    && defaultTunnel.protocolType == .wireguard
                    && !didInsertGlobalPreResolve {
                    rules.append([
                        "action": "resolve",
                        "server": dnsTag(for: defaultTunnel),
                        "strategy": resolveStrategy
                    ])
                    didInsertGlobalPreResolve = true
                }

                appendTargetRules(
                    baseRule: ["rule_set": grouped.ipRuleSets],
                    target: globalRule.target,
                    to: &rules,
                    config: config,
                    defaultTunnel: defaultTunnel,
                    useSmartFakeIP: useSmartFakeIP,
                    resolveStrategy: resolveStrategy
                )
            }
        }

        // === 第 3 层：全局默认兜底 ===
        let finalOutbound: String
        switch config.globalMode {
        case .whitelist:
            finalOutbound = "direct"
        case .blacklist:
            // 黑名单模式下的剩余流量全部走默认主隧道：
            // 仅 WireGuard 需要在客户端先经隧道 DNS 解析 IP；VLESS + Reality 直接透传域名交由服务端本地解析
            if useSmartFakeIP
                && defaultTunnel.protocolType == .wireguard
                && !didInsertGlobalPreResolve {
                rules.append([
                    "action": "resolve",
                    "server": dnsTag(for: defaultTunnel),
                    "strategy": resolveStrategy
                ])
            }
            finalOutbound = defaultTunnel.outboundTag
        }

        var routeDict: [String: Any] = [
            "auto_detect_interface": true,
            "default_domain_resolver": [
                "server": "dns-local",
                "strategy": resolveStrategy
            ],
            "rules": rules,
            "final": finalOutbound
        ]

        if !resolvedRuleSets.isEmpty {
            routeDict["rule_set"] = resolvedRuleSets.map { entry in
                [
                    "tag": entry.tag,
                    "type": "local",
                    "format": "binary",
                    "path": entry.path
                ]
            }
        }

        return routeDict
    }

    // MARK: - Rule Builders

    private static func buildAppMatchRule(_ matchType: AppMatchType) -> [String: Any]? {
        switch matchType {
        case .appBundlePath(let path):
            var cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            if cleaned.hasSuffix("/") {
                cleaned = String(cleaned.dropLast())
            }
            let escaped = NSRegularExpression.escapedPattern(for: cleaned)
            // 匹配整个 .app 包内所有可执行文件及子进程（含 Frameworks/Helpers）
            return ["process_path_regex": ["^\(escaped)/"]]
        case .processName(let name):
            let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return ["process_name": [cleaned]]
        case .processPathRegex(let regex):
            let cleaned = regex.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            return ["process_path_regex": [cleaned]]
        }
    }

    private struct GroupedMatchers {
        var domainSuffix: [String] = []
        var domainExact: [String] = []
        var domainKeyword: [String] = []
        var ipCIDR: [String] = []
        var domainRuleSets: [String] = []
        var ipRuleSets: [String] = []
    }

    private static func groupMatchers(_ matchers: [TargetMatcher]) -> GroupedMatchers {
        var result = GroupedMatchers()
        var seenSuffix = Set<String>()
        var seenExact = Set<String>()
        var seenKeyword = Set<String>()
        var seenIP = Set<String>()
        var seenDomainRS = Set<String>()
        var seenIPRS = Set<String>()

        for matcher in matchers {
            let value = matcher.normalizedValue
            guard !value.isEmpty else { continue }
            switch matcher.type {
            case .domainSuffix:
                if seenSuffix.insert(value).inserted { result.domainSuffix.append(value) }
            case .domainExact:
                if seenExact.insert(value).inserted { result.domainExact.append(value) }
            case .domainKeyword:
                if seenKeyword.insert(value).inserted { result.domainKeyword.append(value) }
            case .ipCIDR:
                if seenIP.insert(value).inserted { result.ipCIDR.append(value) }
            case .ruleSet:
                let isIP = BuiltInRuleSet(rawValue: value)?.isIPRuleSet ?? value.hasPrefix("geoip")
                if isIP {
                    if seenIPRS.insert(value).inserted { result.ipRuleSets.append(value) }
                } else {
                    if seenDomainRS.insert(value).inserted { result.domainRuleSets.append(value) }
                }
            }
        }
        return result
    }

    /// 构造非 IP-RuleSet 的主匹配条件；当存在多种匹配类型时使用 logical(mode: "or") 保证“命中任意一项即生效”
    private static func buildPrimaryTargetCondition(_ grouped: GroupedMatchers) -> [String: Any]? {
        var clauses: [[String: Any]] = []

        if !grouped.domainSuffix.isEmpty {
            clauses.append(["domain_suffix": grouped.domainSuffix])
        }
        if !grouped.domainExact.isEmpty {
            clauses.append(["domain": grouped.domainExact])
        }
        if !grouped.domainKeyword.isEmpty {
            clauses.append(["domain_keyword": grouped.domainKeyword])
        }
        if !grouped.domainRuleSets.isEmpty {
            clauses.append(["rule_set": grouped.domainRuleSets])
        }
        if !grouped.ipCIDR.isEmpty {
            clauses.append(["ip_cidr": grouped.ipCIDR])
        }

        if clauses.isEmpty {
            return nil
        } else if clauses.count == 1 {
            return clauses[0]
        } else {
            return [
                "type": "logical",
                "mode": "or",
                "rules": clauses
            ]
        }
    }

    private static func appendTargetRules(
        baseRule: [String: Any],
        target: RouteTarget,
        to rules: inout [[String: Any]],
        config: AppRouterConfig,
        defaultTunnel: WireGuardTunnel,
        useSmartFakeIP: Bool,
        resolveStrategy: String
    ) {
        switch target {
        case .direct:
            var outRule = baseRule
            outRule["outbound"] = "direct"
            rules.append(outRule)
        case .tunnel(let tunnelId):
            let resolved = config.resolveTunnel(for: tunnelId) ?? defaultTunnel
            // 在智能 FakeIP 模式下按协议分治：
            // - WireGuard 为三层 IP 隧道，必须先在客户端经隧道 DNS 解析未污染的真实 IP；
            // - VLESS + Reality 原生支持 FQDN 域名透传，直接把域名发给服务端本地极速解析，省掉 1-2 轮跨境 DNS 往返
            if useSmartFakeIP && resolved.protocolType == .wireguard {
                var resolveRule = baseRule
                resolveRule["action"] = "resolve"
                resolveRule["server"] = dnsTag(for: resolved)
                resolveRule["strategy"] = resolveStrategy
                rules.append(resolveRule)
            }
            var outRule = baseRule
            outRule["outbound"] = resolved.outboundTag
            rules.append(outRule)
        case .reject:
            var rejectRule = baseRule
            rejectRule["action"] = "reject"
            rules.append(rejectRule)
        }
    }

    // MARK: - Helpers

    /// 按需收集真正需要编译启动的线路：始终包含默认主线路，外加被任意启用中的 App 策略或全局规则显式指定的线路
    private static func collectReferencedActiveTunnels(
        config: AppRouterConfig,
        defaultTunnel: WireGuardTunnel
    ) -> [WireGuardTunnel] {
        var referencedIDs: Set<UUID> = [defaultTunnel.id]

        func recordTarget(_ target: RouteTarget) {
            if case .tunnel(let tid) = target,
               let resolved = config.resolveTunnel(for: tid),
               resolved.enabled {
                referencedIDs.insert(resolved.id)
            }
        }

        for policy in config.appPolicies where policy.enabled {
            switch policy.mode {
            case .followGlobal, .direct:
                break
            case .tunnel(let tid):
                recordTarget(.tunnel(tid))
            case .custom(let defaultTarget, let subRules):
                recordTarget(defaultTarget)
                for subRule in subRules where subRule.enabled {
                    recordTarget(subRule.target)
                }
            }
        }

        for globalRule in config.globalTargetRules where globalRule.enabled {
            recordTarget(globalRule.target)
        }

        return config.tunnels.filter { $0.enabled && referencedIDs.contains($0.id) }
    }

    private static func selectSafeLocalDNS(detected: String?, fallback: String) -> String {
        if let detected = detected?.trimmingCharacters(in: .whitespacesAndNewlines),
           !detected.isEmpty,
           !isPrivateOrLocalIPv4(detected),
           detected != "::1" {
            return detected
        }
        let cleanedFallback = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanedFallback.isEmpty ? "223.5.5.5" : cleanedFallback
    }

    /// 判断是否为私有/局域网/回环/链路本地 IPv4（例如 192.168.0.1），切 Wi-Fi 或热点后此类网关 DNS 会立刻失联
    public static func isPrivateOrLocalIPv4(_ host: String) -> Bool {
        let ipPart = host.split(separator: ":").first.map(String.init) ?? host
        let octets = ipPart.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        let (a, b) = (octets[0], octets[1])
        if a == 127 || a == 10 || a == 0 { return true }
        if a == 192 && b == 168 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 169 && b == 254 { return true }
        if a == 100 && (64...127).contains(b) { return true }
        return false
    }

    private static func selectTunnelDNS(from servers: [String], enableIPv6: Bool) -> String {
        let valid = servers
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !enableIPv6, let firstV4 = valid.first(where: { !$0.contains(":") }) {
            return firstV4
        }
        return valid.first ?? "1.1.1.1"
    }

    public static func isIPAddress(_ host: String) -> Bool {
        let cleaned = host.trimmingCharacters(in: .whitespacesAndNewlines)
        var addr4 = in_addr()
        if inet_pton(AF_INET, cleaned, &addr4) == 1 { return true }
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, cleaned, &addr6) == 1 { return true }
        return false
    }
}
