import Foundation
import WGAppRouterCore

/// 守护进程侧本地规则集管理与在线更新器（官方源优先 + CDN 镜像自动回退 + sing-box 二进制合法性校验）
final class RuleSetManager: @unchecked Sendable {
    let ruleSetsDirURL: URL

    init(runtimeDirURL: URL) {
        self.ruleSetsDirURL = runtimeDirURL.appendingPathComponent("rulesets", isDirectory: true)
        try? FileManager.default.createDirectory(at: ruleSetsDirURL, withIntermediateDirectories: true)
    }

    /// 枚举内置规则集的当前本地文件状态
    func inspectAll() -> [RuleSetFileInfo] {
        let fm = FileManager.default
        return BuiltInRuleSet.allCases.map { item in
            let path = AppPaths.discoverRuleSetFile(for: item, preferredDir: ruleSetsDirURL.path)
            if let path,
               let attrs = try? fm.attributesOfItem(atPath: path) {
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mtime = attrs[.modificationDate] as? Date
                return RuleSetFileInfo(
                    id: item.rawValue,
                    displayName: item.displayName,
                    sourceDescription: item.sourceDescription,
                    exists: true,
                    filePath: path,
                    fileSizeBytes: size,
                    updatedAt: mtime,
                    isIPRuleSet: item.isIPRuleSet
                )
            }
            return RuleSetFileInfo(
                id: item.rawValue,
                displayName: item.displayName,
                sourceDescription: item.sourceDescription,
                exists: false,
                filePath: nil,
                fileSizeBytes: 0,
                updatedAt: nil,
                isIPRuleSet: item.isIPRuleSet
            )
        }
    }

    /// 在线更新全部内置规则集（校验通过后原子替换，失败绝不破坏现有底包）
    func updateAll(
        singBoxBinaryPath: String?,
        log: (String) -> Void
    ) -> (ok: Bool, message: String, ruleSets: [RuleSetFileInfo]) {
        try? FileManager.default.createDirectory(at: ruleSetsDirURL, withIntermediateDirectories: true)

        var updatedNames: [String] = []
        var failedMessages: [String] = []

        for item in BuiltInRuleSet.allCases {
            log("正在更新规则集 \(item.fileName)…")
            let result = updateSingle(item, singBoxBinaryPath: singBoxBinaryPath, log: log)
            if result.ok {
                updatedNames.append(item.rawValue)
            } else {
                failedMessages.append("\(item.rawValue): \(result.error)")
            }
        }

        let latest = inspectAll()
        if failedMessages.isEmpty {
            let msg = "已更新规则集：\(updatedNames.joined(separator: "、"))"
            log(msg)
            return (true, msg, latest)
        } else if !updatedNames.isEmpty {
            let msg = "部分更新成功（成功：\(updatedNames.joined(separator: "、"))；失败：\(failedMessages.joined(separator: "；"))）"
            log(msg)
            return (false, msg, latest)
        } else {
            let msg = "规则集更新失败：\(failedMessages.joined(separator: "；"))"
            log(msg)
            return (false, msg, latest)
        }
    }

    private func updateSingle(
        _ item: BuiltInRuleSet,
        singBoxBinaryPath: String?,
        log: (String) -> Void
    ) -> (ok: Bool, error: String) {
        let fm = FileManager.default
        let targetURL = ruleSetsDirURL.appendingPathComponent(item.fileName)
        var lastError = "所有镜像源均不可达"

        for urlString in item.downloadURLs {
            let tmpURL = ruleSetsDirURL.appendingPathComponent(".\(item.rawValue).\(UUID().uuidString).tmp.srs")
            defer { try? fm.removeItem(at: tmpURL) }

            let dl = downloadFile(from: urlString, to: tmpURL.path)
            guard dl.ok else {
                lastError = dl.detail
                log("  下载源失败 (\(urlString))：\(dl.detail)，尝试下一个源…")
                continue
            }

            // 基础大小校验（有效 .srs 至少数 KB，防止误下 404/错误页）
            let size = (try? fm.attributesOfItem(atPath: tmpURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard size >= 1024 else {
                lastError = "下载文件过小（\(size) bytes），疑似无效响应"
                continue
            }

            // 用 sing-box rule-set decompile 严格验证二进制 .srs 完整性
            if let singBoxPath = singBoxBinaryPath ?? AppPaths.discoverSingBoxBinary() {
                let verify = verifyBinaryRuleSet(singBoxPath: singBoxPath, srsPath: tmpURL.path)
                guard verify.ok else {
                    lastError = "规则集二进制校验失败：\(verify.detail)"
                    log("  校验未通过 (\(urlString))：\(verify.detail)")
                    continue
                }
            }

            // 原子替换目标文件并设置全局可读（供 App 读取文件时间与预览）
            do {
                if fm.fileExists(atPath: targetURL.path) {
                    _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL)
                } else {
                    try fm.moveItem(at: tmpURL, to: targetURL)
                }
                try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: targetURL.path)
                log("  ✅ \(item.fileName) 更新并校验通过（\(size) bytes，来源：\(urlString)）")
                return (true, "")
            } catch {
                lastError = "写入目标文件失败：\(error.localizedDescription)"
            }
        }

        return (false, lastError)
    }

    private func downloadFile(from urlString: String, to destinationPath: String) -> (ok: Bool, detail: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        proc.arguments = [
            "-fSL",
            "--connect-timeout", "12",
            "--max-time", "45",
            "-o", destinationPath,
            urlString
        ]
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, "")
            }
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "curl 退出码 \(proc.terminationStatus)"
            return (false, errText)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func verifyBinaryRuleSet(singBoxPath: String, srsPath: String) -> (ok: Bool, detail: String) {
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("srs-verify-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpOut) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: singBoxPath)
        proc.arguments = ["rule-set", "decompile", srsPath, "-o", tmpOut.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, "")
            }
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知校验错误"
            return (false, out)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
