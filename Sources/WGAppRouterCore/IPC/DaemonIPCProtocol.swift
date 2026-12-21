import Foundation
import Darwin

/// IPC 通信错误
public enum DaemonIPCError: LocalizedError, Sendable {
    case daemonUnavailable(String)
    case sendFailed(String)
    case invalidResponse(String)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .daemonUnavailable(let detail):
            return "无法连接后台服务（请先在「设置」中安装并启动后台服务）：\(detail)"
        case .sendFailed(let detail):
            return "发送指令失败：\(detail)"
        case .invalidResponse(let detail):
            return "后台服务返回了无效响应：\(detail)"
        case .timeout:
            return "与后台服务通信超时"
        }
    }
}

/// 基于 Unix Domain Socket 的本地客户端（每条消息以换行符 `\n` 分隔的 JSON）
public final class DaemonIPCClient: Sendable {
    public let socketPath: String
    public let timeoutSeconds: TimeInterval

    public init(socketPath: String = AppPaths.socketPath, timeoutSeconds: TimeInterval = 15) {
        self.socketPath = socketPath
        self.timeoutSeconds = timeoutSeconds
    }

    public func send(_ request: DaemonRequest) async throws -> DaemonResponse {
        try await Task.detached(priority: .userInitiated) { [socketPath, timeoutSeconds] in
            try Self.sendSync(request, socketPath: socketPath, timeoutSeconds: timeoutSeconds)
        }.value
    }

    private static func sendSync(
        _ request: DaemonRequest,
        socketPath: String,
        timeoutSeconds: TimeInterval
    ) throws -> DaemonResponse {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw DaemonIPCError.daemonUnavailable("socket() 失败: errno=\(errno)")
        }
        defer { Darwin.close(fd) }

        // 设置读写超时
        var tv = timeval(
            tv_sec: Int(timeoutSeconds),
            tv_usec: Int32((timeoutSeconds.truncatingRemainder(dividingBy: 1)) * 1_000_000)
        )
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        _ = withUnsafePointer(to: &tv) { ptr in
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        // 避免向关闭的 socket 写入触发 SIGPIPE
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            throw DaemonIPCError.daemonUnavailable("Socket 路径过长")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuf in
            pathBytes.withUnsafeBytes { srcBuf in
                rawBuf.copyMemory(from: srcBuf)
            }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw DaemonIPCError.daemonUnavailable(String(cString: strerror(errno)))
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var payload = try encoder.encode(request)
        payload.append(0x0A) // '\n'

        try payload.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < payload.count {
                let sent = Darwin.send(fd, base.advanced(by: totalSent), payload.count - totalSent, 0)
                if sent <= 0 {
                    throw DaemonIPCError.sendFailed(String(cString: strerror(errno)))
                }
                totalSent += sent
            }
        }

        // 读取响应直到换行或 EOF
        var responseData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let received = Darwin.recv(fd, &buffer, buffer.count, 0)
            if received > 0 {
                responseData.append(buffer, count: received)
                if buffer[..<received].contains(0x0A) {
                    break
                }
            } else if received == 0 {
                break
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw DaemonIPCError.timeout
                }
                throw DaemonIPCError.invalidResponse(String(cString: strerror(errno)))
            }
        }

        guard let line = String(data: responseData, encoding: .utf8)?
            .split(separator: "\n", maxSplits: 1)
            .first,
            let lineData = line.data(using: .utf8) else {
            throw DaemonIPCError.invalidResponse("空响应")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(DaemonResponse.self, from: lineData)
        } catch {
            throw DaemonIPCError.invalidResponse("JSON 解析失败: \(error.localizedDescription)")
        }
    }
}
