import Foundation

/// 统一路径与常量管理（App 与 Daemon 共用）
public enum AppPaths {
    public static let appBundleIdentifier = "com.harvey.wgapprouter"
    public static let daemonLabel = "com.harvey.wgapprouter.daemon"
    public static let daemonVersion = "1.5.2"

    /// 本地 Unix Domain Socket 路径（位于 /tmp 下，由 Daemon 创建并授权本机用户可读写）
    public static let socketPath = "/tmp/com.harvey.wgapprouter.daemon.sock"

    /// Daemon 运行时目录（存放生成的 sing-box 运行配置与运行日志）
    public static let daemonRuntimeDir = "/Library/Application Support/WGAppRouter"
    public static let daemonRuleSetsDir = "/Library/Application Support/WGAppRouter/rulesets"
    public static let daemonInstalledBinaryPath = "/Library/Application Support/WGAppRouter/wg-router-daemon"
    public static let daemonInstalledSingBoxPath = "/Library/Application Support/WGAppRouter/sing-box"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/\(daemonLabel).plist"

    /// 开发/临时模式下若没有 /Library 权限时的回退运行时目录
    public static let fallbackRuntimeDir = "/tmp/wgapprouter-runtime"

    /// 用户侧配置保存路径
    public static var userSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("WGAppRouter", isDirectory: true)
    }

    public static var userConfigFile: URL {
        userSupportDir.appendingPathComponent("config.json")
    }

    /// 自动搜索可用的 sing-box 二进制路径
    public static func discoverSingBoxBinary(preferredPath: String? = nil) -> String? {
        var candidates: [String] = []
        if let preferredPath, !preferredPath.isEmpty {
            candidates.append(preferredPath)
        }
        // 1. 当前 .app 内嵌 Resources/sing-box
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("sing-box").path {
            candidates.append(bundled)
        }
        // 2. 已安装的系统服务副本
        candidates.append(daemonInstalledSingBoxPath)
        // 3. Homebrew (Apple Silicon & Intel) 及常见路径
        candidates.append("/opt/homebrew/bin/sing-box")
        candidates.append("/usr/local/bin/sing-box")
        candidates.append("/usr/bin/sing-box")

        let fm = FileManager.default
        for path in candidates {
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    /// 定位本地规则集文件（.srs）：优先使用后台服务可更新目录，其次回退到 App 内置离线底包
    public static func discoverRuleSetFile(
        for ruleSet: BuiltInRuleSet,
        preferredDir: String? = nil
    ) -> String? {
        var candidates: [String] = []
        if let preferredDir, !preferredDir.isEmpty {
            candidates.append(
                URL(fileURLWithPath: preferredDir, isDirectory: true)
                    .appendingPathComponent(ruleSet.fileName).path
            )
        }
        // 1. 后台服务可在线更新目录
        candidates.append(
            URL(fileURLWithPath: daemonRuleSetsDir, isDirectory: true)
                .appendingPathComponent(ruleSet.fileName).path
        )
        // 2. 当前 .app 内嵌 Resources/rulesets
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("rulesets", isDirectory: true)
            .appendingPathComponent(ruleSet.fileName).path {
            candidates.append(bundled)
        }
        // 3. /Applications/WGAppRouter.app 内嵌底包（方便守护进程回退）
        candidates.append("/Applications/WGAppRouter.app/Contents/Resources/rulesets/\(ruleSet.fileName)")

        let fm = FileManager.default
        for path in candidates {
            if fm.isReadableFile(atPath: path) {
                return path
            }
        }
        return nil
    }
}
