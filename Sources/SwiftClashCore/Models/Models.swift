import Foundation

// MARK: - Outbound Mode & Runtime Enums

public enum ProxyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case rule
    case global
    case direct

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rule: return "规则"
        case .global: return "全局"
        case .direct: return "直连"
        }
    }

    public var systemImage: String {
        switch self {
        case .rule: return "point.topleft.down.curvedto.point.bottomright.up"
        case .global: return "globe"
        case .direct: return "arrow.right.circle"
        }
    }
}

public enum TunStack: String, Codable, CaseIterable, Identifiable, Sendable {
    case gvisor
    case system
    case mixed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gvisor: return "gVisor (推荐)"
        case .system: return "System"
        case .mixed: return "Mixed"
        }
    }
}

public enum DnsMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fakeIP = "fake-ip"
    case redirHost = "redir-host"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fakeIP: return "Fake-IP (推荐)"
        case .redirHost: return "Redir-Host"
        }
    }
}

public enum LogLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case debug
    case info
    case warning
    case error
    case silent

    public var id: String { rawValue }

    public var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        case .silent: return 4
        }
    }
}

// MARK: - Subscription & Profile

public struct SubscriptionInfo: Codable, Equatable, Sendable {
    public var upload: Int64
    public var download: Int64
    public var total: Int64
    public var expire: Int64?

    public init(upload: Int64 = 0, download: Int64 = 0, total: Int64 = 0, expire: Int64? = nil) {
        self.upload = upload
        self.download = download
        self.total = total
        self.expire = expire
    }

    public var used: Int64 {
        max(0, upload) + max(0, download)
    }

    public var remaining: Int64 {
        max(0, total - used)
    }

    public var usageRatio: Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(used) / Double(total)))
    }

    public var expireDate: Date? {
        guard let expire, expire > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(expire))
    }

    public func daysUntilExpire(from referenceDate: Date = Date()) -> Int? {
        guard let expireDate else { return nil }
        let seconds = expireDate.timeIntervalSince(referenceDate)
        return Int(ceil(seconds / 86_400))
    }

    /// Parses Clash `Subscription-Userinfo` header, e.g.
    /// `upload=1234; download=5678; total=99999; expire=1735689600`
    public static func parse(header: String?) -> SubscriptionInfo? {
        guard let header, !header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        var upload: Int64?
        var download: Int64?
        var total: Int64?
        var expire: Int64?

        for pair in header.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawValue = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let intValue = Int64(rawValue) else { continue }

            switch key {
            case "upload": upload = intValue
            case "download": download = intValue
            case "total": total = intValue
            case "expire": expire = intValue
            default: break
            }
        }

        guard upload != nil || download != nil || total != nil || expire != nil else {
            return nil
        }

        return SubscriptionInfo(
            upload: upload ?? 0,
            download: download ?? 0,
            total: total ?? 0,
            expire: expire
        )
    }
}

public struct Profile: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var url: String?
    public var updatedAt: Date
    public var subscriptionInfo: SubscriptionInfo?
    public var localFileName: String
    public var nodeCount: Int?
    public var groupCount: Int?
    public var ruleCount: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        url: String? = nil,
        updatedAt: Date = Date(),
        subscriptionInfo: SubscriptionInfo? = nil,
        localFileName: String? = nil,
        nodeCount: Int? = nil,
        groupCount: Int? = nil,
        ruleCount: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.updatedAt = updatedAt
        self.subscriptionInfo = subscriptionInfo
        self.localFileName = localFileName ?? "\(id.uuidString).yaml"
        self.nodeCount = nodeCount
        self.groupCount = groupCount
        self.ruleCount = ruleCount
    }

    public var isRemote: Bool {
        guard let url else { return false }
        return !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: - Custom Rules

public enum CustomRuleType: String, Codable, CaseIterable, Identifiable, Sendable {
    case domainSuffix = "DOMAIN-SUFFIX"
    case domain = "DOMAIN"
    case domainKeyword = "DOMAIN-KEYWORD"
    case ipCIDR = "IP-CIDR"
    case processName = "PROCESS-NAME"
    case geoIP = "GEOIP"
    case raw = "RAW"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .domainSuffix: return "域名后缀"
        case .domain: return "完整域名"
        case .domainKeyword: return "域名关键词"
        case .ipCIDR: return "IP 段"
        case .processName: return "进程名"
        case .geoIP: return "GeoIP"
        case .raw: return "完整规则"
        }
    }

    public var supportsNoResolve: Bool {
        self == .ipCIDR || self == .geoIP
    }
}

