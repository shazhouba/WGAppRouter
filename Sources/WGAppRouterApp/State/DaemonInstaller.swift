import Foundation
import WGAppRouterCore

/// 后台 LaunchDaemon 服务安装与卸载工具（调用 macOS 原生管理员权限弹窗）
enum DaemonInstaller {
    enum InstallerError: LocalizedError {
        case missingDaemonBinary(String)
        case missingSingBoxBinary
        case userCancelled
        case executionFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingDaemonBinary(let detail):
                return "未找到 wg-router-daemon 可执行文件：\(detail)"
            case .missingSingBoxBinary:
                return "未找到 sing-box 可执行文件，请先确认已安装 sing-box（brew install sing-box）"
            case .userCancelled:
                return "已取消管理员授权"
            case .executionFailed(let detail):
                return "执行系统服务操作失败：\(detail)"
            }
        }
    }

    static var isLaunchDaemonInstalled: Bool {
        FileManager.default.fileExists(atPath: AppPaths.launchDaemonPlistPath)
            && FileManager.default.isExecutableFile(atPath: AppPaths.daemonInstalledBinaryPath)
    }

    /// 定位当前 App 包内或开发构建目录中的 wg-router-daemon 二进制
    static func discoverDaemonBinary() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []

        // 1. 打包后的 .app/Contents/Helpers/wg-router-daemon
        if let bundleURL = Bundle.main.bundleURL as URL? {
            candidates.append(bundleURL.appendingPathComponent("Contents/Helpers/wg-router-daemon").path)
            candidates.append(bundleURL.appendingPathComponent("Contents/MacOS/wg-router-daemon").path)
        }
        // 2. 开发模式 swift run / .build 目录同级
        if let execURL = Bundle.main.executableURL {
            candidates.append(execURL.deletingLastPathComponent().appendingPathComponent("wg-router-daemon").path)
        }
        // 3. 已安装副本
        candidates.append(AppPaths.daemonInstalledBinaryPath)

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// 定位 App 内嵌或源码目录下的离线规则集目录
    static func discoverBundledRuleSetsDir() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let resDir = Bundle.main.resourceURL?.appendingPathComponent("rulesets", isDirectory: true).path {
            candidates.append(resDir)
        }
        candidates.append("/Applications/WGAppRouter.app/Contents/Resources/rulesets")
        for path in candidates where fm.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    /// 安装或更新系统 LaunchDaemon（只需授权一次，之后免密启停与热重载）
    static func installOrUpdateDaemon() async throws {
        guard let daemonSrc = discoverDaemonBinary() else {
            throw InstallerError.missingDaemonBinary("请先运行 build_app.sh 打包应用，或在工程目录下编译 wg-router-daemon")
        }
        guard let singBoxSrc = AppPaths.discoverSingBoxBinary() else {
            throw InstallerError.missingSingBoxBinary
        }

        let plistContent = makeLaunchDaemonPlist()
        let tmpPlistURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(AppPaths.daemonLabel).plist")
        try plistContent.write(to: tmpPlistURL, atomically: true, encoding: .utf8)

        let bundledRuleSetsDir = discoverBundledRuleSetsDir() ?? ""
        let ruleSetInstallSnippet: String
        if !bundledRuleSetsDir.isEmpty {
            // 同步内置规则集底包：仅当目标不存在或比内置底包旧时才复制，避免覆盖用户刚在线更新的新版 .srs
            ruleSetInstallSnippet = """
            mkdir -p "\(AppPaths.daemonRuleSetsDir)"
            chmod 755 "\(AppPaths.daemonRuleSetsDir)"
            for srs in "\(bundledRuleSetsDir)"/*.srs; do
                [ -f "$srs" ] || continue
                base="$(basename "$srs")"
                dest="\(AppPaths.daemonRuleSetsDir)/$base"
                if [ ! -f "$dest" ] || [ "$srs" -nt "$dest" ]; then
                    cp -f "$srs" "$dest"
                    chown root:wheel "$dest"
                    chmod 644 "$dest"
                fi
            done
            """
        } else {
            ruleSetInstallSnippet = """
            mkdir -p "\(AppPaths.daemonRuleSetsDir)"
            chmod 755 "\(AppPaths.daemonRuleSetsDir)"
            """
        }

        let script = """
        set -e
        mkdir -p "\(AppPaths.daemonRuntimeDir)"
        chmod 755 "\(AppPaths.daemonRuntimeDir)"
        \(ruleSetInstallSnippet)
        launchctl bootout system/"\(AppPaths.daemonLabel)" 2>/dev/null || true
        sleep 0.3
        # 若历史日志超过 5MB，在升级服务时顺手保留尾部片段并清理，释放磁盘空间
        if [ -f "\(AppPaths.daemonRuntimeDir)/daemon.stderr.log" ]; then
            LOG_SIZE=$(stat -f%z "\(AppPaths.daemonRuntimeDir)/daemon.stderr.log" 2>/dev/null || echo 0)
            if [ "$LOG_SIZE" -gt 5242880 ]; then
                tail -n 2000 "\(AppPaths.daemonRuntimeDir)/daemon.stderr.log" > "\(AppPaths.daemonRuntimeDir)/daemon.stderr.log.1" 2>/dev/null || true
                : > "\(AppPaths.daemonRuntimeDir)/daemon.stderr.log"
            fi
        fi
        cp -f "\(daemonSrc)" "\(AppPaths.daemonInstalledBinaryPath)"
        chown root:wheel "\(AppPaths.daemonInstalledBinaryPath)"
        chmod 755 "\(AppPaths.daemonInstalledBinaryPath)"
        cp -f "\(singBoxSrc)" "\(AppPaths.daemonInstalledSingBoxPath)"
        chown root:wheel "\(AppPaths.daemonInstalledSingBoxPath)"
        chmod 755 "\(AppPaths.daemonInstalledSingBoxPath)"
        cp -f "\(tmpPlistURL.path)" "\(AppPaths.launchDaemonPlistPath)"
        chown root:wheel "\(AppPaths.launchDaemonPlistPath)"
        chmod 644 "\(AppPaths.launchDaemonPlistPath)"
        launchctl bootstrap system "\(AppPaths.launchDaemonPlistPath)"
        launchctl kickstart -k system/"\(AppPaths.daemonLabel)" 2>/dev/null || true
        """

        defer { try? FileManager.default.removeItem(at: tmpPlistURL) }
        try await runWithAdminPrivileges(shellScript: script)
    }

    /// 彻底卸载系统 LaunchDaemon 并清理残留文件（同时兜底还原系统 DNS）
    static func uninstallDaemon() async throws {
        let script = """
        set -e
        launchctl bootout system/"\(AppPaths.daemonLabel)" 2>/dev/null || true
        sleep 0.5
        # 兜底清理任何残留的 TUN 虚拟 DNS（172.19.0.2）
        while IFS= read -r svc; do
            [[ -z "$svc" || "$svc" == An\\ asterisk* || "$svc" == \\** ]] && continue
            if networksetup -getdnsservers "$svc" 2>/dev/null | grep -q "172.19.0.2"; then
                networksetup -setdnsservers "$svc" empty 2>/dev/null || true
            fi
        done < <(networksetup -listallnetworkservices 2>/dev/null)
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        rm -f "\(AppPaths.launchDaemonPlistPath)"
        rm -f "\(AppPaths.socketPath)"
        rm -rf "\(AppPaths.daemonRuntimeDir)"
        """
        try await runWithAdminPrivileges(shellScript: script)
    }

    private static func makeLaunchDaemonPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(AppPaths.daemonLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(AppPaths.daemonInstalledBinaryPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardOutPath</key>
            <string>\(AppPaths.daemonRuntimeDir)/daemon.stdout.log</string>
            <key>StandardErrorPath</key>
            <string>\(AppPaths.daemonRuntimeDir)/daemon.stderr.log</string>
            <key>ProcessType</key>
            <string>Interactive</string>
        </dict>
        </plist>
        """
    }

    private static func runWithAdminPrivileges(shellScript: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            // 将脚本写入临时文件，避免 AppleScript 字符串转义地狱
            let scriptURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("wgapprouter-admin-\(UUID().uuidString).sh")
            try shellScript.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            defer { try? FileManager.default.removeItem(at: scriptURL) }

            let escapedPath = scriptURL.path.replacingOccurrences(of: "\"", with: "\\\"")
            let appleScript = "do shell script \"/bin/bash \\\"\(escapedPath)\\\"\" with administrator privileges with prompt \"WGAppRouter 需要管理员权限以配置后台分流服务\""

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            let errPipe = Pipe()
            proc.standardError = errPipe
            let outPipe = Pipe()
            proc.standardOutput = outPipe

            try proc.run()
            proc.waitUntilExit()

            if proc.terminationStatus != 0 {
                let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知错误"
                if errMsg.contains("-128") || errMsg.lowercased().contains("cancel") || errMsg.contains("取消") {
                    throw InstallerError.userCancelled
                }
                throw InstallerError.executionFailed(errMsg)
            }
        }.value
    }
}
