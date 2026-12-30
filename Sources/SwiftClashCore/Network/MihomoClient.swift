import Foundation

public enum MihomoClientError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(statusCode: Int, body: String)
    case decodingError(String)
    case invalidDelayResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的 API 地址: \(raw)"
        case .httpError(let statusCode, let body):
            return "Mihomo API 错误 (\(statusCode)): \(body)"
        case .decodingError(let message):
            return "解析响应失败: \(message)"
        case .invalidDelayResponse(let message):
            return "测速失败: \(message)"
        }
    }
}

public actor MihomoClient {
    public let host: String
    public let port: Int
    public let secret: String
    private let session: URLSession
    private let wsSession: URLSession
    private let decoder: JSONDecoder

    var webSocketResourceTimeout: TimeInterval {
        wsSession.configuration.timeoutIntervalForResource
    }

    var webSocketRequestTimeout: TimeInterval {
        wsSession.configuration.timeoutIntervalForRequest
    }

    public init(host: String = "127.0.0.1", port: Int, secret: String) {
        self.host = host
        self.port = port
        self.secret = secret
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 30
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: config)

        let wsConfig = URLSessionConfiguration.ephemeral
        wsConfig.timeoutIntervalForRequest = 60 * 60 * 24
        wsConfig.timeoutIntervalForResource = 0
        wsConfig.urlCache = nil
        wsConfig.connectionProxyDictionary = [:]
        self.wsSession = URLSession(configuration: wsConfig)

        self.decoder = JSONDecoder()
    }

    /// Encodes a proxy or group name safely for URL path segments, preserving UTF-8 bytes
    /// while escaping `/`, `?`, `&`, `#`, `%`, spaces, and control characters.
    public static func encodeProxyPathComponent(_ name: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/?&#%+[]@!$'()*,;=")
        let allowed = CharacterSet.urlPathAllowed.subtracting(disallowed)
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    private func makeHTTPURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        let raw = "http://\(host):\(port)\(path)"
        guard var components = URLComponents(string: raw) else {
            throw MihomoClientError.invalidURL(raw)
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw MihomoClientError.invalidURL(raw)
        }
        return url
    }

    private func makeWSURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        let raw = "ws://\(host):\(port)\(path)"
        guard var components = URLComponents(string: raw) else {
            throw MihomoClientError.invalidURL(raw)
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw MihomoClientError.invalidURL(raw)
        }
        return url
    }

    private func authorizedRequest(url: URL, method: String = "GET", body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MihomoClientError.httpError(statusCode: -1, body: "非 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw MihomoClientError.httpError(statusCode: http.statusCode, body: body)
        }
        return data
    }

    // MARK: - REST Endpoints

    public func fetchVersion() async throws -> MihomoVersion {
        let url = try makeHTTPURL(path: "/version")
        let data = try await send(authorizedRequest(url: url))
        return try decode(MihomoVersion.self, from: data)
    }

    public func fetchProxies() async throws -> [String: MihomoProxyNode] {
        let url = try makeHTTPURL(path: "/proxies")
        let data = try await send(authorizedRequest(url: url))
        return try decode(MihomoProxiesResponse.self, from: data).proxies
    }

    public func selectProxy(group: String, node: String) async throws {
        let encodedGroup = Self.encodeProxyPathComponent(group)
        let url = try makeHTTPURL(path: "/proxies/\(encodedGroup)")
        let payload = try JSONSerialization.data(withJSONObject: ["name": node])
        _ = try await send(authorizedRequest(url: url, method: "PUT", body: payload))
    }

    public func testProxyDelay(name: String, testURL: String, timeoutMs: Int) async throws -> Int {
        let encodedName = Self.encodeProxyPathComponent(name)
        let url = try makeHTTPURL(
            path: "/proxies/\(encodedName)/delay",
            queryItems: [
                URLQueryItem(name: "timeout", value: String(timeoutMs)),
                URLQueryItem(name: "url", value: testURL)
            ]
        )
        let data = try await send(authorizedRequest(url: url))
        let result = try decode(MihomoDelayResponse.self, from: data)
        if let delay = result.delay, delay > 0 {
            return delay
        }
        throw MihomoClientError.invalidDelayResponse(result.message ?? "超时或不可达")
    }

    /// Runs latency tests for a group of node names with bounded concurrency.
    public func testGroupDelays(
        names: [String],
        testURL: String,
        timeoutMs: Int,
        maxConcurrency: Int = 8
    ) async -> [String: Int] {
        var results: [String: Int] = [:]
        guard !names.isEmpty else { return results }

        let limit = max(1, maxConcurrency)
        var index = 0

        await withTaskGroup(of: (String, Int?).self) { group in
            let initialCount = min(limit, names.count)
            while index < initialCount {
                let name = names[index]
                index += 1
                group.addTask {
                    let delay = try? await self.testProxyDelay(name: name, testURL: testURL, timeoutMs: timeoutMs)
                    return (name, delay)
                }
            }

            while let (name, delay) = await group.next() {
                if let delay {
                    results[name] = delay
                } else {
                    results[name] = -1
                }
                if index < names.count {
                    let nextName = names[index]
                    index += 1
                    group.addTask {
                        let nextDelay = try? await self.testProxyDelay(name: nextName, testURL: testURL, timeoutMs: timeoutMs)
                        return (nextName, nextDelay)
                    }
                }
            }
        }

        return results
    }

    public func fetchRules() async throws -> [MihomoRuleItem] {
        let url = try makeHTTPURL(path: "/rules")
        let data = try await send(authorizedRequest(url: url))
        return try decode(MihomoRulesResponse.self, from: data).rules
    }

    public func fetchConfigs() async throws -> MihomoRuntimeConfig {
        let url = try makeHTTPURL(path: "/configs")
        let data = try await send(authorizedRequest(url: url))
        return try decode(MihomoRuntimeConfig.self, from: data)
    }

    public func patchMode(_ mode: ProxyMode) async throws {
        let url = try makeHTTPURL(path: "/configs")
        let payload = try JSONSerialization.data(withJSONObject: ["mode": mode.rawValue])
        _ = try await send(authorizedRequest(url: url, method: "PATCH", body: payload))
    }

    public func patchMixedPort(_ port: Int) async throws {
        let url = try makeHTTPURL(path: "/configs")
        let payload = try JSONSerialization.data(withJSONObject: ["mixed-port": port])
        _ = try await send(authorizedRequest(url: url, method: "PATCH", body: payload))
    }

    public func disableListeners() async throws {
        let url = try makeHTTPURL(path: "/configs")
        let body: [String: Any] = [
            "mixed-port": 0,
            "tun": ["enable": false]
        ]
        let payload = try JSONSerialization.data(withJSONObject: body)
        _ = try await send(authorizedRequest(url: url, method: "PATCH", body: payload))
    }

    public func restartCore() async throws {
        let url = try makeHTTPURL(path: "/restart")
        let payload = Data("{}".utf8)
        _ = try await send(authorizedRequest(url: url, method: "POST", body: payload))
    }

    public func reloadConfig(path: String) async throws {
        let url = try makeHTTPURL(
            path: "/configs",
            queryItems: [URLQueryItem(name: "force", value: "true")]
        )
        let payload = try JSONSerialization.data(withJSONObject: ["path": path])
        _ = try await send(authorizedRequest(url: url, method: "PUT", body: payload))
    }

    public func reloadConfig(payload yaml: String) async throws {
        let url = try makeHTTPURL(
            path: "/configs",
            queryItems: [URLQueryItem(name: "force", value: "true")]
        )
        let payload = try JSONSerialization.data(withJSONObject: ["path": "", "payload": yaml])
        _ = try await send(authorizedRequest(url: url, method: "PUT", body: payload))
    }

    public func fetchConnections() async throws -> [MihomoConnection] {
        let url = try makeHTTPURL(path: "/connections")
        let data = try await send(authorizedRequest(url: url))
        return try decode(MihomoConnectionsSnapshot.self, from: data).connections ?? []
    }

    public func closeConnection(id: String) async throws {
        let encoded = Self.encodeProxyPathComponent(id)
        let url = try makeHTTPURL(path: "/connections/\(encoded)")
        _ = try await send(authorizedRequest(url: url, method: "DELETE"))
    }

    public func closeAllConnections() async throws {
        let url = try makeHTTPURL(path: "/connections")
        _ = try await send(authorizedRequest(url: url, method: "DELETE"))
    }

    // MARK: - WebSocket Streams

    public func trafficStream() -> AsyncStream<MihomoTraffic> {
        makeWebSocketStream(path: "/traffic", queryItems: [])
    }

    public func connectionsStream() -> AsyncStream<MihomoConnectionsSnapshot> {
        makeWebSocketStream(path: "/connections", queryItems: [])
    }

    public func logsStream(level: LogLevel = .debug) -> AsyncStream<MihomoLogEntry> {
        makeWebSocketStream(
            path: "/logs",
            queryItems: [URLQueryItem(name: "level", value: level.rawValue)]
        )
    }

    private func makeWebSocketStream<T: Decodable & Sendable>(
        path: String,
        queryItems: [URLQueryItem]
    ) -> AsyncStream<T> {
        AsyncStream { continuation in
            let wsBox = WebSocketTaskBox()
            let task = Task {
                guard let url = try? self.makeWSURL(path: path, queryItems: queryItems) else {
                    continuation.finish()
                    return
                }
                let req = self.authorizedRequest(url: url)
                let wsDecoder = JSONDecoder()
                var backoffMs: Int = 500

                while !Task.isCancelled {
                    let wsTask = self.wsSession.webSocketTask(with: req)
                    wsTask.maximumMessageSize = 16 * 1024 * 1024
                    wsBox.set(wsTask)
                    wsTask.resume()

                    await withTaskCancellationHandler {
                        while !Task.isCancelled {
                            do {
                                let message = try await wsTask.receive()
                                backoffMs = 500
                                let data: Data
                                switch message {
                                case .string(let text):
                                    data = Data(text.utf8)
                                case .data(let raw):
                                    data = raw
                                @unknown default:
                                    continue
                                }
                                if let decoded = try? wsDecoder.decode(T.self, from: data) {
                                    continuation.yield(decoded)
                                }
                            } catch {
                                break
                            }
                        }
                    } onCancel: {
                        wsTask.cancel(with: .goingAway, reason: nil)
                    }

                    wsTask.cancel(with: .normalClosure, reason: nil)
                    wsBox.clear(ifMatching: wsTask)

                    guard !Task.isCancelled else { break }
                    try? await Task.sleep(for: .milliseconds(backoffMs))
                    backoffMs = min(3000, backoffMs * 2)
                }

                continuation.finish()
            }

            continuation.onTermination = { @Sendable _ in
                wsBox.cancelCurrent()
                task.cancel()
            }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(type, from: data)
        } catch {
            throw MihomoClientError.decodingError(error.localizedDescription)
        }
    }
}

private final class WebSocketTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: URLSessionWebSocketTask?

    func set(_ task: URLSessionWebSocketTask) {
        lock.lock()
        current = task
        lock.unlock()
    }

    func clear(ifMatching task: URLSessionWebSocketTask) {
        lock.lock()
        if current === task {
            current = nil
        }
        lock.unlock()
    }

    func cancelCurrent() {
        lock.lock()
        let task = current
        current = nil
        lock.unlock()
        task?.cancel(with: .goingAway, reason: nil)
    }
}
