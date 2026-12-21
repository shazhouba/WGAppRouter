import XCTest
@testable import WGAppRouterCore

final class WireGuardConfigParserTests: XCTestCase {
    func testParseStandardWireGuardConfig() throws {
        let conf = """
        # 标准 WireGuard 客户端配置
        [Interface]
        PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
        Address = 10.8.0.2/24, fd86:ea04:1115::2/64
        DNS = 1.1.1.1, 8.8.8.8
        MTU = 1380

        [Peer]
        PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
        PresharedKey = CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=
        Endpoint = vpn.example.com:51820
        AllowedIPs = 0.0.0.0/0, ::/0
        PersistentKeepalive = 25
        """

        let tunnel = try WireGuardConfigParser.parse(conf, defaultName: "香港节点")
        XCTAssertEqual(tunnel.name, "香港节点")
        XCTAssertEqual(tunnel.privateKey, "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")
        XCTAssertEqual(tunnel.addresses, ["10.8.0.2/24", "fd86:ea04:1115::2/64"])
        XCTAssertEqual(tunnel.dnsServers, ["1.1.1.1", "8.8.8.8"])
        XCTAssertEqual(tunnel.mtu, 1380)
        XCTAssertEqual(tunnel.peerPublicKey, "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=")
        XCTAssertEqual(tunnel.preSharedKey, "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=")
        XCTAssertEqual(tunnel.endpointHost, "vpn.example.com")
        XCTAssertEqual(tunnel.endpointPort, 51820)
        XCTAssertEqual(tunnel.allowedIPs, ["0.0.0.0/0", "::/0"])
        XCTAssertEqual(tunnel.persistentKeepalive, 25)
        XCTAssertTrue(tunnel.validationErrors.isEmpty)
    }

    func testParseIPv6EndpointAndRoundTripExport() throws {
        let conf = """
        [Interface]
        PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
        Address = 10.0.0.5

        [Peer]
        PublicKey = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
        Endpoint = [2001:db8::1]:51820
        """

        let parsed = try WireGuardConfigParser.parse(conf, defaultName: "IPv6测试")
        XCTAssertEqual(parsed.addresses, ["10.0.0.5/32"])
        XCTAssertEqual(parsed.endpointHost, "2001:db8::1")
        XCTAssertEqual(parsed.endpointPort, 51820)
        XCTAssertEqual(parsed.endpointDisplay, "[2001:db8::1]:51820")

        let exported = WireGuardConfigParser.export(parsed)
        let reparsed = try WireGuardConfigParser.parse(exported, defaultName: "IPv6测试")
        XCTAssertEqual(reparsed.endpointHost, parsed.endpointHost)
        XCTAssertEqual(reparsed.endpointPort, parsed.endpointPort)
        XCTAssertEqual(reparsed.privateKey, parsed.privateKey)
    }

    func testAutoDetectTargetMatchers() {
        let suffix = TargetMatcher.autoDetect(from: "*.github.com")
        XCTAssertEqual(suffix?.type, .domainSuffix)
        XCTAssertEqual(suffix?.normalizedValue, "github.com")

        let url = TargetMatcher.autoDetect(from: "https://api.openai.com/v1/chat")
        XCTAssertEqual(url?.type, .domainSuffix)
        XCTAssertEqual(url?.normalizedValue, "api.openai.com")

        let singleIP = TargetMatcher.autoDetect(from: "10.20.30.40")
        XCTAssertEqual(singleIP?.type, .ipCIDR)
        XCTAssertEqual(singleIP?.normalizedValue, "10.20.30.40/32")

        let cidr = TargetMatcher.autoDetect(from: "IP-CIDR,192.168.50.0/24,no-resolve")
        XCTAssertEqual(cidr?.type, .ipCIDR)
        XCTAssertEqual(cidr?.normalizedValue, "192.168.50.0/24")

        let exact = TargetMatcher.autoDetect(from: "DOMAIN,console.aws.amazon.com")
        XCTAssertEqual(exact?.type, .domainExact)
        XCTAssertEqual(exact?.normalizedValue, "console.aws.amazon.com")

        let rs1 = TargetMatcher.autoDetect(from: "geosite:cn")
        XCTAssertEqual(rs1?.type, .ruleSet)
        XCTAssertEqual(rs1?.normalizedValue, "geosite-cn")

        let rs2 = TargetMatcher.autoDetect(from: "RULE-SET,geoip-cn")
        XCTAssertEqual(rs2?.type, .ruleSet)
        XCTAssertEqual(rs2?.normalizedValue, "geoip-cn")
    }

