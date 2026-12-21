import Foundation
import Darwin
import WGAppRouterCore

/// POSIX Unix Domain Socket 本地控制服务器
final class DaemonServer: @unchecked Sendable {
    private let socketPath: String
    private let manager: SingBoxProcessManager
    private let acceptQueue = DispatchQueue(label: "com.harvey.wgapprouter.ipc-accept")
    private let clientQueue = DispatchQueue(label: "com.harvey.wgapprouter.ipc-client", attributes: .concurrent)

    private var serverFD: Int32 = -1
    private var isRunning = false

    init(socketPath: String = AppPaths.socketPath, manager: SingBoxProcessManager) {
        self.socketPath = socketPath
        self.manager = manager
    }

    func start() throws {
        // 清理可能残留的旧 socket 文件
        Darwin.unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "创建 Unix Socket 失败: \(String(cString: strerror(errno)))"
            ])
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            Darwin.close(fd)
            throw NSError(domain: "DaemonServer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Socket 路径过长"
            ])
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            pathBytes.withUnsafeBytes { srcBuf in
                rawBuf.copyMemory(from: srcBuf)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: "绑定 Unix Socket 失败: \(String(cString: strerror(err)))"
            ])
        }

        // 允许普通桌面用户态的 SwiftUI App 连接该本地 Socket
        Darwin.chmod(socketPath, 0o666)

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: "监听 Unix Socket 失败: \(String(cString: strerror(err)))"
            ])
        }

        self.serverFD = fd
        self.isRunning = true

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        isRunning = false
        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        Darwin.unlink(socketPath)
    }

    private func acceptLoop() {
        while isRunning {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(serverFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if !isRunning { break }
                if errno == EINTR { continue }
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }

            clientQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 15, tv_usec: 0)
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }

        // 读取客户端单行 JSON 请求（限制最大 4MB 防滥用）
        var requestData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while requestData.count < 4 * 1024 * 1024 {
            let n = Darwin.recv(fd, &buffer, buffer.count, 0)
            if n > 0 {
                requestData.append(buffer, count: n)
                if buffer[..<n].contains(0x0A) {
                    break
                }
            } else {
                break
            }
        }

        let response = processRawRequest(requestData)
        sendResponse(response, to: fd)
    }

    private func processRawRequest(_ data: Data) -> DaemonResponse {
        guard let line = String(data: data, encoding: .utf8)?
            .split(separator: "\n", maxSplits: 1)
            .first,
            let lineData = line.data(using: .utf8) else {
            return DaemonResponse(ok: false, message: "空的 IPC 请求")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let request: DaemonRequest
        do {
            request = try decoder.decode(DaemonRequest.self, from: lineData)
        } catch {
            return DaemonResponse(ok: false, message: "请求格式错误：\(error.localizedDescription)")
        }

        switch request.action {
        case .ping, .status:
            return DaemonResponse(ok: true, status: manager.currentStatus())
        case .start:
            guard let config = request.config else {
                return DaemonResponse(ok: false, message: "缺少分流配置", status: manager.currentStatus())
            }
            return manager.start(config: config, preferredSingBoxPath: request.singBoxPath)
        case .reload:
            guard let config = request.config else {
                return DaemonResponse(ok: false, message: "缺少分流配置", status: manager.currentStatus())
            }
            return manager.reload(config: config, preferredSingBoxPath: request.singBoxPath)
        case .stop:
            return manager.stop()
        case .logs:
            let lines = manager.recentLogs(limit: request.logLines ?? 200)
            return DaemonResponse(ok: true, status: manager.currentStatus(), logs: lines)
        case .clearLogs:
            return manager.clearLogs()
        case .compiledConfigPreview:
            guard let config = request.config else {
                return DaemonResponse(ok: false, message: "缺少分流配置", status: manager.currentStatus())
            }
            return manager.compilePreview(config: config)
        case .ruleSetStatus:
            return manager.ruleSetStatus()
        case .updateRuleSets:
            return manager.updateRuleSets()
        }
    }

    private func sendResponse(_ response: DaemonResponse, to fd: Int32) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var payload = try? encoder.encode(response) else { return }
        payload.append(0x0A)

        payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var total = 0
            while total < payload.count {
                let sent = Darwin.send(fd, base.advanced(by: total), payload.count - total, 0)
                if sent <= 0 { break }
                total += sent
            }
        }
    }
}
