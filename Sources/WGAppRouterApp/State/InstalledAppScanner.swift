import Foundation
import AppKit

/// 扫描发现的本机 macOS 应用信息
struct DiscoveredApp: Identifiable, Hashable {
    var id: String { path }
    var name: String
    var bundleIdentifier: String?
    var path: String
    var isRunning: Bool
}

/// 扫描本机已安装应用、运行中进程并缓存原生图标
@MainActor
final class InstalledAppScanner {
    static let shared = InstalledAppScanner()

    private var iconCache: [String: NSImage] = [:]

    /// 常见终端 CLI 快捷候选项
    static let commonCLIProcesses: [(name: String, desc: String)] = [
        ("curl", "命令行 HTTP/HTTPS 客户端"),
        ("git", "Git 代码版本管理"),
        ("ssh", "SSH 远程连接"),
        ("python3", "Python 3 解释器"),
        ("node", "Node.js 运行时"),
        ("go", "Go 工具链"),
        ("brew", "Homebrew 包管理器"),
        ("wget", "命令行下载工具"),
        ("rsync", "远程文件同步")
    ]

    /// 异步扫描本机常见应用目录与正在运行的 GUI 应用
    func scanInstalledApps() async -> [DiscoveredApp] {
        let runningBundlePaths = Set(
            NSWorkspace.shared.runningApplications
                .compactMap { $0.bundleURL?.path }
        )

        return await Task.detached(priority: .userInitiated) {
            let searchRoots: [URL] = [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications", isDirectory: true),
                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            ]

            var byPath: [String: DiscoveredApp] = [:]
            let fm = FileManager.default

            func scanDirectory(_ dir: URL, depth: Int) {
                guard depth <= 2,
                      let items = try? fm.contentsOfDirectory(
                        at: dir,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                      ) else {
                    return
                }

                for item in items {
                    if item.pathExtension == "app" {
                        let path = item.path
                        let bundle = Bundle(url: item)
                        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                            ?? item.deletingPathExtension().lastPathComponent
                        let bundleID = bundle?.bundleIdentifier
                        byPath[path] = DiscoveredApp(
                            name: displayName,
                            bundleIdentifier: bundleID,
                            path: path,
                            isRunning: runningBundlePaths.contains(path)
                        )
                    } else if depth < 2 {
                        let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                        if isDir {
                            scanDirectory(item, depth: depth + 1)
                        }
                    }
                }
            }

            for root in searchRoots where fm.fileExists(atPath: root.path) {
                scanDirectory(root, depth: 0)
            }

            // 补齐正在运行但不在标准目录的应用（如某些放在用户自定义文件夹的 App）
            for path in runningBundlePaths where byPath[path] == nil && path.hasSuffix(".app") {
                let url = URL(fileURLWithPath: path)
                let bundle = Bundle(url: url)
                let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                byPath[path] = DiscoveredApp(
                    name: displayName,
                    bundleIdentifier: bundle?.bundleIdentifier,
                    path: path,
                    isRunning: true
                )
            }

            return byPath.values.sorted { lhs, rhs in
                if lhs.isRunning != rhs.isRunning {
                    return lhs.isRunning && !rhs.isRunning
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }.value
    }

    /// 获取 App 原生图标（带内存缓存）
    func icon(forAppPath path: String) -> NSImage {
        if let cached = iconCache[path] {
            return cached
        }
        let img: NSImage
        if FileManager.default.fileExists(atPath: path) {
            img = NSWorkspace.shared.icon(forFile: path)
        } else {
            img = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
                ?? NSWorkspace.shared.icon(for: .applicationBundle)
        }
        img.size = NSSize(width: 32, height: 32)
        iconCache[path] = img
        return img
    }

    func icon(forProcessName name: String) -> NSImage {
        let key = "proc:\(name)"
        if let cached = iconCache[key] {
            return cached
        }
        let img = NSImage(systemSymbolName: "terminal.fill", accessibilityDescription: nil)
            ?? NSWorkspace.shared.icon(for: .unixExecutable)
        img.size = NSSize(width: 28, height: 28)
        iconCache[key] = img
        return img
    }
}