    func testVLESSRealityLinkParseAndExportRoundTrip() throws {
        let link = "vless://11111111-2222-4333-8444-555555555555@203.0.113.1:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=www.apple.com&fp=chrome&pbk=TkPHtLX8BKW1BqgnQEi6DsMuNArjO1xOCmK_e0Oo3xs&sid=a1b2c3d4&type=tcp&packetEncoding=xudp#Reality%20%E4%B8%BB%E7%BA%BF%E8%B7%AF"

        XCTAssertTrue(VLESSLinkParser.looksLikeVLESSLink(link))
        let tunnel = try VLESSLinkParser.parse(link)
        XCTAssertEqual(tunnel.protocolType, .vlessReality)
        XCTAssertEqual(tunnel.name, "Reality 主线路")
        XCTAssertEqual(tunnel.endpointHost, "203.0.113.1")
        XCTAssertEqual(tunnel.endpointPort, 443)
        XCTAssertTrue(tunnel.outboundTag.hasPrefix("vless-"))
        XCTAssertTrue(tunnel.validationErrors.isEmpty)

        let reality = try XCTUnwrap(tunnel.vlessReality)
        XCTAssertEqual(reality.uuid, "11111111-2222-4333-8444-555555555555")
        XCTAssertEqual(reality.flow, "xtls-rprx-vision")
        XCTAssertEqual(reality.sni, "www.apple.com")
        XCTAssertEqual(reality.fingerprint, "chrome")
        XCTAssertEqual(reality.publicKey, "TkPHtLX8BKW1BqgnQEi6DsMuNArjO1xOCmK_e0Oo3xs")
        XCTAssertEqual(reality.shortId, "a1b2c3d4")
        XCTAssertEqual(reality.packetEncoding, "xudp")

        let exported = try XCTUnwrap(VLESSLinkParser.export(tunnel))
        let reparsed = try VLESSLinkParser.parse(exported)
        XCTAssertEqual(reparsed.name, tunnel.name)
        XCTAssertEqual(reparsed.endpointHost, tunnel.endpointHost)
        XCTAssertEqual(reparsed.endpointPort, tunnel.endpointPort)
        XCTAssertEqual(reparsed.vlessReality, tunnel.vlessReality)
    }

    func testLegacyWireGuardJSONDecodesWithoutProtocolType() throws {
        // 模拟 v1.3.1 旧版 config.json 中的 WireGuardTunnel（不含 protocolType 与 vlessReality 字段）
        let legacyJSON = """
        {
          "id": "11111111-2222-3333-4444-555555555555",
          "name": "旧版线路",
          "enabled": true,
          "privateKey": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
          "addresses": ["10.8.0.2/32"],
          "dnsServers": ["1.1.1.1"],
          "mtu": 1420,
          "peerPublicKey": "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=",
          "endpointHost": "203.0.113.1",
          "endpointPort": 51820,
          "allowedIPs": ["0.0.0.0/0", "::/0"],
          "persistentKeepalive": 25
        }
        """
        let data = try XCTUnwrap(legacyJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(WireGuardTunnel.self, from: data)
        XCTAssertEqual(decoded.protocolType, .wireguard)
        XCTAssertNil(decoded.vlessReality)
        XCTAssertEqual(decoded.name, "旧版线路")
        XCTAssertTrue(decoded.outboundTag.hasPrefix("wg-"))
        XCTAssertTrue(decoded.validationErrors.isEmpty)
    }

    func testLegacyAppRouterConfigDecodesWithoutGlobalRulesOrLogLevel() throws {
        // 模拟 v1.4.0 旧版 config.json（不含 globalTargetRules 与 singBoxLogLevel）
        let legacyConfigJSON = """
        {
          "schemaVersion": 3,
          "tunnels": [],
          "globalMode": "whitelist",
          "appPolicies": [],
          "networkSettings": {
            "bypassPrivateNetworks": true,
            "tunAddressIPv4": "172.19.0.1/30",
            "enableIPv6": false,
            "dnsStrategy": "smartFakeIP",
            "fallbackLocalDNS": "223.5.5.5",
            "clashAPIPort": 19090,
            "clashAPISecret": "secret123",
            "strictRoute": false,
            "autoUpdateRuleSetsWeekly": true
          }
        }
        """
        let data = try XCTUnwrap(legacyConfigJSON.data(using: .utf8))
        let decoded = try JSONDecoder().decode(AppRouterConfig.self, from: data)
        XCTAssertTrue(decoded.globalTargetRules.isEmpty)
        XCTAssertEqual(decoded.networkSettings.singBoxLogLevel, .warn)
    }
}
