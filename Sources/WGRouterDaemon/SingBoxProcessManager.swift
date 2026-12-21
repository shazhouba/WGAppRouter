import Foundation
import Darwin
import WGAppRouterCore

/// 管控 sing-box 子进程生命周期、配置校验、日志缓冲与优雅退出恢复
final class SingBoxProcessManager: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.harvey.wgapprouter.process-manager")
    private let networkMonitor = NetworkMonitor()
    private let systemDNSManager: SystemDNSManager
    private let ruleSetManager: RuleSetManager

    private var process: Process?
    private var state: EngineState = .stopped
    private var lastError: String?
    private var startedAt: Date?
    private var currentConfig: AppRouterConfig?
    private var currentSingBoxPath: String?
    private var currentSingBoxVersion: String?
    private var detectedLocalDNS: String?
    private var isStoppingIntentionally = false

    private var logRingBuffer: [String] = []
    private let maxLogLines = 500
    private let runtimeDirURL: URL

    /// 单个日志文件大小上限（5 MB），超限时自动滚动至 .1 备份并原地截断（总占用封顶 ≤ 10 MB）
    private let maxLogFileBytes: Int64 = 5 * 1024 * 1024
    private let logRotateCheckEveryLines = 150
    private var logLinesSinceLastRotateCheck = 0

    init() {
        let preferred = URL(fileURLWithPath: AppPaths.daemonRuntimeDir, isDirectory: true)
        if (try? FileManager.default.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil {
            self.runtimeDirURL = preferred
        } else {
            let fallback = URL(fileURLWithPath: AppPaths.fallbackRuntimeDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            self.runtimeDirURL = fallback
        }

        self.systemDNSManager = SystemDNSManager(runtimeDirURL: self.runtimeDirURL)
        self.ruleSetManager = RuleSetManager(runtimeDirURL: self.runtimeDirURL)

        // 冷启动先检查并轮转历史超大日志，防止磁盘占用膨胀
        self.rotateLogFilesIfNeededLocked(forceTailBytesOnOversize: 1 * 1024 * 1024)

        if let bin = AppPaths.discoverSingBoxBinary() {
            self.currentSingBoxPath = bin
            self.currentSingBoxVersion = Self.querySingBoxVersion(binaryPath: bin)
        }
        // 冷启动自检：若上次异常中止残留了系统 DNS 接管，第一时间自动恢复
        self.systemDNSManager.recoverStaleTakeoverIfNeeded { [weak self] msg in
            self?.appendLog(msg)
        }
        appendLog("守护进程已就绪（运行目录：\(runtimeDirURL.path)，版本：v\(AppPaths.daemonVersion)）")
    }

    // MARK: - Public API

    func currentStatus() -> DaemonStatus {
        queue.sync {
            makeStatusLocked()
        }
    }

    func recentLogs(limit: Int) -> [String] {
        queue.sync {
            let count = max(1, min(limit, maxLogLines))
            return Array(logRingBuffer.suffix(count))
        }
    }

    /// 手动清空历史日志文件与内存日志缓冲
    func clearLogs() -> DaemonResponse {
        queue.sync {
            logRingBuffer.removeAll()
            clearDiskLogFilesLocked()
            appendLog("已清空历史运行日志")
            return DaemonResponse(
                ok: true,
                message: "已清理历史运行日志",
                status: makeStatusLocked(),
                logs: logRingBuffer
            )
        }
    }

    func compilePreview(config: AppRouterConfig) -> DaemonResponse {
        queue.sync {
            let dns = networkMonitor.detectPhysicalLocalDNS(fallback: config.networkSettings.fallbackLocalDNS)
            do {
                let json = try SingBoxConfigCompiler.compile(
                    config: config,
                    detectedLocalDNS: dns,
                    ruleSetDir: ruleSetManager.ruleSetsDirURL.path
                )
                return DaemonResponse(ok: true, status: makeStatusLocked(), previewJSON: json)
            } catch {
                return DaemonResponse(ok: false, message: error.localizedDescription, status: makeStatusLocked())
            }
        }
    }

    func ruleSetStatus() -> DaemonResponse {
        queue.sync {
            DaemonResponse(
                ok: true,
                status: makeStatusLocked(),
                ruleSets: ruleSetManager.inspectAll()
            )
        }
    }

    /// 在线更新规则集；若更新成功且当前引擎正在运行，自动平滑热重载以启用最新规则集
    func updateRuleSets() -> DaemonResponse {
        let binPath: String? = queue.sync { currentSingBoxPath }
        let result = ruleSetManager.updateAll(singBoxBinaryPath: binPath) { [weak self] msg in
            self?.queue.sync {
                self?.appendLog(msg)
            }
        }

        return queue.sync {
            if result.ok, state == .running, let cfg = currentConfig {
                let reloadResp = startOrReloadLocked(
                    config: cfg,
                    preferredSingBoxPath: currentSingBoxPath,
                    isReload: true
                )
                if reloadResp.ok {
                    return DaemonResponse(
                        ok: true,
                        message: "\(result.message)（已自动热重载生效）",
                        status: makeStatusLocked(),
                        ruleSets: result.ruleSets
                    )
                }
            }
            return DaemonResponse(
                ok: result.ok,
                message: result.message,
                status: makeStatusLocked(),
                ruleSets: result.ruleSets
            )
        }
    }

    func start(config: AppRouterConfig, preferredSingBoxPath: String?) -> DaemonResponse {
        queue.sync {
            startOrReloadLocked(config: config, preferredSingBoxPath: preferredSingBoxPath, isReload: false)
        }
    }

    func reload(config: AppRouterConfig, preferredSingBoxPath: String?) -> DaemonResponse {
        queue.sync {
            startOrReloadLocked(config: config, preferredSingBoxPath: preferredSingBoxPath, isReload: true)
        }
    }

    func stop() -> DaemonResponse {
        queue.sync {
            stopProcessLocked()
            return DaemonResponse(ok: true, message: "已停止分流引擎", status: makeStatusLocked())
        }
    }

    /// 进程退出时调用，保证彻底回收 sing-box 并释放 TUN/DNS
    func shutdownCleanly() {
        queue.sync {
            appendLog("收到系统终止信号，正在清理 sing-box 与网络路由…")
            stopProcessLocked()
        }
    }

    // MARK: - Core Logic (locked on `queue`)

    private func startOrReloadLocked(
        config: AppRouterConfig,
        preferredSingBoxPath: String?,
        isReload: Bool
    ) -> DaemonResponse {
        // 0. 启动/重载前检查一次日志文件大小，超限则自动轮转
        rotateLogFilesIfNeededLocked(forceTailBytesOnOversize: 1 * 1024 * 1024)

        // 1. 定位 sing-box 二进制
        guard let binPath = AppPaths.discoverSingBoxBinary(preferredPath: preferredSingBoxPath) else {
            let msg = "未找到 sing-box 可执行文件，请先安装 sing-box（brew install sing-box）或重新打包应用"
            lastError = msg
            state = .error
            appendLog("错误：\(msg)")
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }
        currentSingBoxPath = binPath
        if currentSingBoxVersion == nil {
            currentSingBoxVersion = Self.querySingBoxVersion(binaryPath: binPath)
        }

        // 2. 在停掉旧进程之前，探测物理网卡 DNS 并编译校验新配置（避免新配置有误导致正在跑的服务被停掉）
        let localDNS = networkMonitor.detectPhysicalLocalDNS(fallback: config.networkSettings.fallbackLocalDNS)
        detectedLocalDNS = localDNS

        let compiledJSON: String
        do {
            compiledJSON = try SingBoxConfigCompiler.compile(
                config: config,
                detectedLocalDNS: localDNS,
                ruleSetDir: ruleSetManager.ruleSetsDirURL.path
            )
        } catch {
            let msg = error.localizedDescription
            lastError = msg
            if !isReload { state = .error }
            appendLog("配置编译失败：\(msg)")
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }

        let candidateConfigURL = runtimeDirURL.appendingPathComponent("sing-box.candidate.json")
        let activeConfigURL = runtimeDirURL.appendingPathComponent("sing-box.active.json")

        do {
            try compiledJSON.write(to: candidateConfigURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidateConfigURL.path)
        } catch {
            let msg = "写入运行配置失败：\(error.localizedDescription)"
            lastError = msg
            if !isReload { state = .error }
            appendLog(msg)
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }

        // 3. 调用 sing-box check 严格校验生成的配置
        let checkResult = runSingBoxCheck(binaryPath: binPath, configPath: candidateConfigURL.path)
        guard checkResult.ok else {
            let msg = "sing-box 配置校验未通过：\(checkResult.output)"
            lastError = msg
            if !isReload { state = .error }
            appendLog(msg)
            try? FileManager.default.removeItem(at: candidateConfigURL)
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }

        // 4. 停止已有进程（热重载时保留系统 DNS 接管直至新进程就绪，普通重启则干净释放）
        if process != nil {
            appendLog(isReload ? "配置校验通过，正在平滑重载引擎…" : "检测到已有引擎运行，正在重启…")
            stopProcessLocked(restoreSystemDNS: !isReload)
        }

        // 5. 将校验通过的配置切换为正式运行配置
        do {
            if FileManager.default.fileExists(atPath: activeConfigURL.path) {
                try FileManager.default.removeItem(at: activeConfigURL)
            }
            try FileManager.default.moveItem(at: candidateConfigURL, to: activeConfigURL)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: activeConfigURL.path)
        } catch {
            let msg = "激活运行配置失败：\(error.localizedDescription)"
            lastError = msg
            state = .error
            appendLog(msg)
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }

        // 6. 启动 sing-box 子进程
        state = .starting
        lastError = nil
        isStoppingIntentionally = false

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binPath)
        proc.arguments = ["run", "-c", activeConfigURL.path]
        proc.currentDirectoryURL = runtimeDirURL

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            self?.queue.async {
                for line in text.components(separatedBy: .newlines) where !line.isEmpty {
                    self?.appendLog("[sing-box] \(line)")
                }
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            pipe.fileHandleForReading.readabilityHandler = nil
            self?.queue.async {
                guard let self else { return }
                // 避免旧进程回调覆盖已启动的新进程
                if self.process === terminated {
                    self.process = nil
                    if self.isStoppingIntentionally {
                        self.state = .stopped
                        self.startedAt = nil
                        self.appendLog("sing-box 已正常停止（exit=\(terminated.terminationStatus)）")
                    } else {
                        self.state = .error
                        self.startedAt = nil
                        let tail = self.logRingBuffer.suffix(3).joined(separator: " | ")
                        self.lastError = "sing-box 意外退出（退出码 \(terminated.terminationStatus)）：\(tail)"
                        self.appendLog("警告：\(self.lastError ?? "")")
                        // 引擎意外崩溃时立即还原系统 DNS，避免电脑断网
                        self.systemDNSManager.restoreSystemDNS { [weak self] msg in
                            self?.appendLog(msg)
                        }
                    }
                }
            }
        }

        do {
            try proc.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            let msg = "启动 sing-box 进程失败：\(error.localizedDescription)"
            lastError = msg
            state = .error
            appendLog(msg)
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }

        process = proc
        currentConfig = config
        startedAt = Date()

        // 短暂等待 350ms 确认没有瞬间启动失败（例如权限不足创建 utun 失败或端口被占用）
        Thread.sleep(forTimeInterval: 0.35)
        if !proc.isRunning {
            let tail = logRingBuffer.suffix(4).joined(separator: "\n")
            let msg = "sing-box 启动后立即退出（请确认守护进程以 root 权限运行）：\n\(tail)"
            lastError = msg
            state = .error
            process = nil
            startedAt = nil
            systemDNSManager.restoreSystemDNS { [weak self] m in self?.appendLog(m) }
            return DaemonResponse(ok: false, message: msg, status: makeStatusLocked())
        }

        state = .running
        // 接管系统 DNS 至 TUN 虚拟网关（如 172.19.0.2），确保局域网路由器 DNS 不会绕过 TUN
        let tunDNSIP = SystemDNSManager.deriveTUNDNSIP(from: config.networkSettings.tunAddressIPv4)
        systemDNSManager.takeoverSystemDNS(tunDNSIP: tunDNSIP) { [weak self] m in
            self?.appendLog(m)
        }
        let activeTunnelDesc: String
        if let active = config.activeDefaultTunnel {
            activeTunnelDesc = "\(active.name) [\(active.protocolType.displayName) \(active.endpointDisplay)]"
        } else {
            activeTunnelDesc = "未知"
        }
        appendLog("分流引擎启动成功（PID=\(proc.processIdentifier)，主线路=\(activeTunnelDesc)，本地 DNS=\(localDNS)，TUN DNS=\(tunDNSIP)，策略=\(config.networkSettings.dnsStrategy.rawValue)）")
        return DaemonResponse(ok: true, message: "启动成功", status: makeStatusLocked())
    }

    private func stopProcessLocked(restoreSystemDNS: Bool = true) {
        guard let proc = process else {
            state = .stopped
            startedAt = nil
            if restoreSystemDNS {
                systemDNSManager.restoreSystemDNS { [weak self] m in self?.appendLog(m) }
            }
            return
        }

        state = .stopping
        isStoppingIntentionally = true
        let pid = proc.processIdentifier
        appendLog("正在优雅停止 sing-box（PID=\(pid)）…")

        if proc.isRunning {
            // 发送 SIGTERM 让 sing-box 优雅关闭 TUN 并还原 macOS 路由
            kill(pid, SIGTERM)
            let deadline = Date().addingTimeInterval(4.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if proc.isRunning {
                appendLog("优雅停止超时，强制终止 sing-box（SIGKILL）")
                kill(pid, SIGKILL)
                proc.waitUntilExit()
            }
        }

        process = nil
        state = .stopped
        startedAt = nil
        lastError = nil
        if restoreSystemDNS {
            systemDNSManager.restoreSystemDNS { [weak self] m in self?.appendLog(m) }
        }
        appendLog("已停止引擎并释放虚拟网卡")
    }

    private func makeStatusLocked() -> DaemonStatus {
        let tunnel = currentConfig?.activeDefaultTunnel
        return DaemonStatus(
            engineState: state,
            daemonVersion: AppPaths.daemonVersion,
            singBoxVersion: currentSingBoxVersion,
            singBoxPath: currentSingBoxPath,
            activeTunnelName: tunnel?.name,
            activeTunnelEndpoint: tunnel?.endpointDisplay,
            activeTunnelProtocol: tunnel?.protocolType,
            activeTunnelOutboundTag: tunnel?.outboundTag,
            globalMode: currentConfig?.globalMode,
            detectedLocalDNS: detectedLocalDNS,
            clashAPIPort: currentConfig?.networkSettings.clashAPIPort,
            clashAPISecret: currentConfig?.networkSettings.clashAPISecret,
            startedAt: startedAt,
            lastError: lastError,
            singBoxPID: process?.isRunning == true ? process?.processIdentifier : nil,
            logFilesTotalBytes: calculateLogFilesTotalBytesLocked()
        )
    }

    private func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let stamp = formatter.string(from: Date())
        let line = "[\(stamp)] \(message)"
        logRingBuffer.append(line)
        if logRingBuffer.count > maxLogLines {
            logRingBuffer.removeFirst(logRingBuffer.count - maxLogLines)
        }
        // 同时输出到 stderr 方便 LaunchDaemon 系统日志排查
        fputs("\(line)\n", stderr)

        logLinesSinceLastRotateCheck += 1
        if logLinesSinceLastRotateCheck >= logRotateCheckEveryLines {
            logLinesSinceLastRotateCheck = 0
            rotateLogFilesIfNeededLocked(forceTailBytesOnOversize: 1 * 1024 * 1024)
        }
    }

    // MARK: - Log Rotation & Cleanup

    private var managedLogFileURLs: [URL] {
        [
            runtimeDirURL.appendingPathComponent("daemon.stderr.log"),
            runtimeDirURL.appendingPathComponent("daemon.stderr.log.1"),
            runtimeDirURL.appendingPathComponent("daemon.stdout.log")
        ]
    }

    private func calculateLogFilesTotalBytesLocked() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for url in managedLogFileURLs {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }

    /// 使用 copy-truncate 方式安全轮转 LaunchDaemon 重定向的 stderr/stdout 日志，避免脱离 launchd 文件描述符
    private func rotateLogFilesIfNeededLocked(forceTailBytesOnOversize tailBytes: Int64) {
        let fm = FileManager.default
        let stderrURL = runtimeDirURL.appendingPathComponent("daemon.stderr.log")
        let backupURL = runtimeDirURL.appendingPathComponent("daemon.stderr.log.1")
        let stdoutURL = runtimeDirURL.appendingPathComponent("daemon.stdout.log")

        if let attrs = try? fm.attributesOfItem(atPath: stderrURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > maxLogFileBytes {
            fflush(stderr)
            // 若历史文件异常巨大（如曾达上百 MB），仅截取末尾片段写入 .1 备份，严格保证总磁盘占用可控
            let keepBytes = min(size, max(tailBytes, maxLogFileBytes))
            let copyCap = size > maxLogFileBytes * 2 ? tailBytes : keepBytes
            if let reader = try? FileHandle(forReadingFrom: stderrURL) {
                defer { try? reader.close() }
                let offset = UInt64(max(0, size - copyCap))
                try? reader.seek(toOffset: offset)
                if let tailData = try? reader.readToEnd() {
                    try? tailData.write(to: backupURL, options: .atomic)
                }
            }
            truncateFileSafely(url: stderrURL, matchingFD: STDERR_FILENO)
        }

        if let attrs = try? fm.attributesOfItem(atPath: stdoutURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > maxLogFileBytes {
            fflush(stdout)
            truncateFileSafely(url: stdoutURL, matchingFD: STDOUT_FILENO)
        }
    }

    private func clearDiskLogFilesLocked() {
        let fm = FileManager.default
        let stderrURL = runtimeDirURL.appendingPathComponent("daemon.stderr.log")
        let backupURL = runtimeDirURL.appendingPathComponent("daemon.stderr.log.1")
        let stdoutURL = runtimeDirURL.appendingPathComponent("daemon.stdout.log")

        fflush(stderr)
        fflush(stdout)
        try? fm.removeItem(at: backupURL)
        truncateFileSafely(url: stderrURL, matchingFD: STDERR_FILENO)
        truncateFileSafely(url: stdoutURL, matchingFD: STDOUT_FILENO)
    }

    private func truncateFileSafely(url: URL, matchingFD: Int32) {
        // 先截断路径文件，若当前标准句柄指向同一文件则同步归零偏移
        _ = Darwin.truncate(url.path, 0)
        var pathStat = stat()
        var fdStat = stat()
        if stat(url.path, &pathStat) == 0,
           fstat(matchingFD, &fdStat) == 0,
           pathStat.st_dev == fdStat.st_dev,
           pathStat.st_ino == fdStat.st_ino {
            _ = ftruncate(matchingFD, 0)
            _ = lseek(matchingFD, 0, SEEK_SET)
        }
    }

    // MARK: - Subprocess Helpers

    private func runSingBoxCheck(binaryPath: String, configPath: String) -> (ok: Bool, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = ["check", "-c", configPath]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus == 0, output)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private static func querySingBoxVersion(binaryPath: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = ["version"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            let firstLine = text.components(separatedBy: .newlines).first ?? ""
            return firstLine.replacingOccurrences(of: "sing-box version ", with: "").trimmingCharacters(in: .whitespaces)
        } catch {
            return nil
        }
    }
}
