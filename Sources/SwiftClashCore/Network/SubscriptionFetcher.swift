import Foundation

public enum SubscriptionFetcherError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(Int)
    case emptyContent
    case notYAML

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "无效的订阅链接: \(raw)"
        case .httpError(let code):
            return "下载订阅失败，HTTP 状态码: \(code)"
        case .emptyContent:
            return "订阅内容为空"
        case .notYAML:
            return "返回内容不是有效的 Clash/Mihomo YAML 配置"
        }
    }
}

public struct FetchedSubscription: Sendable {
    public let yaml: String
    public let suggestedName: String?
    public let subscriptionInfo: SubscriptionInfo?
    public let updateIntervalHours: Int?
    public let summary: SubscriptionSummary

    public init(
        yaml: String,
        suggestedName: String?,
        subscriptionInfo: SubscriptionInfo?,
        updateIntervalHours: Int? = nil,
        summary: SubscriptionSummary = .empty
    ) {
        self.yaml = yaml
        self.suggestedName = suggestedName
        self.subscriptionInfo = subscriptionInfo
        self.updateIntervalHours = updateIntervalHours
        self.summary = summary
    }
}

public struct SubscriptionSummary: Equatable, Sendable {
    public let nodeCount: Int
    public let groupCount: Int
    public let ruleCount: Int
    public let hasProxyProviders: Bool

    public static let empty = SubscriptionSummary(
        nodeCount: 0,
        groupCount: 0,
        ruleCount: 0,
        hasProxyProviders: false
    )

    public var isUsableConfig: Bool {
        nodeCount > 0 || hasProxyProviders || groupCount > 0
    }

    /// Lightweight line-based scan of top-level Clash YAML sections.
    public static func inspect(_ yaml: String) -> SubscriptionSummary {
        enum Section {
            case none, proxies, groups, rules, providers
        }

        var section: Section = .none
        var nodeCount = 0
        var groupCount = 0
        var ruleCount = 0
        var hasProxyProviders = false

        for rawLine in yaml.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" }).count
            if leadingSpaces == 0 && !trimmed.hasPrefix("-") {
                switch trimmed.lowercased() {
                case "proxies:":
                    section = .proxies
                case "proxy-groups:":
                    section = .groups
                case "rules:":
                    section = .rules
                case "proxy-providers:":
                    section = .providers
                    hasProxyProviders = true
                default:
                    if trimmed.contains(":") {
                        section = .none
                    }
                }
                continue
            }

            if trimmed.hasPrefix("-") {
                switch section {
                case .proxies:
                    // Count only top-level list items (0..4 spaces) to avoid nested fields.
                    if leadingSpaces <= 4 { nodeCount += 1 }
                case .groups:
                    if leadingSpaces <= 4 { groupCount += 1 }
                case .rules:
                    if leadingSpaces <= 4 { ruleCount += 1 }
                case .providers, .none:
                    break
                }
            }
        }

        return SubscriptionSummary(
            nodeCount: nodeCount,
            groupCount: groupCount,
            ruleCount: ruleCount,
            hasProxyProviders: hasProxyProviders
        )
    }
}

public enum SubscriptionFetcher {
    public static func fetch(from urlString: String, proxyPort: Int? = nil) async throws -> FetchedSubscription {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw SubscriptionFetcherError.invalidURL(urlString)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("clash.meta/v1.18.0 SwiftClash/0.1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        if let proxyPort, (1...65535).contains(proxyPort) {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 25
            config.connectionProxyDictionary = [
                "HTTPEnable": 1,
                "HTTPProxy": "127.0.0.1",
                "HTTPPort": proxyPort,
                "HTTPSEnable": 1,
                "HTTPSProxy": "127.0.0.1",
                "HTTPSPort": proxyPort
            ]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            (data, response) = try await session.data(for: request)
        } else {
            (data, response) = try await URLSession.shared.data(for: request)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SubscriptionFetcherError.httpError(-1)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SubscriptionFetcherError.httpError(http.statusCode)
        }

        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw SubscriptionFetcherError.emptyContent
        }

        let normalized = ConfigCompiler.stripBOMAndNormalize(text)
        let stripped = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            throw SubscriptionFetcherError.emptyContent
        }

        // Sanity check: avoid saving HTML error pages as profiles.
        let lowerPrefix = stripped.prefix(200).lowercased()
        if lowerPrefix.hasPrefix("<!doctype html") || lowerPrefix.hasPrefix("<html") {
            throw SubscriptionFetcherError.notYAML
        }

        let summary = SubscriptionSummary.inspect(normalized)
        guard summary.isUsableConfig else {
            throw SubscriptionFetcherError.notYAML
        }

        let infoHeader = http.value(forHTTPHeaderField: "Subscription-Userinfo")
            ?? http.value(forHTTPHeaderField: "subscription-userinfo")
        let info = SubscriptionInfo.parse(header: infoHeader)
        let updateIntervalHours = parseUpdateIntervalHours(from: http)
        let suggestedName = parseSuggestedName(from: http, fallbackURL: url)

        return FetchedSubscription(
            yaml: normalized,
            suggestedName: suggestedName,
            subscriptionInfo: info,
            updateIntervalHours: updateIntervalHours,
            summary: summary
        )
    }

    public static func parseUpdateIntervalHours(from response: HTTPURLResponse) -> Int? {
        let raw = response.value(forHTTPHeaderField: "profile-update-interval")
            ?? response.value(forHTTPHeaderField: "Profile-Update-Interval")
        guard let raw else { return nil }
        let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        return (value ?? 0) > 0 ? value : nil
    }

    public static func parseSuggestedName(from response: HTTPURLResponse, fallbackURL: URL) -> String? {
        if let disposition = response.value(forHTTPHeaderField: "Content-Disposition") {
            if let range = disposition.range(of: "filename*=UTF-8''", options: .caseInsensitive) {
                let raw = String(disposition[range.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
                if let decoded = raw.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines), !decoded.isEmpty {
                    return stripYAMLExtension(decoded)
                }
            }
            if let range = disposition.range(of: "filename=", options: .caseInsensitive) {
                let raw = String(disposition[range.upperBound...])
                    .split(separator: ";").first.map(String.init) ?? ""
                let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !cleaned.isEmpty {
                    return stripYAMLExtension(cleaned)
                }
            }
        }
        if let fragment = fallbackURL.fragment?.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fragment.isEmpty {
            return stripYAMLExtension(fragment)
        }
        return fallbackURL.host
    }

    private static func stripYAMLExtension(_ value: String) -> String {
        value
            .replacingOccurrences(of: ".yaml", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".yml", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
