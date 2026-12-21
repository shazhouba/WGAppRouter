import Foundation

/// 用户本地配置持久化管理
public final class ConfigStore: Sendable {
    public let configURL: URL

    public init(configURL: URL = AppPaths.userConfigFile) {
        self.configURL = configURL
    }

    public func load() -> AppRouterConfig {
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return AppRouterConfig.makeDefault()
        }
        do {
            let data = try Data(contentsOf: configURL)
            let decoder = JSONDecoder()
            var loaded = try decoder.decode(AppRouterConfig.self, from: data)
            var migrated = false
            // v1 -> v2 自动迁移：默认升级到智能 FakeIP 分流，根治整 App 走 WG 时的本地 DNS 污染
            if loaded.schemaVersion < 2 {
                loaded.schemaVersion = 2
                if loaded.networkSettings.dnsStrategy == .ruleLinkedLocalDefault {
                    loaded.networkSettings.dnsStrategy = .smartFakeIP
                }
                migrated = true
            }
            // v2 -> v3 自动迁移：macOS 默认关闭 strict_route，避免局域网路由被 IFSCOPE 阻断报 ERR_ADDRESS_UNREACHABLE
            if loaded.schemaVersion < 3 {
                loaded.schemaVersion = 3
                loaded.networkSettings.strictRoute = false
                migrated = true
            }
            if migrated {
                try? save(loaded)
            }
            return loaded
        } catch {
            return AppRouterConfig.makeDefault()
        }
    }

    public func save(_ config: AppRouterConfig) throws {
        let dir = configURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(config)
        try data.write(to: configURL, options: .atomic)
        // 配置文件内含 WireGuard 私钥，限制仅当前用户可读写 (0600)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }
}
