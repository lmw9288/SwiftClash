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
}

public enum SubscriptionFetcher {
    public static func fetch(from urlString: String) async throws -> FetchedSubscription {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw SubscriptionFetcherError.invalidURL(urlString)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("clash.meta/v1.18.0 SwiftClash/0.1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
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

        let infoHeader = http.value(forHTTPHeaderField: "Subscription-Userinfo")
            ?? http.value(forHTTPHeaderField: "subscription-userinfo")
        let info = SubscriptionInfo.parse(header: infoHeader)
        let suggestedName = parseSuggestedName(from: http, fallbackURL: url)

        return FetchedSubscription(
            yaml: normalized,
            suggestedName: suggestedName,
            subscriptionInfo: info
        )
    }

    private static func parseSuggestedName(from response: HTTPURLResponse, fallbackURL: URL) -> String? {
        if let disposition = response.value(forHTTPHeaderField: "Content-Disposition") {
            if let range = disposition.range(of: "filename*=UTF-8''", options: .caseInsensitive) {
                let raw = String(disposition[range.upperBound...]).split(separator: ";").first.map(String.init) ?? ""
                if let decoded = raw.removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines), !decoded.isEmpty {
                    return decoded.replacingOccurrences(of: ".yaml", with: "", options: .caseInsensitive)
                        .replacingOccurrences(of: ".yml", with: "", options: .caseInsensitive)
                }
            }
            if let range = disposition.range(of: "filename=", options: .caseInsensitive) {
                let raw = String(disposition[range.upperBound...])
                    .split(separator: ";").first.map(String.init) ?? ""
                let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                if !cleaned.isEmpty {
                    return cleaned.replacingOccurrences(of: ".yaml", with: "", options: .caseInsensitive)
                        .replacingOccurrences(of: ".yml", with: "", options: .caseInsensitive)
                }
            }
        }
        return fallbackURL.host
    }
}