public struct CustomRule: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var enabled: Bool
    public var type: CustomRuleType
    public var payload: String
    public var target: String
    public var noResolve: Bool

    public init(
        id: UUID = UUID(),
        enabled: Bool = true,
        type: CustomRuleType,
        payload: String,
        target: String,
        noResolve: Bool = false
    ) {
        self.id = id
        self.enabled = enabled
        self.type = type
        self.payload = payload
        self.target = target
        self.noResolve = noResolve
    }

    public var formattedRule: String {
        let trimmedPayload = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if type == .raw {
            return trimmedPayload
        }
        let trimmedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if noResolve && type.supportsNoResolve {
            return "\(type.rawValue),\(trimmedPayload),\(trimmedTarget),no-resolve"
        }
        return "\(type.rawValue),\(trimmedPayload),\(trimmedTarget)"
    }
}

// MARK: - App Settings & Persisted State

public enum ProxyViewStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case grid

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "紧凑列表"
        case .grid: return "卡片网格"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var mixedPort: Int
    public var allowLan: Bool
    public var ipv6: Bool
    public var mode: ProxyMode
    public var logLevel: LogLevel
    public var systemProxyEnabled: Bool
    public var proxyGuardEnabled: Bool
    public var privilegedCoreEnabled: Bool
    public var tunEnabled: Bool
    public var tunStack: TunStack
    public var dnsMode: DnsMode
    public var bypassDomains: [String]
    public var showSpeedInMenuBar: Bool
    public var autoRefreshOnWake: Bool
    public var closeConnectionsOnProxySwitch: Bool
    public var favoriteProxies: [String]
    public var recentProxies: [String]
    public var profileAutoUpdateHours: Int
    public var silentLaunch: Bool
    public var showInDock: Bool
    public var hideInfoNodes: Bool
    public var sortProxiesByDelay: Bool
    public var hideTimedOutProxies: Bool
    public var proxyViewStyle: ProxyViewStyle
    public var hideReadOnlyGroups: Bool
    public var autoFailoverEnabled: Bool
    public var globalHotkeysEnabled: Bool
    public var customMihomoPath: String
    public var delayTestURL: String
    public var delayTestTimeoutMs: Int

    public static let defaultBypassDomains: [String] = [
        "127.0.0.1",
        "localhost",
        "*.local",
        "169.254.0.0/16",
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "*.apple.com",
        "*.icloud.com"
    ]

    public init(
        mixedPort: Int = 7897,
        allowLan: Bool = false,
        ipv6: Bool = false,
        mode: ProxyMode = .rule,
        logLevel: LogLevel = .info,
        systemProxyEnabled: Bool = false,
        proxyGuardEnabled: Bool = true,
        privilegedCoreEnabled: Bool = false,
        tunEnabled: Bool = false,
        tunStack: TunStack = .gvisor,
        dnsMode: DnsMode = .fakeIP,
        bypassDomains: [String] = AppSettings.defaultBypassDomains,
        showSpeedInMenuBar: Bool = false,
        autoRefreshOnWake: Bool = true,
        closeConnectionsOnProxySwitch: Bool = true,
        favoriteProxies: [String] = [],
        recentProxies: [String] = [],
        profileAutoUpdateHours: Int = 0,
        silentLaunch: Bool = false,
        showInDock: Bool = false,
        hideInfoNodes: Bool = true,
        sortProxiesByDelay: Bool = false,
        hideTimedOutProxies: Bool = false,
        proxyViewStyle: ProxyViewStyle = .compact,
        hideReadOnlyGroups: Bool = false,
        autoFailoverEnabled: Bool = false,
        globalHotkeysEnabled: Bool = true,
        customMihomoPath: String = "",
        delayTestURL: String = "https://www.gstatic.com/generate_204",
        delayTestTimeoutMs: Int = 5000
    ) {
        self.mixedPort = mixedPort
        self.allowLan = allowLan
        self.ipv6 = ipv6
        self.mode = mode
        self.logLevel = logLevel
        self.systemProxyEnabled = systemProxyEnabled
        self.proxyGuardEnabled = proxyGuardEnabled
        self.privilegedCoreEnabled = privilegedCoreEnabled
        self.tunEnabled = tunEnabled
        self.tunStack = tunStack
        self.dnsMode = dnsMode
        self.bypassDomains = bypassDomains
        self.showSpeedInMenuBar = showSpeedInMenuBar
        self.autoRefreshOnWake = autoRefreshOnWake
        self.closeConnectionsOnProxySwitch = closeConnectionsOnProxySwitch
        self.favoriteProxies = favoriteProxies
        self.recentProxies = recentProxies
        self.profileAutoUpdateHours = profileAutoUpdateHours
        self.silentLaunch = silentLaunch
        self.showInDock = showInDock
        self.hideInfoNodes = hideInfoNodes
        self.sortProxiesByDelay = sortProxiesByDelay
        self.hideTimedOutProxies = hideTimedOutProxies
        self.proxyViewStyle = proxyViewStyle
        self.hideReadOnlyGroups = hideReadOnlyGroups
        self.autoFailoverEnabled = autoFailoverEnabled
        self.globalHotkeysEnabled = globalHotkeysEnabled
        self.customMihomoPath = customMihomoPath
        self.delayTestURL = delayTestURL
        self.delayTestTimeoutMs = delayTestTimeoutMs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mixedPort = try c.decodeIfPresent(Int.self, forKey: .mixedPort) ?? 7897
        self.allowLan = try c.decodeIfPresent(Bool.self, forKey: .allowLan) ?? false
        self.ipv6 = try c.decodeIfPresent(Bool.self, forKey: .ipv6) ?? false
        self.mode = try c.decodeIfPresent(ProxyMode.self, forKey: .mode) ?? .rule
        self.logLevel = try c.decodeIfPresent(LogLevel.self, forKey: .logLevel) ?? .info
        self.systemProxyEnabled = try c.decodeIfPresent(Bool.self, forKey: .systemProxyEnabled) ?? false
        self.proxyGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .proxyGuardEnabled) ?? true
        self.privilegedCoreEnabled = try c.decodeIfPresent(Bool.self, forKey: .privilegedCoreEnabled) ?? false
        self.tunEnabled = try c.decodeIfPresent(Bool.self, forKey: .tunEnabled) ?? false
        self.tunStack = try c.decodeIfPresent(TunStack.self, forKey: .tunStack) ?? .gvisor
        self.dnsMode = try c.decodeIfPresent(DnsMode.self, forKey: .dnsMode) ?? .fakeIP
        self.bypassDomains = try c.decodeIfPresent([String].self, forKey: .bypassDomains) ?? AppSettings.defaultBypassDomains
        self.showSpeedInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showSpeedInMenuBar) ?? false
        self.autoRefreshOnWake = try c.decodeIfPresent(Bool.self, forKey: .autoRefreshOnWake) ?? true
        self.closeConnectionsOnProxySwitch = try c.decodeIfPresent(Bool.self, forKey: .closeConnectionsOnProxySwitch) ?? true
        self.favoriteProxies = try c.decodeIfPresent([String].self, forKey: .favoriteProxies) ?? []
        self.recentProxies = try c.decodeIfPresent([String].self, forKey: .recentProxies) ?? []
        self.profileAutoUpdateHours = try c.decodeIfPresent(Int.self, forKey: .profileAutoUpdateHours) ?? 0
        self.silentLaunch = try c.decodeIfPresent(Bool.self, forKey: .silentLaunch) ?? false
        self.showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? false
        self.hideInfoNodes = try c.decodeIfPresent(Bool.self, forKey: .hideInfoNodes) ?? true
        self.sortProxiesByDelay = try c.decodeIfPresent(Bool.self, forKey: .sortProxiesByDelay) ?? false
        self.hideTimedOutProxies = try c.decodeIfPresent(Bool.self, forKey: .hideTimedOutProxies) ?? false
        self.proxyViewStyle = try c.decodeIfPresent(ProxyViewStyle.self, forKey: .proxyViewStyle) ?? .compact
        self.hideReadOnlyGroups = try c.decodeIfPresent(Bool.self, forKey: .hideReadOnlyGroups) ?? false
        self.autoFailoverEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoFailoverEnabled) ?? false
        self.globalHotkeysEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalHotkeysEnabled) ?? true
        self.customMihomoPath = try c.decodeIfPresent(String.self, forKey: .customMihomoPath) ?? ""
        self.delayTestURL = try c.decodeIfPresent(String.self, forKey: .delayTestURL) ?? "https://www.gstatic.com/generate_204"
        self.delayTestTimeoutMs = try c.decodeIfPresent(Int.self, forKey: .delayTestTimeoutMs) ?? 5000
    }
}

