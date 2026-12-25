import XCTest
@testable import WGAppRouterCore

final class SingBoxConfigCompilerTests: XCTestCase {
    private var repoRuleSetsDir: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/rulesets")
            .path
    }

    private func makeSampleTunnel(
        name: String = "主线路",
        endpointHost: String = "vpn.example.com"
    ) -> WireGuardTunnel {
        WireGuardTunnel(
            name: name,
            enabled: true,
            privateKey: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
            addresses: ["10.8.0.2/32"],
            dnsServers: ["1.1.1.1"],
            mtu: 1420,
            peerPublicKey: "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=",
            preSharedKey: nil,
            endpointHost: endpointHost,
            endpointPort: 51820,
            allowedIPs: ["0.0.0.0/0", "::/0"],
            persistentKeepalive: 25
        )
    }

    /// 核心场景：Chrome 叠加按目标域名+IP分流，且私有网段子规则优先于默认局域网直连
    func testChromePerAppDomainAndIPSplitPassesSingBoxCheck() throws {
        let tunnel = makeSampleTunnel()

        let chromeSubRule1 = TargetSubRule(
            name: "AI 与代码平台走 WG",
            enabled: true,
            matchers: [
                TargetMatcher(type: .domainSuffix, value: "github.com"),
                TargetMatcher(type: .domainExact, value: "api.openai.com"),
                TargetMatcher(type: .ipCIDR, value: "10.99.0.0/16")
            ],
            target: .tunnel(tunnel.id)
        )
        let chromeSubRule2 = TargetSubRule(
            name: "公司域名直连",
            enabled: true,
            matchers: [
                TargetMatcher(type: .domainSuffix, value: "corp.local")
            ],
            target: .direct
        )

        let chromePolicy = AppPolicy(
            displayName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            matchType: .appBundlePath("/Applications/Google Chrome.app"),
            mode: .custom(defaultTarget: .direct, subRules: [chromeSubRule1, chromeSubRule2]),
            enabled: true,
            disableQUIC: true
        )

        let telegramPolicy = AppPolicy(
            displayName: "Telegram",
            bundleIdentifier: "ru.keepcoder.Telegram",
            matchType: .appBundlePath("/Applications/Telegram.app"),
            mode: .tunnel(nil),
            enabled: true
        )

        let curlPolicy = AppPolicy(
            displayName: "curl",
            matchType: .processName("curl"),
            mode: .tunnel(tunnel.id),
            enabled: true
        )

        let config = AppRouterConfig(
            tunnels: [tunnel],
            defaultTunnelId: tunnel.id,
            globalMode: .whitelist,
            appPolicies: [chromePolicy, telegramPolicy, curlPolicy],
            networkSettings: NetworkSettings(
                bypassPrivateNetworks: true,
                dnsStrategy: .ruleLinkedLocalDefault
            )
        )

        let compiledJSON = try SingBoxConfigCompiler.compile(config: config, detectedLocalDNS: "192.168.1.1")

        // 1. 验证规则优先级：Chrome 子规则必须出现在 ip_is_private 之前
        let chromeRulePos = compiledJSON.range(of: "10.99.0.0/16")?.lowerBound
        let privateRulePos = compiledJSON.range(of: "ip_is_private")?.lowerBound
        XCTAssertNotNil(chromeRulePos)
        XCTAssertNotNil(privateRulePos)
        if let cPos = chromeRulePos, let pPos = privateRulePos {
            XCTAssertLessThan(cPos, pPos, "单 App 显式子规则必须优先于默认私有网段放行规则")
        }

        // 2. 验证 DNS 规则联动：WireGuard Endpoint 域名走 dns-local，github.com 走隧道 DNS
        XCTAssertTrue(compiledJSON.contains("vpn.example.com"))
        XCTAssertTrue(compiledJSON.contains("dns-\(tunnel.outboundTag)"))

        // 验证默认开启 bypassPrivateNetworks 时，TUN 路由排除局域网 192.168.0.0/16，同时避让显式走 WG 的 10.99.0.0/16 所在段
        XCTAssertTrue(compiledJSON.contains("\"route_exclude_address\""))
        XCTAssertTrue(compiledJSON.contains("\"192.168.0.0/16\""))
        XCTAssertFalse(compiledJSON.contains("\"10.0.0.0/8\""), "当存在显式 10.x.x.x 走 WG 子规则时，不应在 TUN 层排除 10.0.0.0/8")

        // 3. 若本机装有 sing-box，执行真实 sing-box check 零错误零警告验证
        if let singBoxPath = AppPaths.discoverSingBoxBinary() {
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wgapprouter-test-\(UUID().uuidString).json")
            try compiledJSON.write(to: tmpURL, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: tmpURL) }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: singBoxPath)
            proc.arguments = ["check", "-c", tmpURL.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()

            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(proc.terminationStatus, 0, "sing-box check 失败: \(output)")
            XCTAssertFalse(output.contains("WARN"), "sing-box check 不应存在废弃警告: \(output)")
        }
    }

    /// 验证预留的多线路扩展编译完全可用
    func testMultiTunnelExpansionPassesSingBoxCheck() throws {
        let tunnelA = makeSampleTunnel(name: "美国线路", endpointHost: "1.2.3.4")
        let tunnelB = makeSampleTunnel(name: "公司内网", endpointHost: "5.6.7.8")

        let chromePolicy = AppPolicy(
            displayName: "Google Chrome",
            matchType: .appBundlePath("/Applications/Google Chrome.app"),
            mode: .custom(
                defaultTarget: .direct,
                subRules: [
                    TargetSubRule(
                        name: "出海走美国",
                        matchers: [TargetMatcher(type: .domainSuffix, value: "google.com")],
                        target: .tunnel(tunnelA.id)
                    ),
                    TargetSubRule(
                        name: "内网走公司",
                        matchers: [TargetMatcher(type: .ipCIDR, value: "10.200.0.0/16")],
                        target: .tunnel(tunnelB.id)
                    )
                ]
            )
        )

        let config = AppRouterConfig(
            tunnels: [tunnelA, tunnelB],
            defaultTunnelId: tunnelA.id,
            globalMode: .whitelist,
            appPolicies: [chromePolicy]
        )

        let compiledJSON = try SingBoxConfigCompiler.compile(config: config, detectedLocalDNS: "223.5.5.5")
        XCTAssertTrue(compiledJSON.contains(tunnelA.outboundTag))
        XCTAssertTrue(compiledJSON.contains(tunnelB.outboundTag))
        // 验证防环路规则精确限定在 UDP + Endpoint 端口，不会误伤同服务器 TCP 业务端口
        XCTAssertTrue(compiledJSON.contains("\"network\" : \"udp\""))
        XCTAssertTrue(compiledJSON.contains("\"port\" : 51820"))

        if let singBoxPath = AppPaths.discoverSingBoxBinary() {
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wgapprouter-multi-\(UUID().uuidString).json")
            try compiledJSON.write(to: tmpURL, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: tmpURL) }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: singBoxPath)
            proc.arguments = ["check", "-c", tmpURL.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()

            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(proc.terminationStatus, 0, "多线路 sing-box check 失败: \(output)")
        }
    }

    /// 核心回归测试：智能 FakeIP 模式下，ChatGPT.app 整应用走 WG + Chrome 叠加分流 + 黑名单模式零警告校验
    func testSmartFakeIPResolvesPerAppThroughTunnelDNS() throws {
        let tunnel = makeSampleTunnel(name: "主线路", endpointHost: "vpn.example.com")

        let chatGPTPolicy = AppPolicy(
            displayName: "ChatGPT",
            bundleIdentifier: "com.openai.chat",
            matchType: .appBundlePath("/Applications/ChatGPT.app"),
            mode: .tunnel(nil),
            enabled: true
        )

        let chromePolicy = AppPolicy(
            displayName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            matchType: .appBundlePath("/Applications/Google Chrome.app"),
            mode: .custom(
                defaultTarget: .direct,
                subRules: [
                    TargetSubRule(
                        name: "AI 网站走 WG",
                        matchers: [
                            TargetMatcher(type: .domainSuffix, value: "chatgpt.com"),
                            TargetMatcher(type: .domainSuffix, value: "openai.com")
                        ],
                        target: .tunnel(nil)
                    )
                ]
            ),
            enabled: true
        )

        for mode in [GlobalSplitMode.whitelist, GlobalSplitMode.blacklist] {
            let config = AppRouterConfig(
                tunnels: [tunnel],
                defaultTunnelId: tunnel.id,
                globalMode: mode,
                appPolicies: [chatGPTPolicy, chromePolicy],
                networkSettings: NetworkSettings(
                    bypassPrivateNetworks: true,
                    enableIPv6: false,
                    dnsStrategy: .smartFakeIP
                )
            )

            let compiledJSON = try SingBoxConfigCompiler.compile(config: config, detectedLocalDNS: "192.168.1.1")
            XCTAssertTrue(compiledJSON.contains("\"type\" : \"fakeip\""))
            XCTAssertTrue(compiledJSON.contains("\"action\" : \"resolve\""))
            XCTAssertTrue(compiledJSON.contains("\"server\" : \"dns-\(tunnel.outboundTag)\""))
            XCTAssertTrue(compiledJSON.contains("\"store_fakeip\" : true"))
            XCTAssertTrue(compiledJSON.contains("\"strict_route\" : false"))
            XCTAssertTrue(compiledJSON.contains("\"192.168.0.0/16\""))
            XCTAssertTrue(compiledJSON.contains("\"10.0.0.0/8\""))
            XCTAssertFalse(compiledJSON.contains("\"172.16.0.0/12\""), "不应整体排除 172.16.0.0/12 以免误伤 172.19.0.2 TUN DNS")

            if let singBoxPath = AppPaths.discoverSingBoxBinary() {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("wgapprouter-fakeip-\(mode.rawValue)-\(UUID().uuidString).json")
                try compiledJSON.write(to: tmpURL, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: tmpURL) }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: singBoxPath)
                proc.arguments = ["check", "-c", tmpURL.path]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                try proc.run()
                proc.waitUntilExit()

                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                XCTAssertEqual(proc.terminationStatus, 0, "FakeIP(\(mode.rawValue)) sing-box check 失败: \(output)")
                XCTAssertFalse(output.contains("WARN"), "FakeIP(\(mode.rawValue)) 不应出现废弃警告: \(output)")
            }
        }
    }

    /// 验证 Chrome 叠加中国大陆全量直连（geosite-cn + geoip-cn）在 smartFakeIP 下的 6 步规则顺序与真实 sing-box check 校验
    func testChromeChinaFullDirectRuleSetPassesSingBoxCheck() throws {
        let tunnel = makeSampleTunnel(name: "主线路", endpointHost: "203.0.113.1")
        let cnDirectRule = TargetSubRule(
            name: "中国大陆全量直连",
            enabled: true,
            matchers: [
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
            ],
            target: .direct
        )

        let chromePolicy = AppPolicy(
            displayName: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            matchType: .appBundlePath("/Applications/Google Chrome.app"),
            mode: .custom(defaultTarget: .tunnel(tunnel.id), subRules: [cnDirectRule]),
            enabled: true
        )

        let config = AppRouterConfig(
            tunnels: [tunnel],
            defaultTunnelId: tunnel.id,
            globalMode: .whitelist,
            appPolicies: [chromePolicy],
            networkSettings: NetworkSettings(dnsStrategy: .smartFakeIP)
        )

        let rulesetsDir = repoRuleSetsDir
        let compiledJSON = try SingBoxConfigCompiler.compile(
            config: config,
            detectedLocalDNS: "192.168.0.1",
            ruleSetDir: rulesetsDir
        )

        // 验证 rule_set 挂载以及 geosite-cn -> resolve -> geoip-cn 的正确顺序
        XCTAssertTrue(compiledJSON.contains("\"format\" : \"binary\""))
        XCTAssertTrue(compiledJSON.contains("geosite-cn.srs"))
        XCTAssertTrue(compiledJSON.contains("geoip-cn.srs"))

        let geositeRoutePos = compiledJSON.range(of: "\"geosite-cn\"", options: .backwards)?.lowerBound
        let geoipRoutePos = compiledJSON.range(of: "\"geoip-cn\"", options: .backwards)?.lowerBound
        XCTAssertNotNil(geositeRoutePos)
        XCTAssertNotNil(geoipRoutePos)
        if let gsPos = geositeRoutePos, let giPos = geoipRoutePos {
            XCTAssertLessThan(gsPos, giPos, "geosite-cn 域名直连规则必须排在 geoip-cn IP 规则之前")
        }

        if let singBoxPath = AppPaths.discoverSingBoxBinary() {
            let tmpURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wgapprouter-ruleset-\(UUID().uuidString).json")
            try compiledJSON.write(to: tmpURL, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: tmpURL) }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: singBoxPath)
            proc.arguments = ["check", "-c", tmpURL.path]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            try proc.run()
            proc.waitUntilExit()

            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(proc.terminationStatus, 0, "规则集 sing-box check 失败: \(output)")
            XCTAssertFalse(output.contains("WARN"), "规则集 sing-box check 不应存在警告: \(output)")
        }
    }

    /// 验证纯 VLESS + Reality 与 WireGuard + Reality 同服务器双协议共存编译并通过真实 sing-box check
    func testVLESSRealityAndDualProtocolCoexistencePassesSingBoxCheck() throws {
        let wgTunnel = makeSampleTunnel(name: "WireGuard 备用", endpointHost: "203.0.113.1")
        let realityTunnel = WireGuardTunnel.makeVLESSReality(
            name: "Reality 主线路",
            serverHost: "203.0.113.1",
            serverPort: 443,
            reality: VLESSRealityConfig(
                uuid: "11111111-2222-4333-8444-555555555555",
                flow: "xtls-rprx-vision",
                sni: "www.apple.com",
                publicKey: "TkPHtLX8BKW1BqgnQEi6DsMuNArjO1xOCmK_e0Oo3xs",
                shortId: "a1b2c3d4",
                fingerprint: "chrome",
                packetEncoding: "xudp"
            )
        )

        let belayPolicy = AppPolicy(
            displayName: "Belay",
            matchType: .appBundlePath("/Applications/Belay.app"),
            mode: .tunnel(nil),
            enabled: true
        )
        let chromePolicy = AppPolicy(
            displayName: "Google Chrome",
            matchType: .appBundlePath("/Applications/Google Chrome.app"),
            mode: .custom(
                defaultTarget: .tunnel(nil),
                subRules: [
                    TargetSubRule(
                        name: "中国大陆全量直连",
                        matchers: [
                            TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
                            TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
                        ],
                        target: .direct
                    )
                ]
            ),
            enabled: true
        )

        let rulesetsDir = repoRuleSetsDir

        // 场景 A：纯 VLESS + Reality（不含 WireGuard endpoints）
        let pureRealityConfig = AppRouterConfig(
            tunnels: [realityTunnel],
            defaultTunnelId: realityTunnel.id,
            globalMode: .whitelist,
            appPolicies: [belayPolicy, chromePolicy],
            networkSettings: NetworkSettings(bypassPrivateNetworks: true, dnsStrategy: .smartFakeIP)
        )
        let pureJSON = try SingBoxConfigCompiler.compile(
            config: pureRealityConfig,
            detectedLocalDNS: "192.168.0.1",
            ruleSetDir: rulesetsDir
        )
        XCTAssertFalse(pureJSON.contains("\"endpoints\""), "无 WireGuard 线路时不应生成空 endpoints 字段")
        XCTAssertTrue(pureJSON.contains("\"type\" : \"vless\""))
        XCTAssertTrue(pureJSON.contains("\"flow\" : \"xtls-rprx-vision\""))
        XCTAssertTrue(pureJSON.contains("\"packet_encoding\" : \"xudp\""))
        XCTAssertTrue(pureJSON.contains("\"network\" : \"tcp\""))
        XCTAssertTrue(pureJSON.contains("\"port\" : 443"))
        XCTAssertTrue(pureJSON.contains("\"detour\" : \"\(realityTunnel.outboundTag)\""))

        // 场景 B：同一服务器 203.0.113.1 上 WireGuard (UDP/51820) + VLESS Reality (TCP/443) 同时被策略引用，真正双协议共存
        let corpWGPolicy = AppPolicy(
            displayName: "CorpSSH",
            matchType: .processName("ssh"),
            mode: .tunnel(wgTunnel.id),
            enabled: true
        )
        let hybridConfig = AppRouterConfig(
            tunnels: [wgTunnel, realityTunnel],
            defaultTunnelId: realityTunnel.id,
            globalMode: .whitelist,
            appPolicies: [belayPolicy, chromePolicy, corpWGPolicy],
            networkSettings: NetworkSettings(bypassPrivateNetworks: true, dnsStrategy: .smartFakeIP)
        )
        let hybridJSON = try SingBoxConfigCompiler.compile(
            config: hybridConfig,
            detectedLocalDNS: "192.168.0.1",
            ruleSetDir: rulesetsDir
        )
        XCTAssertTrue(hybridJSON.contains("\"endpoints\""))
        XCTAssertTrue(hybridJSON.contains("\"type\" : \"wireguard\""))
        XCTAssertTrue(hybridJSON.contains("\"type\" : \"vless\""))
        XCTAssertTrue(hybridJSON.contains("\"network\" : \"udp\""))
        XCTAssertTrue(hybridJSON.contains("\"port\" : 51820"))
        XCTAssertTrue(hybridJSON.contains("\"network\" : \"tcp\""))
        XCTAssertTrue(hybridJSON.contains("\"port\" : 443"))

        // 场景 C (v1.5.2)：双线路均 enabled=true，但没有任何规则引用备用 WG 时，按需编译省略闲置 WG（零后台保活）；
        // 切换 defaultTunnelId 到 WG 后立即编入 WG 并省略闲置 VLESS
        let idleWGConfig = AppRouterConfig(
            tunnels: [wgTunnel, realityTunnel],
            defaultTunnelId: realityTunnel.id,
            globalMode: .whitelist,
            appPolicies: [belayPolicy, chromePolicy],
            networkSettings: NetworkSettings(bypassPrivateNetworks: true, dnsStrategy: .smartFakeIP)
        )
        let idleWGJSON = try SingBoxConfigCompiler.compile(
            config: idleWGConfig,
            detectedLocalDNS: "192.168.0.1",
            ruleSetDir: rulesetsDir
        )
        XCTAssertFalse(idleWGJSON.contains("\"endpoints\""), "未被引用的闲置备用 WireGuard 不应编译启动")
        XCTAssertTrue(idleWGJSON.contains("\"type\" : \"vless\""))

        var switchedToWGConfig = idleWGConfig
        switchedToWGConfig.defaultTunnelId = wgTunnel.id
        let switchedWGJSON = try SingBoxConfigCompiler.compile(
            config: switchedToWGConfig,
            detectedLocalDNS: "192.168.0.1",
            ruleSetDir: rulesetsDir
        )
        XCTAssertTrue(switchedWGJSON.contains("\"endpoints\""), "切回 WireGuard 为默认主线路后应立即编入 endpoints")
        XCTAssertTrue(switchedWGJSON.contains("\"type\" : \"wireguard\""))
        XCTAssertFalse(switchedWGJSON.contains("\"type\" : \"vless\""), "闲置未被引用的 VLESS 线路应按需省略")

        if let singBoxPath = AppPaths.discoverSingBoxBinary() {
            for (label, json) in [
                ("pure-reality", pureJSON),
                ("hybrid-wg-reality", hybridJSON),
                ("idle-wg-omitted", idleWGJSON),
                ("switched-to-wg", switchedWGJSON)
            ] {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("wgapprouter-\(label)-\(UUID().uuidString).json")
                try json.write(to: tmpURL, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: tmpURL) }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: singBoxPath)
                proc.arguments = ["check", "-c", tmpURL.path]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                try proc.run()
                proc.waitUntilExit()

                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                XCTAssertEqual(proc.terminationStatus, 0, "\(label) sing-box check 失败: \(output)")
                XCTAssertFalse(output.contains("WARN"), "\(label) sing-box check 不应存在警告: \(output)")
            }
        }
    }

    /// 验证一键生成的 Reality 服务端 config.json 与客户端分享链接全部合法且通过真实 sing-box check
    func testRealityDeploymentGeneratorProducesValidServerAndClientBundle() throws {
        guard let singBoxPath = AppPaths.discoverSingBoxBinary() else {
            return
        }

        let request = RealityDeploymentRequest(
            tunnelName: "Ubuntu Reality",
            serverHost: "203.0.113.1",
            serverPort: 443,
            sni: "www.apple.com",
            fingerprint: "chrome"
        )
        let bundle = try RealityDeploymentGenerator.generateBundle(request: request, singBoxPath: singBoxPath)

        XCTAssertFalse(bundle.keypair.privateKey.isEmpty)
        XCTAssertFalse(bundle.keypair.publicKey.isEmpty)
        XCTAssertEqual(bundle.shortId.count, 8)
        XCTAssertTrue(bundle.clientTunnel.validationErrors.isEmpty)
        XCTAssertTrue(bundle.ubuntuInstallScript.contains("ss -tlnp"))
        XCTAssertTrue(bundle.ubuntuInstallScript.contains("sing-box check"))

        // 回解析客户端链接验证一致性
        let reparsed = try VLESSLinkParser.parse(bundle.clientShareLink)
        XCTAssertEqual(reparsed.endpointHost, "203.0.113.1")
        XCTAssertEqual(reparsed.endpointPort, 443)
        XCTAssertEqual(reparsed.vlessReality?.publicKey, bundle.keypair.publicKey)
        XCTAssertEqual(reparsed.vlessReality?.shortId, bundle.shortId)

        // 对服务端 config.json 运行真实 sing-box check 零错误零警告校验
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wgapprouter-server-reality-\(UUID().uuidString).json")
        try bundle.serverConfigJSON.write(to: tmpURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: singBoxPath)
        proc.arguments = ["check", "-c", tmpURL.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()

        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(proc.terminationStatus, 0, "生成的服务端 config.json 未通过 sing-box check: \(output)")
        XCTAssertFalse(output.contains("WARN"), "生成的服务端 config.json 不应存在警告: \(output)")
    }

    /// 验证全局域名 / IP 规则（第 2.5 层）、动态日志级别（默认 warn）与真实 sing-box check 零警告校验
    func testGlobalDomainRulesAndLogLevelPassSingBoxCheck() throws {
        let realityTunnel = WireGuardTunnel.makeVLESSReality(
            name: "Reality 主线路",
            serverHost: "203.0.113.1",
            serverPort: 8443,
            reality: VLESSRealityConfig(
                uuid: "11111111-2222-4333-8444-555555555555",
                flow: "xtls-rprx-vision",
                sni: "www.apple.com",
                publicKey: "TkPHtLX8BKW1BqgnQEi6DsMuNArjO1xOCmK_e0Oo3xs",
                shortId: "a1b2c3d4",
                fingerprint: "chrome",
                packetEncoding: "xudp"
            )
        )

        let yealinkPolicy = AppPolicy(
            displayName: "亿联会议",
            matchType: .appBundlePath("/Applications/Yealink Meeting.app"),
            mode: .direct,
            enabled: true
        )

        let globalAIRule = TargetSubRule(
            name: "AI 与开发者常用 API（全局走隧道）",
            enabled: true,
            matchers: [
                TargetMatcher(type: .domainSuffix, value: "googleapis.com"),
                TargetMatcher(type: .domainExact, value: "generativelanguage.googleapis.com"),
                TargetMatcher(type: .ipCIDR, value: "172.217.0.0/16")
            ],
            target: .tunnel(nil)
        )

        let globalCNRule = TargetSubRule(
            name: "全局大陆直连",
            enabled: true,
            matchers: [
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
            ],
            target: .direct
        )

        let rulesetsDir = repoRuleSetsDir

        for (strategy, logLevel) in [(DNSStrategy.smartFakeIP, SingBoxLogLevel.warn), (DNSStrategy.ruleLinkedLocalDefault, SingBoxLogLevel.info)] {
            let config = AppRouterConfig(
                tunnels: [realityTunnel],
                defaultTunnelId: realityTunnel.id,
                globalMode: .whitelist,
                appPolicies: [yealinkPolicy],
                globalTargetRules: [globalAIRule, globalCNRule],
                networkSettings: NetworkSettings(
                    bypassPrivateNetworks: true,
                    dnsStrategy: strategy,
                    singBoxLogLevel: logLevel
                )
            )

            let compiledJSON = try SingBoxConfigCompiler.compile(
                config: config,
                detectedLocalDNS: "192.168.0.1",
                ruleSetDir: rulesetsDir
            )

            XCTAssertTrue(compiledJSON.contains("\"level\" : \"\(logLevel.rawValue)\""))
            XCTAssertTrue(compiledJSON.contains("generativelanguage.googleapis.com"))
            XCTAssertTrue(compiledJSON.contains("geosite-cn.srs"))
            XCTAssertTrue(compiledJSON.contains("geoip-cn.srs"))

            // 验证优先级：单 App 规则（Yealink Meeting）必须排在全局域名规则（generativelanguage）之前
            let appPos = compiledJSON.range(of: "Yealink Meeting")?.lowerBound
            let globalPos = compiledJSON.range(of: "generativelanguage.googleapis.com", options: .backwards)?.lowerBound
            XCTAssertNotNil(appPos)
            XCTAssertNotNil(globalPos)
            if let aPos = appPos, let gPos = globalPos {
                XCTAssertLessThan(aPos, gPos, "单 App 显式策略必须优先于全局域名规则")
            }

            if let singBoxPath = AppPaths.discoverSingBoxBinary() {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("wgapprouter-global-rules-\(strategy.rawValue)-\(UUID().uuidString).json")
                try compiledJSON.write(to: tmpURL, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: tmpURL) }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: singBoxPath)
                proc.arguments = ["check", "-c", tmpURL.path]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                try proc.run()
                proc.waitUntilExit()

                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                XCTAssertEqual(proc.terminationStatus, 0, "全局域名规则(\(strategy.rawValue)) sing-box check 失败: \(output)")
                XCTAssertFalse(output.contains("WARN"), "全局域名规则(\(strategy.rawValue)) 不应存在警告: \(output)")
            }
        }
    }

    /// 回归测试 v1.5.1：
    /// 1) 过滤私网网关 DNS（192.168.0.1），改用稳定公网 fallbackLocalDNS，防止切网后 DNS 锁死超时；
    /// 2) 私有网段反向 PTR 查询秒回 NXDOMAIN；
    /// 3) VLESS + Reality 在 smartFakeIP 下直接透传域名给服务端解析（不插客户端 action: resolve），WireGuard 仍保留客户端 resolve
    func testV151DNSAntiLockoutAndVLESSDirectDomainPassthrough() throws {
        let realityTunnel = WireGuardTunnel.makeVLESSReality(
            name: "Reality 主线路",
            serverHost: "203.0.113.1",
            serverPort: 8443,
            reality: VLESSRealityConfig(
                uuid: "11111111-2222-4333-8444-555555555555",
                flow: "xtls-rprx-vision",
                sni: "www.apple.com",
                publicKey: "TkPHtLX8BKW1BqgnQEi6DsMuNArjO1xOCmK_e0Oo3xs",
                shortId: "a1b2c3d4",
                fingerprint: "chrome",
                packetEncoding: "xudp"
            )
        )
        let wgTunnel = makeSampleTunnel(name: "WireGuard 备用", endpointHost: "203.0.113.1")

        let chromePolicy = AppPolicy(
            displayName: "Google Chrome",
            matchType: .appBundlePath("/Applications/Google Chrome.app"),
            mode: .custom(
                defaultTarget: .tunnel(nil),
                subRules: [
                    TargetSubRule(
                        name: "中国大陆全量直连",
                        matchers: [
                            TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
                            TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
                        ],
                        target: .direct
                    )
                ]
            ),
            enabled: true
        )
        let aiPolicy = AppPolicy(
            displayName: "Antigravity",
            matchType: .appBundlePath("/Applications/Antigravity.app"),
            mode: .tunnel(nil),
            enabled: true
        )
        let globalCNRule = TargetSubRule(
            name: "全局大陆直连",
            enabled: true,
            matchers: [
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geositeCN.rawValue),
                TargetMatcher(type: .ruleSet, value: BuiltInRuleSet.geoipCN.rawValue)
            ],
            target: .direct
        )

        let rulesetsDir = repoRuleSetsDir

        // A. VLESS + Reality 在白名单与黑名单下均不应生成客户端 action: resolve，且自动忽略私网网关 192.168.0.1
        for mode in [GlobalSplitMode.whitelist, GlobalSplitMode.blacklist] {
            let cfg = AppRouterConfig(
                tunnels: [realityTunnel],
                defaultTunnelId: realityTunnel.id,
                globalMode: mode,
                appPolicies: [aiPolicy, chromePolicy],
                globalTargetRules: [globalCNRule],
                networkSettings: NetworkSettings(
                    bypassPrivateNetworks: true,
                    dnsStrategy: .smartFakeIP,
                    fallbackLocalDNS: "223.5.5.5"
                )
            )
            let json = try SingBoxConfigCompiler.compile(
                config: cfg,
                detectedLocalDNS: "192.168.0.1",
                ruleSetDir: rulesetsDir
            )
            XCTAssertTrue(json.contains("\"server\" : \"223.5.5.5\""), "私网网关 DNS 192.168.0.1 必须回落到稳定公网 DNS 223.5.5.5")
            XCTAssertFalse(json.contains("\"server\" : \"192.168.0.1\""), "不应将局域网网关 IP 写死为 dns-local")
            XCTAssertTrue(json.contains("\"168.192.in-addr.arpa\""), "应快速拦截私有段反向 PTR 查询")
            XCTAssertTrue(json.contains("\"rcode\" : \"NXDOMAIN\""))
            XCTAssertFalse(json.contains("\"action\" : \"resolve\""), "VLESS Reality(\(mode.rawValue)) 应直接透传域名给服务端解析，不应插客户端跨境 resolve")

            if let singBoxPath = AppPaths.discoverSingBoxBinary() {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("wgapprouter-v151-\(mode.rawValue)-\(UUID().uuidString).json")
                try json.write(to: tmpURL, atomically: true, encoding: .utf8)
                defer { try? FileManager.default.removeItem(at: tmpURL) }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: singBoxPath)
                proc.arguments = ["check", "-c", tmpURL.path]
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                try proc.run()
                proc.waitUntilExit()

                let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                XCTAssertEqual(proc.terminationStatus, 0, "v1.5.1 VLESS(\(mode.rawValue)) sing-box check 失败: \(output)")
                XCTAssertFalse(output.contains("WARN"), "v1.5.1 VLESS(\(mode.rawValue)) 不应存在警告: \(output)")
            }
        }

        // B. 探测到合法公网 DNS（119.29.29.29）时应正常采纳；WireGuard 隧道在白名单模式下全局 geoip-cn 不插全局 resolve，但 WireGuard 出站本身保留 resolve
        let wgCfg = AppRouterConfig(
            tunnels: [wgTunnel],
            defaultTunnelId: wgTunnel.id,
            globalMode: .whitelist,
            appPolicies: [aiPolicy],
            globalTargetRules: [globalCNRule],
            networkSettings: NetworkSettings(dnsStrategy: .smartFakeIP, fallbackLocalDNS: "223.5.5.5")
        )
        let wgJSON = try SingBoxConfigCompiler.compile(
            config: wgCfg,
            detectedLocalDNS: "119.29.29.29",
            ruleSetDir: rulesetsDir
        )
        XCTAssertTrue(wgJSON.contains("\"server\" : \"119.29.29.29\""), "探测到合法公网 DNS 时应正常使用")
        XCTAssertTrue(wgJSON.contains("\"action\" : \"resolve\""), "WireGuard 线路仍需保留客户端经隧道 DNS resolve 防污染")
    }
}
