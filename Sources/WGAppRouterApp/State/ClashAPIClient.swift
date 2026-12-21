import Foundation
import WGAppRouterCore

/// 实时速率采样
struct TrafficSample: Sendable {
    var uploadBytesPerSec: Int64
    var downloadBytesPerSec: Int64
}

/// 实时连接快照
struct ConnectionsSnapshot: Sendable {
    var totalUpload: Int64
    var totalDownload: Int64
    var connections: [LiveConnection]
}

/// 单出站连通性与延迟探测结果
struct OutboundDelayResult: Sendable {
    var delayMs: Int?
    var errorMessage: String?

    var isReachable: Bool {
        delayMs != nil
    }
}

/// 对接 sing-box 本地 Clash API（WebSocket 实时速率 + 活跃连接监控）
final class ClashAPIClient: @unchecked Sendable {
    private let session: URLSession
    private var trafficTask: URLSessionWebSocketTask?
    private var connectionsTask: URLSessionWebSocketTask?
    private var currentPort: Int?
    private var currentSecret: String?
    private var isConnected = false
    private var wantTraffic = false
    private var wantConnections = false

    private var onTraffic: (@Sendable (TrafficSample) -> Void)?
    private var onConnections: (@Sendable (ConnectionsSnapshot) -> Void)?

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        self.session = URLSession(configuration: config)
    }

    /// 按需同步 WebSocket 监控通道（关闭非必要订阅可显著降低后台 CPU 与内存开销）
    func syncMonitoring(
        port: Int,
        secret: String,
        needTraffic: Bool,
        needConnections: Bool,
        onTraffic: @escaping @Sendable (TrafficSample) -> Void,
        onConnections: @escaping @Sendable (ConnectionsSnapshot) -> Void
    ) {
        if !needTraffic && !needConnections {
            disconnect()
            return
        }

        if currentPort != port || currentSecret != secret {
            disconnect()
            self.currentPort = port
            self.currentSecret = secret
        }

        self.isConnected = true
        self.onTraffic = onTraffic
        self.onConnections = onConnections
        self.wantTraffic = needTraffic
        self.wantConnections = needConnections

        if needTraffic {
            if trafficTask == nil {
                startTrafficSocket(port: port, secret: secret)
            }
        } else {
            trafficTask?.cancel(with: .goingAway, reason: nil)
            trafficTask = nil
        }

        if needConnections {
            if connectionsTask == nil {
                startConnectionsSocket(port: port, secret: secret)
            }
        } else {
            connectionsTask?.cancel(with: .goingAway, reason: nil)
            connectionsTask = nil
        }
    }

    func disconnect() {
        isConnected = false
        wantTraffic = false
        wantConnections = false
        trafficTask?.cancel(with: .goingAway, reason: nil)
        trafficTask = nil
        connectionsTask?.cancel(with: .goingAway, reason: nil)
        connectionsTask = nil
        currentPort = nil
        currentSecret = nil
    }

    /// 轻量一次性拉取当前活跃连接数量与总流量（避免非连接页常驻全量 WebSocket 推送）
    func fetchConnectionsSummary(port: Int, secret: String) async -> (count: Int, uploadTotal: Int64, downloadTotal: Int64)? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/connections") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let totalUpload = (root["uploadTotal"] as? NSNumber)?.int64Value ?? 0
        let totalDownload = (root["downloadTotal"] as? NSNumber)?.int64Value ?? 0
        let count = (root["connections"] as? [[String: Any]])?.count ?? 0
        return (count, totalUpload, totalDownload)
    }

    /// 主动关闭单条连接（用于修改规则后立即断开旧长连接）
    func closeConnection(id: String, port: Int, secret: String) async {
        guard let url = URL(string: "http://127.0.0.1:\(port)/connections/\(id)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        _ = try? await session.data(for: req)
    }

    /// 主动关闭当前所有连接
    func closeAllConnections(port: Int, secret: String) async {
        guard let url = URL(string: "http://127.0.0.1:\(port)/connections") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        _ = try? await session.data(for: req)
    }

    /// 通过 sing-box Clash API 探测指定出站（如 direct / wg-xxxx / vless-xxxx）的端到端延迟
    func measureOutboundDelay(
        tag: String,
        testURL: String,
        timeoutMs: Int = 5500,
        port: Int,
        secret: String
    ) async -> OutboundDelayResult {
        let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tag
        var components = URLComponents(string: "http://127.0.0.1:\(port)/proxies/\(encodedTag)/delay")
        components?.queryItems = [
            URLQueryItem(name: "timeout", value: String(timeoutMs)),
            URLQueryItem(name: "url", value: testURL)
        ]
        guard let url = components?.url else {
            return OutboundDelayResult(delayMs: nil, errorMessage: "构造测速 URL 失败")
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = Double(timeoutMs) / 1000.0 + 2.0
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await session.data(for: req)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if statusCode == 200, let delay = (obj["delay"] as? NSNumber)?.intValue {
                    return OutboundDelayResult(delayMs: max(1, delay), errorMessage: nil)
                }
                if let msg = obj["message"] as? String, !msg.isEmpty {
                    return OutboundDelayResult(delayMs: nil, errorMessage: localizeProbeError(msg))
                }
            }
            return OutboundDelayResult(delayMs: nil, errorMessage: statusCode == 504 ? "连接超时" : "无响应 (HTTP \(statusCode))")
        } catch {
            return OutboundDelayResult(delayMs: nil, errorMessage: localizeProbeError(error.localizedDescription))
        }
    }

    private func localizeProbeError(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("timeout") || lower.contains("deadline") || lower.contains("timed out") {
            return "连接超时"
        }
        if lower.contains("refused") {
            return "连接被拒绝（请确认服务端端口已启动并放行）"
        }
        if lower.contains("eof") || lower.contains("reset") {
            return "握手被重置（请核对密钥/SNI 或检查运营商阻断）"
        }
        if lower.contains("not found") {
            return "当前出站未加载"
        }
        return raw
    }

    // MARK: - WebSocket Loops

    private func startTrafficSocket(port: Int, secret: String) {
        var components = URLComponents(string: "ws://127.0.0.1:\(port)/traffic")
        if !secret.isEmpty {
            components?.queryItems = [URLQueryItem(name: "token", value: secret)]
        }
        guard let url = components?.url else { return }
        let task = session.webSocketTask(with: url)
        self.trafficTask = task
        task.resume()
        receiveNextTraffic(task: task)
    }

    private func receiveNextTraffic(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.isConnected, self.wantTraffic, self.trafficTask === task else { return }
            switch result {
            case .success(let message):
                if let data = Self.extractData(from: message),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let up = (obj["up"] as? NSNumber)?.int64Value ?? 0
                    let down = (obj["down"] as? NSNumber)?.int64Value ?? 0
                    self.onTraffic?(TrafficSample(uploadBytesPerSec: up, downloadBytesPerSec: down))
                }
                self.receiveNextTraffic(task: task)
            case .failure:
                // 断线后稍作延迟自动重连
                DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    guard let self, self.isConnected, self.wantTraffic,
                          let p = self.currentPort, let s = self.currentSecret else { return }
                    self.startTrafficSocket(port: p, secret: s)
                }
            }
        }
    }

    private func startConnectionsSocket(port: Int, secret: String) {
        var components = URLComponents(string: "ws://127.0.0.1:\(port)/connections")
        if !secret.isEmpty {
            components?.queryItems = [URLQueryItem(name: "token", value: secret)]
        }
        guard let url = components?.url else { return }
        let task = session.webSocketTask(with: url)
        self.connectionsTask = task
        task.resume()
        receiveNextConnections(task: task)
    }

    private func receiveNextConnections(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.isConnected, self.wantConnections, self.connectionsTask === task else { return }
            switch result {
            case .success(let message):
                if let data = Self.extractData(from: message),
                   let snapshot = Self.parseConnectionsSnapshot(data) {
                    self.onConnections?(snapshot)
                }
                self.receiveNextConnections(task: task)
            case .failure:
                DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    guard let self, self.isConnected, self.wantConnections,
                          let p = self.currentPort, let s = self.currentSecret else { return }
                    self.startConnectionsSocket(port: p, secret: s)
                }
            }
        }
    }

    private static func extractData(from message: URLSessionWebSocketTask.Message) -> Data? {
        switch message {
        case .string(let text): return text.data(using: .utf8)
        case .data(let data): return data
        @unknown default: return nil
        }
    }

    private static func parseConnectionsSnapshot(_ data: Data) -> ConnectionsSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let totalUpload = (root["uploadTotal"] as? NSNumber)?.int64Value ?? 0
        let totalDownload = (root["downloadTotal"] as? NSNumber)?.int64Value ?? 0
        let rawConns = root["connections"] as? [[String: Any]] ?? []

        let parsed: [LiveConnection] = rawConns.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            let meta = item["metadata"] as? [String: Any] ?? [:]
            let network = (meta["network"] as? String ?? "tcp").uppercased()
            let host = meta["host"] as? String ?? ""
            let destIP = meta["destinationIP"] as? String ?? ""
            let destPort: String
            if let portStr = meta["destinationPort"] as? String {
                destPort = portStr
            } else if let portNum = meta["destinationPort"] as? NSNumber {
                destPort = portNum.stringValue
            } else {
                destPort = ""
            }
            let processPath = meta["processPath"] as? String ?? ""
            let processName = meta["process"] as? String
                ?? (processPath.isEmpty ? "" : URL(fileURLWithPath: processPath).lastPathComponent)
            let rule = item["rule"] as? String ?? ""
            let rulePayload = item["rulePayload"] as? String ?? ""
            let chains = item["chains"] as? [String] ?? []
            let upload = (item["upload"] as? NSNumber)?.int64Value ?? 0
            let download = (item["download"] as? NSNumber)?.int64Value ?? 0
            let start = item["start"] as? String ?? ""

            return LiveConnection(
                id: id,
                network: network,
                host: host,
                destinationIP: destIP,
                destinationPort: destPort,
                processPath: processPath,
                processName: processName,
                rule: rule,
                rulePayload: rulePayload,
                chains: chains,
                uploadBytes: upload,
                downloadBytes: download,
                startTime: start
            )
        }

        return ConnectionsSnapshot(
            totalUpload: totalUpload,
            totalDownload: totalDownload,
            connections: parsed
        )
    }
}