public enum CustomProxyGroupType: String, Codable, CaseIterable, Identifiable, Sendable {
    case select
    case urlTest = "url-test"
    case fallback

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .select: return "手动选择 (select)"
        case .urlTest: return "自动测速 (url-test)"
        case .fallback: return "故障转移 (fallback)"
        }
    }
}

public struct CustomProxyGroup: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var enabled: Bool
    public var name: String
    public var type: CustomProxyGroupType
    public var proxies: [String]
    public var testURL: String
    public var interval: Int

    public init(
        id: UUID = UUID(),
        enabled: Bool = true,
        name: String,
        type: CustomProxyGroupType = .select,
        proxies: [String] = [],
        testURL: String = "https://www.gstatic.com/generate_204",
        interval: Int = 300
    ) {
        self.id = id
        self.enabled = enabled
        self.name = name
        self.type = type
        self.proxies = proxies
        self.testURL = testURL
        self.interval = interval
    }
}

public enum ProfileAutoUpdateInterval: Int, Codable, CaseIterable, Identifiable, Sendable {
    case disabled = 0
    case every6Hours = 6
    case every12Hours = 12
    case every24Hours = 24

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: return "关闭"
        case .every6Hours: return "每 6 小时"
        case .every12Hours: return "每 12 小时"
        case .every24Hours: return "每 24 小时"
        }
    }
}

public struct AppPersistedState: Codable, Equatable, Sendable {
    public var profiles: [Profile]
    public var activeProfileId: UUID?
    public var customRules: [CustomRule]
    public var customProxyGroups: [CustomProxyGroup]
    public var rawOverrideYAML: String
    public var settings: AppSettings
    public var systemProxyWasActiveByUs: Bool

    public init(
        profiles: [Profile] = [],
        activeProfileId: UUID? = nil,
        customRules: [CustomRule] = [],
        customProxyGroups: [CustomProxyGroup] = [],
        rawOverrideYAML: String = "",
        settings: AppSettings = AppSettings(),
        systemProxyWasActiveByUs: Bool = false
    ) {
        self.profiles = profiles
        self.activeProfileId = activeProfileId
        self.customRules = customRules
        self.customProxyGroups = customProxyGroups
        self.rawOverrideYAML = rawOverrideYAML
        self.settings = settings
        self.systemProxyWasActiveByUs = systemProxyWasActiveByUs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        self.activeProfileId = try c.decodeIfPresent(UUID.self, forKey: .activeProfileId)
        self.customRules = try c.decodeIfPresent([CustomRule].self, forKey: .customRules) ?? []
        self.customProxyGroups = try c.decodeIfPresent([CustomProxyGroup].self, forKey: .customProxyGroups) ?? []
        self.rawOverrideYAML = try c.decodeIfPresent(String.self, forKey: .rawOverrideYAML) ?? ""
        self.settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        self.systemProxyWasActiveByUs = try c.decodeIfPresent(Bool.self, forKey: .systemProxyWasActiveByUs) ?? false
    }
}

// MARK: - Mihomo API DTOs

public struct MihomoVersion: Codable, Equatable, Sendable {
    public let meta: Bool?
    public let version: String

    public init(meta: Bool? = nil, version: String) {
        self.meta = meta
        self.version = version
    }
}

public struct MihomoProxiesResponse: Codable, Equatable, Sendable {
    public let proxies: [String: MihomoProxyNode]

    public init(proxies: [String: MihomoProxyNode]) {
        self.proxies = proxies
    }
}

public struct MihomoDelayHistory: Codable, Equatable, Sendable {
    public let time: String?
    public let delay: Int

    public init(time: String? = nil, delay: Int) {
        self.time = time
        self.delay = delay
    }
}

public struct MihomoProxyNode: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }

    public let name: String
    public let type: String
    public let udp: Bool?
    public let now: String?
    public let all: [String]?
    public let history: [MihomoDelayHistory]?
    public let alive: Bool?

    public init(
        name: String,
        type: String,
        udp: Bool? = nil,
        now: String? = nil,
        all: [String]? = nil,
        history: [MihomoDelayHistory]? = nil,
        alive: Bool? = nil
    ) {
        self.name = name
        self.type = type
        self.udp = udp
        self.now = now
        self.all = all
        self.history = history
        self.alive = alive
    }

    public var isGroup: Bool {
        if let all, !all.isEmpty { return true }
        let lower = type.lowercased()
        return ["selector", "urltest", "fallback", "loadbalance", "relay"].contains(lower)
    }

    public var isSelectable: Bool {
        type.lowercased() == "selector"
    }

    public var latestDelay: Int? {
        guard let last = history?.last?.delay, last > 0 else { return nil }
        return last
    }
}

public enum ProxyRegion: String, CaseIterable, Identifiable, Sendable {
    case hongKong
    case singapore
    case japan
    case taiwan
    case unitedStates
    case korea
    case europe
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hongKong: return "香港"
        case .singapore: return "新加坡"
        case .japan: return "日本"
        case .taiwan: return "台湾"
        case .unitedStates: return "美国"
        case .korea: return "韩国"
        case .europe: return "欧洲"
        case .other: return "其他"
        }
    }

    public var flag: String {
        switch self {
        case .hongKong: return "🇭🇰"
        case .singapore: return "🇸🇬"
        case .japan: return "🇯🇵"
        case .taiwan: return "🌏"
        case .unitedStates: return "🇺🇸"
        case .korea: return "🇰🇷"
        case .europe: return "🇪🇺"
        case .other: return "🌐"
        }
    }
}

public enum ProxyNodeClassifier {
    private static let infoKeywords: [String] = [
        "剩余流量",
        "套餐到期",
        "距离下次重置",
        "重置剩余",
        "流量重置",
        "过期时间",
        "去官网",
        "更新软件",
        "更新一次订阅",
        "最新网址",
        "失联",
        "公告",
        "通知",
        "expire",
        "traffic",
        "remaining"
    ]

    /// Detects airport status/banner pseudo-nodes (traffic, expiry, announcements)
    /// so they can be hidden from lists and skipped during speed tests.
    public static func isInfoNode(_ name: String) -> Bool {
        let lower = name.lowercased()
        return infoKeywords.contains { lower.contains($0) }
    }
}

public enum ProxyRegionClassifier {
    private static let patterns: [(ProxyRegion, [String], [String])] = [
        // (region, substring tokens [CN/flags/full English], word-boundary ISO tokens)
        (.hongKong, ["🇭🇰", "香港", "hong kong", "hongkong"], ["hk"]),
        (.singapore, ["🇸🇬", "新加坡", "狮城", "singapore"], ["sg"]),
        (.japan, ["🇯🇵", "日本", "东京", "大阪", "tokyo", "osaka", "japan"], ["jp"]),
        (.taiwan, ["🇹🇼", "台湾", "台北", "高雄", "taiwan", "taipei"], ["tw"]),
        (.unitedStates, ["🇺🇸", "美国", "洛杉矶", "圣克拉拉", "圣何塞", "凤凰城", "西雅图", "纽约", "芝加哥", "硅谷", "达拉斯", "united states", "los angeles", "san jose", "seattle", "phoenix", "silicon valley", "new york"], ["us", "usa"]),
        (.korea, ["🇰🇷", "韩国", "首尔", "korea", "seoul"], ["kr"]),
        (.europe, ["🇬🇧", "🇩🇪", "🇫🇷", "🇳🇱", "🇪🇺", "英国", "伦敦", "德国", "法兰克福", "法国", "巴黎", "荷兰", "阿姆斯特丹", "瑞士", "欧洲", "united kingdom", "london", "germany", "frankfurt", "france", "paris", "netherlands", "amsterdam", "europe"], ["uk", "de", "fr", "nl"])
    ]

    public static func classify(_ name: String) -> ProxyRegion {
        let lower = name.lowercased()
        let tokens = Set(
            lower.split { ch in
                !(ch.isASCII && (ch.isLetter || ch.isNumber))
            }
            .map(String.init)
        )

        for (region, substrings, isoTokens) in patterns {
            if substrings.contains(where: { lower.contains($0) }) {
                return region
            }
            if isoTokens.contains(where: { tokens.contains($0) }) {
                return region
            }
        }
        return .other
    }

    /// Formats a node name with its region flag when identifiable, avoiding
    /// generic globe icons on built-in/group names and duplicate flags.
    public static func displayNameWithFlag(_ name: String) -> String {
        let region = classify(name)
        guard region != .other else { return name }
        if name.contains(region.flag) { return name }
        if let first = name.unicodeScalars.first, (0x1F1E6...0x1F1FF).contains(first.value) {
            return name
        }
        return "\(region.flag) \(name)"
    }
}

public enum ProxyChainResolver {
    public static func resolveSelectionChain(
        for groupName: String,
        in nodes: [String: MihomoProxyNode],
        maxDepth: Int = 10
    ) -> [String] {
        var chain: [String] = []
        var visited: Set<String> = [groupName]
        var current = nodes[groupName]?.now

        while let next = current, !next.isEmpty, chain.count < maxDepth {
            if visited.contains(next) { break }
            visited.insert(next)
            chain.append(next)
            guard let nextNode = nodes[next], nextNode.isGroup else { break }
            current = nextNode.now
        }
        return chain
    }

    public static func resolveLeafNode(
        for name: String,
        in nodes: [String: MihomoProxyNode],
        maxDepth: Int = 10
    ) -> MihomoProxyNode? {
        guard let initial = nodes[name] else { return nil }
        guard initial.isGroup else { return initial }
        let chain = resolveSelectionChain(for: name, in: nodes, maxDepth: maxDepth)
        guard let leafName = chain.last else { return initial }
        return nodes[leafName]
    }
}

public struct RuleMatchResult: Equatable, Sendable {
    public let host: String
    public let rule: MihomoRuleItem
    public let exitChain: [String]
    public let hasUncertainRuleSet: Bool

    public init(host: String, rule: MihomoRuleItem, exitChain: [String], hasUncertainRuleSet: Bool) {
        self.host = host
        self.rule = rule
        self.exitChain = exitChain
        self.hasUncertainRuleSet = hasUncertainRuleSet
    }
}

public enum RuleTester {
    public static func normalizeHost(_ input: String) -> String {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }
        if trimmed.contains("://"), let url = URL(string: trimmed), let host = url.host, !host.isEmpty {
            return host.lowercased()
        }
        // Strip path/query/fragment if user pasted e.g. "github.com/org/repo"
        if let slash = trimmed.firstIndex(of: "/") {
            trimmed = String(trimmed[..<slash])
        }
        if let q = trimmed.firstIndex(of: "?") {
            trimmed = String(trimmed[..<q])
        }
        if let hash = trimmed.firstIndex(of: "#") {
            trimmed = String(trimmed[..<hash])
        }
        // Strip port on IPv4/domain (skip bare IPv6 literals)
        if trimmed.filter({ $0 == ":" }).count == 1, let colon = trimmed.firstIndex(of: ":") {
            trimmed = String(trimmed[..<colon])
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func evaluate(
        query: String,
        processName: String = "",
        rules: [MihomoRuleItem],
        nodes: [String: MihomoProxyNode]
    ) -> RuleMatchResult? {
        let host = normalizeHost(query)
        let proc = processName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty || !proc.isEmpty else { return nil }

        let ipv4 = parseIPv4(host)
        var sawUncertainRuleSet = false

        for rule in rules {
            let type = rule.type.uppercased()
            let payload = rule.payload.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowerPayload = payload.lowercased()

            var matched = false
            switch type {
            case "DOMAIN":
                matched = !host.isEmpty && host == lowerPayload
            case "DOMAIN-SUFFIX":
                matched = !host.isEmpty && (host == lowerPayload || host.hasSuffix(".\(lowerPayload)"))
            case "DOMAIN-KEYWORD":
                matched = !host.isEmpty && host.contains(lowerPayload)
            case "PROCESS-NAME":
                matched = !proc.isEmpty && proc == lowerPayload
            case "IP-CIDR", "IP-CIDR6":
                if let ip = ipv4, matchesIPv4CIDR(ip: ip, cidr: payload) {
                    matched = true
                }
            case "RULESET", "RULE-SET", "GEOIP", "GEOSITE":
                sawUncertainRuleSet = true
            case "MATCH":
                matched = true
            default:
                break
            }

            if matched {
                let target = rule.proxy
                let chain: [String]
                if target == "DIRECT" || target == "REJECT" {
                    chain = [target]
                } else {
                    chain = [target] + ProxyChainResolver.resolveSelectionChain(for: target, in: nodes)
                }
                return RuleMatchResult(
                    host: host,
                    rule: rule,
                    exitChain: chain,
                    hasUncertainRuleSet: sawUncertainRuleSet
                )
            }
        }
        return nil
    }

    private static func parseIPv4(_ str: String) -> UInt32? {
        let parts = str.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard let byte = UInt8(part) else { return nil }
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private static func matchesIPv4CIDR(ip: UInt32, cidr: String) -> Bool {
        let parts = cidr.split(separator: "/", maxSplits: 1)
        guard parts.count == 2,
              let network = parseIPv4(String(parts[0])),
              let prefix = Int(parts[1]),
              (0...32).contains(prefix) else {
            return false
        }
        if prefix == 0 { return true }
        let mask = UInt32.max << UInt32(32 - prefix)
        return (ip & mask) == (network & mask)
    }
}

public struct MihomoDelayResponse: Codable, Equatable, Sendable {
    public let delay: Int?
    public let message: String?

    public init(delay: Int? = nil, message: String? = nil) {
        self.delay = delay
        self.message = message
    }
}

public struct MihomoRulesResponse: Codable, Equatable, Sendable {
    public let rules: [MihomoRuleItem]

    public init(rules: [MihomoRuleItem]) {
        self.rules = rules
    }
}

public struct MihomoRuleItem: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(type)|\(payload)|\(proxy)" }

    public let type: String
    public let payload: String
    public let proxy: String
    public let size: Int?

    public init(type: String, payload: String, proxy: String, size: Int? = nil) {
        self.type = type
        self.payload = payload
        self.proxy = proxy
        self.size = size
    }
}

public struct MihomoConnectionsSnapshot: Codable, Equatable, Sendable {
    public let downloadTotal: Int64?
    public let uploadTotal: Int64?
    public let connections: [MihomoConnection]?
    public let memory: Int64?

    public init(
        downloadTotal: Int64? = nil,
        uploadTotal: Int64? = nil,
        connections: [MihomoConnection]? = nil,
        memory: Int64? = nil
    ) {
        self.downloadTotal = downloadTotal
        self.uploadTotal = uploadTotal
        self.connections = connections
        self.memory = memory
    }
}

public struct MihomoConnection: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let metadata: MihomoConnectionMetadata
    public let upload: Int64
    public let download: Int64
    public let start: String
    public let chains: [String]
    public let rule: String
    public let rulePayload: String

    public init(
        id: String,
        metadata: MihomoConnectionMetadata,
        upload: Int64,
        download: Int64,
        start: String,
        chains: [String],
        rule: String,
        rulePayload: String
    ) {
        self.id = id
        self.metadata = metadata
        self.upload = upload
        self.download = download
        self.start = start
        self.chains = chains
        self.rule = rule
        self.rulePayload = rulePayload
    }

    public var displayHost: String {
        if let host = metadata.host, !host.isEmpty { return host }
        if let dest = metadata.destinationIP, !dest.isEmpty { return dest }
        return "-"
    }

    public var displayProcess: String {
        if let proc = metadata.process, !proc.isEmpty { return proc }
        if let path = metadata.processPath, !path.isEmpty {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return "-"
    }

    public var chainSummary: String {
        chains.reversed().joined(separator: " → ")
    }
}

public struct MihomoConnectionMetadata: Codable, Equatable, Sendable {
    public let network: String?
    public let type: String?
    public let sourceIP: String?
    public let destinationIP: String?
    public let sourcePort: String?
    public let destinationPort: String?
    public let host: String?
    public let dnsMode: String?
    public let process: String?
    public let processPath: String?

    public init(
        network: String? = nil,
        type: String? = nil,
        sourceIP: String? = nil,
        destinationIP: String? = nil,
        sourcePort: String? = nil,
        destinationPort: String? = nil,
        host: String? = nil,
        dnsMode: String? = nil,
        process: String? = nil,
        processPath: String? = nil
    ) {
        self.network = network
        self.type = type
        self.sourceIP = sourceIP
        self.destinationIP = destinationIP
        self.sourcePort = sourcePort
        self.destinationPort = destinationPort
        self.host = host
        self.dnsMode = dnsMode
        self.process = process
        self.processPath = processPath
    }
}

public struct MihomoTraffic: Codable, Equatable, Sendable {
    public let up: Int64
    public let down: Int64

    public init(up: Int64 = 0, down: Int64 = 0) {
        self.up = up
        self.down = down
    }
}

public struct MihomoLogEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let type: String
    public let payload: String

    private enum CodingKeys: String, CodingKey {
        case type
        case payload
    }

    public init(id: UUID = UUID(), timestamp: Date = Date(), type: String, payload: String) {
        self.id = id
        self.timestamp = timestamp
        self.type = type
        self.payload = payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID()
        self.timestamp = Date()
        self.type = (try? container.decode(String.self, forKey: .type)) ?? "info"
        self.payload = (try? container.decode(String.self, forKey: .payload)) ?? ""
    }

    public var level: LogLevel {
        LogLevel(rawValue: type.lowercased()) ?? .info
    }
}

public struct MihomoRuntimeConfig: Codable, Equatable, Sendable {
    public let mixedPort: Int?
    public let mode: String?
    public let findProcessMode: String?
    public let logLevel: String?

    enum CodingKeys: String, CodingKey {
        case mixedPort = "mixed-port"
        case mode
        case findProcessMode = "find-process-mode"
        case logLevel = "log-level"
    }

    public init(
        mixedPort: Int? = nil,
        mode: String? = nil,
        findProcessMode: String? = nil,
        logLevel: String? = nil
    ) {
        self.mixedPort = mixedPort
        self.mode = mode
        self.findProcessMode = findProcessMode
        self.logLevel = logLevel
    }
}

// MARK: - Rule Templates & Batch Parser

public enum RuleTemplate: String, CaseIterable, Identifiable, Sendable {
    case aiServices
    case devTools
    case cnDirect
    case lanDirect
    case adReject

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aiServices: return "AI 服务走代理"
        case .devTools: return "开发工具走代理"
        case .cnDirect: return "常用国内服务直连"
        case .lanDirect: return "局域网私有 IP 直连"
        case .adReject: return "常见广告与统计拦截"
        }
    }

    public var systemImage: String {
        switch self {
        case .aiServices: return "sparkles"
        case .devTools: return "hammer"
        case .cnDirect: return "house"
        case .lanDirect: return "network"
        case .adReject: return "hand.raised"
        }
    }
}

public enum RuleTemplateCatalog {
    public static func rules(for template: RuleTemplate, proxyTarget: String) -> [CustomRule] {
        switch template {
        case .aiServices:
            return [
                "openai.com",
                "chatgpt.com",
                "claude.ai",
                "anthropic.com",
                "gemini.google.com",
                "antigravity.google",
                "googleapis.com"
            ].map { CustomRule(type: .domainSuffix, payload: $0, target: proxyTarget) }
        case .devTools:
            return [
                "github.com",
                "githubusercontent.com",
                "npmjs.org",
                "pypi.org",
                "docker.io",
                "brew.sh"
            ].map { CustomRule(type: .domainSuffix, payload: $0, target: proxyTarget) }
        case .cnDirect:
            return [
                "apple.com",
                "icloud.com",
                "weixin.qq.com",
                "feishu.cn",
                "larkoffice.com",
                "dingtalk.com"
            ].map { CustomRule(type: .domainSuffix, payload: $0, target: "DIRECT") }
        case .lanDirect:
            return [
                "10.0.0.0/8",
                "172.16.0.0/12",
                "192.168.0.0/16"
            ].map { CustomRule(type: .ipCIDR, payload: $0, target: "DIRECT", noResolve: true) }
        case .adReject:
            return [
                "doubleclick.net",
                "googlesyndication.com",
                "google-analytics.com"
            ].map { CustomRule(type: .domainSuffix, payload: $0, target: "REJECT") }
        }
    }
}

public enum BatchRuleParser {
    private static let rawPrefixes: [String] = [
        "DOMAIN-SUFFIX,", "DOMAIN,", "DOMAIN-KEYWORD,",
        "IP-CIDR,", "IP-CIDR6,", "PROCESS-NAME,",
        "GEOIP,", "GEOSITE,", "RULE-SET,",
        "AND,", "OR,", "NOT,", "MATCH,"
    ]

    public static func parse(
        text: String,
        defaultType: CustomRuleType,
        defaultTarget: String,
        noResolve: Bool = false
    ) -> [CustomRule] {
        let lines = text.split(whereSeparator: \.isNewline)
        var result: [CustomRule] = []
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let upper = line.uppercased()
            if rawPrefixes.contains(where: { upper.hasPrefix($0) }) {
                let parts = line.split(separator: ",", omittingEmptySubsequences: false).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                if parts.count >= 3,
                   let parsedType = CustomRuleType(rawValue: parts[0].uppercased()),
                   parsedType != .raw,
                   !parts[1].isEmpty,
                   !parts[2].isEmpty {
                    let hasNoResolve = parts.count >= 4 && parts[3].lowercased() == "no-resolve"
                    result.append(CustomRule(
                        enabled: true,
                        type: parsedType,
                        payload: parts[1],
                        target: parts[2],
                        noResolve: parsedType.supportsNoResolve && hasNoResolve
                    ))
                } else {
                    result.append(CustomRule(enabled: true, type: .raw, payload: line, target: ""))
                }
            } else {
                result.append(CustomRule(
                    enabled: true,
                    type: defaultType,
                    payload: line,
                    target: defaultType == .raw ? "" : defaultTarget,
                    noResolve: defaultType.supportsNoResolve && noResolve
                ))
            }
        }
        return result
    }
}

// MARK: - Process Connection Aggregation & Diagnostics

public struct ProcessConnectionGroup: Identifiable, Equatable, Sendable {
    public var id: String { process }
    public let process: String
    public let connectionCount: Int
    public let totalUpload: Int64
    public let totalDownload: Int64
    public let chains: [String]
    public let rules: [String]
    public let topHosts: [String]
    public let connectionIds: [String]

    public var totalTraffic: Int64 {
        totalUpload + totalDownload
    }
}

public enum ConnectionAggregator {
    public static func groupByProcess(_ connections: [MihomoConnection]) -> [ProcessConnectionGroup] {
        var buckets: [String: [MihomoConnection]] = [:]
        for conn in connections {
            buckets[conn.displayProcess, default: []].append(conn)
        }
        return buckets.map { process, items in
            let upload = items.reduce(Int64(0)) { $0 + $1.upload }
            let download = items.reduce(Int64(0)) { $0 + $1.download }
            var chainSet = Set<String>()
            var ruleSet = Set<String>()
            var hostCounts: [String: Int64] = [:]
            for item in items {
                let c = item.chainSummary
                if !c.isEmpty { chainSet.insert(c) }
                let r = item.rulePayload.isEmpty ? item.rule : "\(item.rule)(\(item.rulePayload))"
                if !r.isEmpty { ruleSet.insert(r) }
                let h = item.displayHost
                if h != "-" {
                    hostCounts[h, default: 0] += item.upload + item.download
                }
            }
            let topHosts = hostCounts
                .sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
                .prefix(3)
                .map(\.key)
            return ProcessConnectionGroup(
                process: process,
                connectionCount: items.count,
                totalUpload: upload,
                totalDownload: download,
                chains: chainSet.sorted(),
                rules: ruleSet.sorted(),
                topHosts: Array(topHosts),
                connectionIds: items.map(\.id)
            )
        }
        .sorted { a, b in
            if a.totalTraffic != b.totalTraffic { return a.totalTraffic > b.totalTraffic }
            if a.connectionCount != b.connectionCount { return a.connectionCount > b.connectionCount }
            return a.process < b.process
        }
    }
}

public struct DiagnosticCheckItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let passed: Bool
    public let detail: String

    public init(id: String, title: String, passed: Bool, detail: String) {
        self.id = id
        self.title = title
        self.passed = passed
        self.detail = detail
    }
}

// MARK: - Formatting Helpers

public enum ByteFormatter {
    public static func formatRate(_ bytesPerSecond: Int64) -> String {
        let value = Double(max(0, bytesPerSecond))
        if value < 1024 {
            return "\(Int(value)) B/s"
        } else if value < 1024 * 1024 {
            return String(format: "%.1f KB/s", value / 1024)
        } else if value < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB/s", value / (1024 * 1024))
        } else {
            return String(format: "%.2f GB/s", value / (1024 * 1024 * 1024))
        }
    }

    public static func formatCompactRate(_ bytesPerSecond: Int64) -> String {
        let value = Double(max(0, bytesPerSecond))
        if value < 1024 {
            return "\(Int(value))B"
        } else if value < 1024 * 1024 {
            return String(format: "%.0fK", value / 1024)
        } else if value < 1024 * 1024 * 1024 {
            return String(format: "%.1fM", value / (1024 * 1024))
        } else {
            return String(format: "%.1fG", value / (1024 * 1024 * 1024))
        }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value < 1024 {
            return "\(Int(value)) B"
        } else if value < 1024 * 1024 {
            return String(format: "%.1f KB", value / 1024)
        } else if value < 1024 * 1024 * 1024 {
            return String(format: "%.2f MB", value / (1024 * 1024))
        } else {
            return String(format: "%.2f GB", value / (1024 * 1024 * 1024))
        }
    }
}
