import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftClashCore

public struct ExitIPInfo: Equatable, Sendable {
    public let ip: String
    public let countryCode: String
    public let location: String

    public init(ip: String, countryCode: String, location: String) {
        self.ip = ip
        self.countryCode = countryCode
        self.location = location
    }

    public var flagEmoji: String {
        let base: UInt32 = 127397
        let upper = countryCode.uppercased()
        guard upper.count == 2, upper != "TW" else { return upper == "TW" ? "🌏" : "🌐" }
        let scalars = upper.unicodeScalars.compactMap { UnicodeScalar(base + $0.value) }
        guard scalars.count == 2 else { return "🌐" }
        return String(String.UnicodeScalarView(scalars))
    }

    public var displaySummary: String {
        if location.isEmpty {
            return "\(flagEmoji) \(ip)"
        }
        return "\(flagEmoji) \(ip) · \(location)"
    }
}

public enum CoreStatus: Equatable, Sendable {
    case stopped
    case starting
    case running(proxyPort: Int, controllerPort: Int, privileged: Bool = false)
    case missingBinary
    case error(String)

    public var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    public var displayText: String {
        switch self {
        case .stopped: return "已停止"
        case .starting: return "启动中..."
        case .running(let proxyPort, _, let privileged):
            return privileged ? "运行中 (特权) · 端口 \(proxyPort)" : "运行中 · 端口 \(proxyPort)"
        case .missingBinary: return "缺少 mihomo 内核"
        case .error(let msg): return "错误: \(msg)"
        }
    }
}

@MainActor
@Observable
public final class AppState {
    // MARK: - Persisted State
    public var profiles: [Profile] = []
    public var activeProfileId: UUID?
    public var customRules: [CustomRule] = []
    public var customProxyGroups: [CustomProxyGroup] = []
    public var rawOverrideYAML: String = ""
    public var settings: AppSettings = AppSettings()

    // MARK: - Runtime State
    public var selectedTab: DashboardTab = .proxies
    public var coreStatus: CoreStatus = .stopped
    public var coreVersion: String = ""
    public var binaryPath: String?
    public var tunHelperStatus: TunHelperStatus = .notInstalled

    public var traffic: MihomoTraffic = MihomoTraffic()
    public var trafficHistory: [MihomoTraffic] = []
    public var proxyNodes: [String: MihomoProxyNode] = [:]
    public var orderedGroupNames: [String] = []
    public var activeRules: [MihomoRuleItem] = []
    public var connections: [MihomoConnection] = []
    public var totalUpload: Int64 = 0
    public var totalDownload: Int64 = 0
    public var coreMemory: Int64 = 0
    public var logs: [MihomoLogEntry] = []

    public var isTestingGroup: Set<String> = []
    public var isTestingNodes: Set<String> = []
    public var isTestingAllGroups: Bool = false
    public var refreshingProfileIds: Set<UUID> = []
    public var profileErrors: [UUID: String] = [:]
    public var isRefreshingProfile: Bool { !refreshingProfileIds.isEmpty }
    public var isDownloadingCore: Bool = false
    public var isTestingConnectivity: Bool = false
    public var isCheckingExitIP: Bool = false
    public var isProbingRoute: Bool = false
    public var exitIP: ExitIPInfo?
    public var isConnectionsPaused: Bool = false
    public var isBusyCore: Bool = false
    public var isBusyProxy: Bool = false
    public var usingPrivilegedCore: Bool = false
    public var isManagingHelper: Bool = false
    public var liveSystemProxyStatus = ScutilProxyStatus(httpEnabled: false, httpPort: nil, httpsEnabled: false, httpsPort: nil)
    public var isLogsPaused: Bool = false
    public var launchAtLogin: Bool = false

    public var errorBanner: String?
    public var toastMessage: String?

    // MARK: - Retained Tab UI State
    public var searchFocusTick: Int = 0
    public var proxySearchText: String = ""
    public var selectedProxyRegion: ProxyRegion? = nil
    public var expandedProxyGroups: Set<String> = []
    public var hasInitializedProxyExpansion: Bool = false

    public var connectionSearchText: String = ""
    public var connectionRouteFilterRaw: String = "all"
    public var connectionSortModeRaw: String = "newest"

    public var rulesSubTabRaw: String = "custom"
    public var ruleSearchText: String = ""
    public var customRuleSearchText: String = ""
    public var ruleTestQuery: String = ""
    public var ruleTestProcess: String = ""
    public var liveRuleProbeHost: String = ""
    public var liveRuleProbeRule: String = ""
    public var liveRuleProbeChain: [String] = []
    public var liveRuleProbeFailed: Bool = false

    public var logSearchText: String = ""
    public var logMinLevel: LogLevel = .debug
    public var logRouteFilterRaw: String = "all"

    public var connectionViewModeRaw: String = "detail"
    public var isRunningDiagnostics: Bool = false
    public var diagnosticResults: [DiagnosticCheckItem] = []
    public var showDiagnosticsSheet: Bool = false

    // MARK: - Usage Tracking State
    public var usageStore: UsageStore = UsageStore()
    public var usageTimeRange: UsageTimeRange = .today
    public var usageBreakdownTabRaw: String = "process"
    public var usageSampleHistory: [MihomoTraffic] = []
    public var isConnectionsStreamAlive: Bool = false

    // MARK: - Dependencies
    public let storage = AppStorage()
    private let processManager: MihomoProcessManager
    private let systemProxyManager = SystemProxyManager()
    private let tunHelperManager = TunHelperManager()
    private let networkMonitor = NetworkMonitor()
    private var client: MihomoClient?

    private var streamTasks: [Task<Void, Never>] = []
    private var proxyGuardTask: Task<Void, Never>?
    private var portBindRetryTask: Task<Void, Never>?
    private var profileAutoUpdateTask: Task<Void, Never>?
    private var exitIPRefreshTask: Task<Void, Never>?
    private var failoverTask: Task<Void, Never>?
    private var consecutiveFailoverMissesByGroup: [String: Int] = [:]
    private var usageTracker = UsageTracker()
    private var lastUsageSaveDate = Date.distantPast
    private var lastUsagePublishDate = Date.distantPast
    private var pendingLogs: [MihomoLogEntry] = []
    private var lastLogFlushDate = Date.distantPast
    private var logFlushTask: Task<Void, Never>?
    private var toastClearTask: Task<Void, Never>?
    private var pendingCrashProxyCleanup = false
    private var lastConnectionsUpdate = Date.distantPast
    private var isLogStreamActive = false
    private var isShuttingDown = false
    private var didRunInitialDelayCheck = false
    private let maxLogCount = 1000

    public var activeProfile: Profile? {
        guard let activeProfileId else { return profiles.first }
        return profiles.first(where: { $0.id == activeProfileId }) ?? profiles.first
    }

    public var menuBarSpeedText: String? {
        guard settings.showSpeedInMenuBar, coreStatus.isRunning else { return nil }
        return "↑\(ByteFormatter.formatCompactRate(traffic.up)) ↓\(ByteFormatter.formatCompactRate(traffic.down))"
    }

    public var onStatusBarNeedsUpdate: (() -> Void)?
    public var onOpenMainWindow: ((DashboardTab?) -> Void)?
    public var onActivationPolicyNeedsUpdate: (() -> Void)?
    public var onGlobalHotkeysNeedsUpdate: (() -> Void)?

    public init() {
        self.processManager = MihomoProcessManager(pidFileURL: storage.pidFileURL)
        loadPersistedState()
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func loadPersistedState() {
        let state = storage.loadState()
        self.profiles = state.profiles.map { profile in
            guard profile.nodeCount == nil, let yaml = storage.loadProfileYAML(for: profile) else {
                return profile
            }
            let summary = SubscriptionSummary.inspect(yaml)
            var copy = profile
            copy.nodeCount = summary.nodeCount
            copy.groupCount = summary.groupCount
            copy.ruleCount = summary.ruleCount
            return copy
        }
        self.activeProfileId = state.activeProfileId ?? self.profiles.first?.id
        self.customRules = state.customRules
        self.customProxyGroups = state.customProxyGroups
        self.rawOverrideYAML = state.rawOverrideYAML
        self.settings = state.settings

        // Defer crash-recovery proxy cleanup to async `bootstrap()` so init never blocks the Main Thread.
        if state.systemProxyWasActiveByUs {
            self.pendingCrashProxyCleanup = true
            self.settings.systemProxyEnabled = false
        }

        self.binaryPath = storage.locateMihomoBinary(customPath: settings.customMihomoPath)?.path
        let loadedUsage = storage.loadUsageStore()
        self.usageStore = loadedUsage
        self.usageTracker = UsageTracker(store: loadedUsage)
    }

    public func persistState(proxyOwnedByUs: Bool? = nil) {
        let state = AppPersistedState(
            profiles: profiles,
            activeProfileId: activeProfileId,
            customRules: customRules,
            customProxyGroups: customProxyGroups,
            rawOverrideYAML: rawOverrideYAML,
            settings: settings,
            systemProxyWasActiveByUs: proxyOwnedByUs ?? settings.systemProxyEnabled
        )
        try? storage.saveState(state)
    }

    // MARK: - Lifecycle

    public func bootstrap() async {
        if pendingCrashProxyCleanup {
            pendingCrashProxyCleanup = false
            await systemProxyManager.disable()
            persistState(proxyOwnedByUs: false)
        }

        await processManager.cleanupStaleProcess()
        tunHelperStatus = await tunHelperManager.status()
        refreshBinaryLocation()
        await mergeSystemBypassDomainsIfNeeded(showFeedback: false)
        startProxyGuard()
        startProfileAutoUpdateScheduler()

        networkMonitor.start(
            onPathChange: { [weak self] satisfied in
                Task { @MainActor in
                    guard let self, satisfied, self.coreStatus.isRunning, !self.isBusyProxy, !self.isBusyCore else { return }
                    self.appendLocalLog(level: "info", message: "检测到网络切换，正在同步状态...")
                    if self.settings.systemProxyEnabled {
                        let status = await self.systemProxyManager.currentStatus()
                        if !status.matches(port: self.settings.mixedPort) {
                            try? await self.systemProxyManager.enable(
                                port: self.settings.mixedPort,
                                bypassDomains: self.settings.bypassDomains
                            )
                        }
                    }
                    await self.refreshProxiesAndRules()
                    self.scheduleSilentExitIPRefresh()
                }
            },
            onWake: { [weak self] in
                Task { @MainActor in
                    guard let self, self.settings.autoRefreshOnWake, self.coreStatus.isRunning, !self.isBusyProxy, !self.isBusyCore else { return }
                    self.appendLocalLog(level: "info", message: "系统已从休眠唤醒，正在恢复连接...")
                    if self.settings.systemProxyEnabled {
                        let status = await self.systemProxyManager.currentStatus()
                        if !status.matches(port: self.settings.mixedPort) {
                            try? await self.systemProxyManager.enable(
                                port: self.settings.mixedPort,
                                bypassDomains: self.settings.bypassDomains
                            )
                        }
                    }
                    await self.refreshProxiesAndRules()
                    self.scheduleSilentExitIPRefresh()
                }
            }
        )

        guard binaryPath != nil else {
            coreStatus = .missingBinary
            onStatusBarNeedsUpdate?()
            return
        }

        await startCore()
    }

    public func refreshBinaryLocation() {
        binaryPath = storage.locateMihomoBinary(customPath: settings.customMihomoPath)?.path
        if binaryPath == nil && !coreStatus.isRunning {
            coreStatus = .missingBinary
        }
    }

    public func startCore() async {
        guard !isBusyCore else { return }
        portBindRetryTask?.cancel()
        portBindRetryTask = nil
        isBusyCore = true
        defer { isBusyCore = false }

        storage.seedGeoDatabasesIfMissing()
        guard let binaryURL = storage.locateMihomoBinary(customPath: settings.customMihomoPath) else {
            coreStatus = .missingBinary
            binaryPath = nil
            onStatusBarNeedsUpdate?()
            return
        }
        binaryPath = binaryURL.path
        coreStatus = .starting
        errorBanner = nil
        onStatusBarNeedsUpdate?()

        do {
            let targetPort = settings.mixedPort

            // 1. Prefer existing privileged LaunchDaemon helper when enabled or already running.
            //    This avoids password prompts and enables macOS 27+ PROCESS-NAME matching.
            let currentHelperStatus = await tunHelperManager.status()
            tunHelperStatus = currentHelperStatus
            if settings.privilegedCoreEnabled || currentHelperStatus == .installedRunning,
               let creds = await tunHelperManager.loadCredentials() {
                let helperClient = MihomoClient(port: creds.port, secret: creds.secret)
                var helperVersion: MihomoVersion?
                for _ in 0..<10 {
                    if let v = try? await helperClient.fetchVersion() {
                        helperVersion = v
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }

                if let helperVersion {
                    await processManager.stop()
                    let liveCfg = try? await helperClient.fetchConfigs()
                    if liveCfg?.mixedPort != targetPort && !MihomoProcessManager.isLocalPortAvailable(targetPort) {
                        let msg = "端口 \(targetPort) 正被其他程序（如 Clash Verge）占用，请先退出 Clash Verge 或在设置中更换端口"
                        usingPrivilegedCore = true
                        client = helperClient
                        coreStatus = .error("端口 \(targetPort) 被占用")
                        errorBanner = msg
                        appendLocalLog(level: "error", message: msg)
                        onStatusBarNeedsUpdate?()
                        return
                    }

                    let compiled = compileCurrentConfig(controllerPort: creds.port, controllerSecret: creds.secret)
                    let candidateURL = try storage.writeValidationConfig(compiled)
                    try await processManager.validateConfig(
                        binaryURL: binaryURL,
                        dataDir: storage.baseDirectory,
                        configURL: candidateURL
                    )
                    try storage.writeRuntimeConfig(compiled)
                    try await tunHelperManager.writeRuntimeConfig(compiled)
                    try await helperClient.reloadConfig(payload: compiled)

                    self.client = helperClient
                    self.usingPrivilegedCore = true
                    self.coreVersion = helperVersion.version
                    self.tunHelperStatus = .installedRunning
                    if !settings.privilegedCoreEnabled {
                        settings.privilegedCoreEnabled = true
                        persistState()
                    }
                    self.coreStatus = .running(proxyPort: targetPort, controllerPort: creds.port, privileged: true)
                    appendLocalLog(
                        level: "info",
                        message: "Mihomo \(helperVersion.version) 特权服务已连接 (root · 代理端口 \(targetPort), 控制 127.0.0.1:\(creds.port))"
                    )

                    var listening = false
                    for _ in 0..<8 {
                        if await isActiveCoreListening(on: targetPort) {
                            listening = true
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    if !listening {
                        for _ in 0..<3 {
                            try? await helperClient.patchMixedPort(targetPort)
                            try? await Task.sleep(for: .milliseconds(300))
                            if await isActiveCoreListening(on: targetPort) {
                                listening = true
                                break
                            }
                        }
                    }

                    if !listening {
                        let detail = await tunHelperManager.lastLogError()
                        let portErr: String
                        if let detail, !detail.isEmpty {
                            portErr = "特权服务 Mihomo 未能监听端口 \(targetPort): \(detail)"
                        } else {
                            portErr = "特权服务 Mihomo 未能监听端口 \(targetPort)，请查看 \(TunHelperManager.logFilePath)"
                        }
                        errorBanner = portErr
                        appendLocalLog(level: "error", message: portErr)
                    } else if settings.systemProxyEnabled {
                        do {
                            try await systemProxyManager.enable(
                                port: targetPort,
                                bypassDomains: settings.bypassDomains
                            )
                            liveSystemProxyStatus = await systemProxyManager.currentStatus()
                            persistState(proxyOwnedByUs: true)
                        } catch {
                            settings.systemProxyEnabled = false
                            persistState(proxyOwnedByUs: false)
                            errorBanner = error.localizedDescription
                        }
                    }

                    await refreshProxiesAndRules()
                    scheduleInitialDelayCheckIfNeeded()
                    if listening {
                        scheduleSilentExitIPRefresh()
                    }
                    startFailoverWatchdogIfEnabled()
                    startStreams(with: helperClient)
                    onStatusBarNeedsUpdate?()
                    return
                }
            }

            usingPrivilegedCore = false

            // 2. Fallback to user-mode managed mihomo process.
            // Check if the configured port is actively occupied (brief wait in case a previous proxy is exiting).
            // Never silently mutate `settings.mixedPort` so tools configured for a fixed port (e.g. 7890) don't break.
            var portFree = MihomoProcessManager.isLocalPortAvailable(targetPort)
            if !portFree {
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(400))
                    if MihomoProcessManager.isLocalPortAvailable(targetPort) {
                        portFree = true
                        break
                    }
                }
            }
            if !portFree {
                let msg = "端口 \(targetPort) 正被其他程序（如 Clash Verge）占用，请先退出 Clash Verge 或在设置中更换端口"
                coreStatus = .error("端口 \(targetPort) 被占用")
                errorBanner = msg
                appendLocalLog(level: "error", message: msg)
                onStatusBarNeedsUpdate?()
                return
            }

            let port = try MihomoProcessManager.findFreeLocalPort()
            let secret = MihomoProcessManager.generateRandomSecret()
            let compiled = compileCurrentConfig(controllerPort: port, controllerSecret: secret)

            // Validate before swapping runtime config.
            let candidateURL = try storage.writeValidationConfig(compiled)
            try await processManager.validateConfig(
                binaryURL: binaryURL,
                dataDir: storage.baseDirectory,
                configURL: candidateURL
            )
            try storage.writeRuntimeConfig(compiled)

            try await processManager.start(
                binaryURL: binaryURL,
                dataDir: storage.baseDirectory,
                configURL: storage.runtimeConfigURL,
                port: port,
                secret: secret,
                logFileURL: storage.mihomoLogURL,
                onLogLine: { [weak self] line in
                    Task { @MainActor in
                        guard let self, !self.isLogStreamActive else { return }
                        self.appendLocalLog(level: "info", message: line)
                    }
                },
                onUnexpectedExit: { [weak self] status in
                    Task { @MainActor in
                        guard let self, !self.isShuttingDown else { return }
                        self.stopStreams()
                        self.coreStatus = .error("内核意外退出 (code \(status))")
                        self.errorBanner = "Mihomo 内核意外退出 (退出码 \(status))"
                        if self.settings.systemProxyEnabled {
                            await self.systemProxyManager.disable()
                            self.settings.systemProxyEnabled = false
                            self.persistState(proxyOwnedByUs: false)
                        }
                        self.onStatusBarNeedsUpdate?()
                    }
                }
            )

            let apiClient = MihomoClient(port: port, secret: secret)
            self.client = apiClient

            // Wait for controller HTTP socket to become ready (up to 12s for rule-providers/geo loading).
            var version: MihomoVersion?
            for _ in 0..<80 {
                if let v = try? await apiClient.fetchVersion() {
                    version = v
                    break
                }
                if await !processManager.isRunning {
                    break
                }
                try? await Task.sleep(for: .milliseconds(150))
            }

            guard let version else {
                throw MihomoProcessError.launchFailed("控制接口未在预期时间内响应")
            }

            coreVersion = version.version
            coreStatus = .running(proxyPort: settings.mixedPort, controllerPort: port)
            appendLocalLog(level: "info", message: "Mihomo \(version.version) 启动成功 (代理端口 \(settings.mixedPort), 控制 127.0.0.1:\(port))")

            // Verify **our own** Mihomo PID actually bound the proxy port.
            // If transiently held while another proxy finishes releasing the port, retry PATCH /configs.
            var listening = false
            for _ in 0..<5 {
                if await processManager.isListening(on: settings.mixedPort) {
                    listening = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(150))
            }

            if !listening && MihomoProcessManager.canBindLoopback(targetPort) {
                for _ in 0..<2 {
                    try? await apiClient.patchMixedPort(targetPort)
                    try? await Task.sleep(for: .milliseconds(400))
                    if await processManager.isListening(on: targetPort) {
                        listening = true
                        break
                    }
                }
            }

            if !listening {
                if MihomoProcessManager.isLocalPortAvailable(targetPort) {
                    let waitMsg = "端口 \(targetPort) 正等待 macOS 释放旧代理（root）的残留连接（约 60 秒），释放后将自动绑定并开启系统代理..."
                    errorBanner = waitMsg
                    appendLocalLog(level: "warning", message: waitMsg)
                    portBindRetryTask?.cancel()
                    portBindRetryTask = Task { [weak self] in
                        for elapsed in 1...105 {
                            try? await Task.sleep(for: .seconds(1))
                            guard !Task.isCancelled, let self, !self.isShuttingDown,
                                  self.settings.mixedPort == targetPort,
                                  self.client != nil else {
                                return
                            }
                            if !MihomoProcessManager.isLocalPortAvailable(targetPort) {
                                let reclaimedMsg = "端口 \(targetPort) 已被其他程序重新占用，已停止等待"
                                self.errorBanner = reclaimedMsg
                                self.appendLocalLog(level: "error", message: reclaimedMsg)
                                self.portBindRetryTask = nil
                                return
                            }
                            if MihomoProcessManager.canBindLoopback(targetPort) {
                                try? await apiClient.patchMixedPort(targetPort)
                                try? await Task.sleep(for: .milliseconds(250))
                                guard !Task.isCancelled, !self.isShuttingDown,
                                      self.settings.mixedPort == targetPort else {
                                    return
                                }
                                if await self.processManager.isListening(on: targetPort) {
                                    self.errorBanner = nil
                                    self.coreStatus = .running(proxyPort: targetPort, controllerPort: port)
                                    self.appendLocalLog(level: "info", message: "端口 \(targetPort) 已释放并成功绑定（等待 \(elapsed)s）")
                                    if self.settings.systemProxyEnabled {
                                        do {
                                            try await self.systemProxyManager.enable(
                                                port: targetPort,
                                                bypassDomains: self.settings.bypassDomains
                                            )
                                            self.liveSystemProxyStatus = await self.systemProxyManager.currentStatus()
                                            self.persistState(proxyOwnedByUs: true)
                                            self.showToast("端口 \(targetPort) 已绑定并开启系统代理")
                                        } catch {
                                            self.settings.systemProxyEnabled = false
                                            self.persistState(proxyOwnedByUs: false)
                                            self.errorBanner = error.localizedDescription
                                        }
                                    } else {
                                        self.showToast("端口 \(targetPort) 已成功绑定")
                                    }
                                    self.onStatusBarNeedsUpdate?()
                                    self.portBindRetryTask = nil
                                    return
                                }
                            } else {
                                self.errorBanner = "端口 \(targetPort) 正等待 macOS 释放旧代理（root）的残留连接（约 60 秒，已等待 \(elapsed)s），释放后将自动绑定并开启系统代理..."
                            }
                        }

                        guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                        let detail = await self.processManager.lastStartupError
                        let portErr: String
                        if let detail, !detail.isEmpty {
                            portErr = "SwiftClash 的 Mihomo 未能监听端口 \(targetPort): \(detail)"
                        } else {
                            portErr = "SwiftClash 的 Mihomo 未能监听代理端口 \(targetPort)，请查看 \(self.storage.mihomoLogURL.path)"
                        }
                        self.errorBanner = portErr
                        self.appendLocalLog(level: "error", message: portErr)
                        self.portBindRetryTask = nil
                    }
                } else {
                    let detail = await processManager.lastStartupError
                    let portErr: String
                    if let detail, !detail.isEmpty {
                        portErr = "SwiftClash 的 Mihomo 未能监听端口 \(targetPort): \(detail)"
                    } else {
                        portErr = "SwiftClash 的 Mihomo 未能监听代理端口 \(targetPort)，请查看 \(storage.mihomoLogURL.path)"
                    }
                    errorBanner = portErr
                    appendLocalLog(level: "error", message: portErr)
                }
            } else if settings.systemProxyEnabled {
                do {
                    try await systemProxyManager.enable(
                        port: targetPort,
                        bypassDomains: settings.bypassDomains
                    )
                    liveSystemProxyStatus = await systemProxyManager.currentStatus()
                    persistState(proxyOwnedByUs: true)
                } catch {
                    settings.systemProxyEnabled = false
                    persistState(proxyOwnedByUs: false)
                    errorBanner = error.localizedDescription
                }
            }

            await refreshProxiesAndRules()
            scheduleInitialDelayCheckIfNeeded()
            if listening {
                scheduleSilentExitIPRefresh()
            }
            startFailoverWatchdogIfEnabled()
            startStreams(with: apiClient)
            onStatusBarNeedsUpdate?()
        } catch {
            coreStatus = .error(error.localizedDescription)
            errorBanner = error.localizedDescription
            appendLocalLog(level: "error", message: error.localizedDescription)
            onStatusBarNeedsUpdate?()
        }
    }

    public func restartCore() async {
        guard !isBusyCore else { return }
        portBindRetryTask?.cancel()
        portBindRetryTask = nil
        stopStreams()

        if usingPrivilegedCore, let activeClient = client,
           let binaryURL = storage.locateMihomoBinary(customPath: settings.customMihomoPath) {
            isBusyCore = true
            defer { isBusyCore = false }
            coreStatus = .starting
            errorBanner = nil
            onStatusBarNeedsUpdate?()

            do {
                let controllerPort = await activeClient.port
                let controllerSecret = await activeClient.secret
                let compiled = compileCurrentConfig(controllerPort: controllerPort, controllerSecret: controllerSecret)
                let candidateURL = try storage.writeValidationConfig(compiled)
                try await processManager.validateConfig(
                    binaryURL: binaryURL,
                    dataDir: storage.baseDirectory,
                    configURL: candidateURL
                )
                try storage.writeRuntimeConfig(compiled)
                try await tunHelperManager.writeRuntimeConfig(compiled)
                do {
                    try await activeClient.restartCore()
                } catch {
                    try await activeClient.reloadConfig(payload: compiled)
                }

                var version: MihomoVersion?
                for _ in 0..<25 {
                    if let v = try? await activeClient.fetchVersion() {
                        version = v
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                if let version {
                    coreVersion = version.version
                    coreStatus = .running(proxyPort: settings.mixedPort, controllerPort: controllerPort, privileged: true)
                    var listening = false
                    for _ in 0..<8 {
                        if await isActiveCoreListening(on: settings.mixedPort) {
                            listening = true
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                    if listening && settings.systemProxyEnabled {
                        try? await systemProxyManager.enable(
                            port: settings.mixedPort,
                            bypassDomains: settings.bypassDomains
                        )
                        liveSystemProxyStatus = await systemProxyManager.currentStatus()
                    }
                    await refreshProxiesAndRules()
                    startStreams(with: activeClient)
                    onStatusBarNeedsUpdate?()
                    showToast("特权核心已重启")
                    return
                }
            } catch {
                appendLocalLog(level: "warning", message: "特权核心重启异常，正在重新连接: \(error.localizedDescription)")
            }
            isBusyCore = false
            await startCore()
            return
        }

        await processManager.stop()
        client = nil
        coreStatus = .stopped
        traffic = MihomoTraffic()
        onStatusBarNeedsUpdate?()
        await startCore()
    }

    public func stopCore() async {
        portBindRetryTask?.cancel()
        portBindRetryTask = nil
        exitIPRefreshTask?.cancel()
        exitIPRefreshTask = nil
        failoverTask?.cancel()
        failoverTask = nil
        consecutiveFailoverMissesByGroup.removeAll()
        saveUsageIfDue(force: true)
        stopStreams()
        if usingPrivilegedCore {
            try? await client?.disableListeners()
            usingPrivilegedCore = false
        } else {
            await processManager.stop()
        }
        client = nil
        coreStatus = .stopped
        traffic = MihomoTraffic()
        connections = []
        if settings.systemProxyEnabled {
            await systemProxyManager.disable()
            settings.systemProxyEnabled = false
            persistState(proxyOwnedByUs: false)
        }
        onStatusBarNeedsUpdate?()
    }

    public func shutdownCleanly() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        portBindRetryTask?.cancel()
        portBindRetryTask = nil
        proxyGuardTask?.cancel()
        proxyGuardTask = nil
        profileAutoUpdateTask?.cancel()
        profileAutoUpdateTask = nil
        exitIPRefreshTask?.cancel()
        exitIPRefreshTask = nil
        failoverTask?.cancel()
        failoverTask = nil
        saveUsageIfDue(force: true)
        stopStreams()
        networkMonitor.stop()
        if settings.systemProxyEnabled {
            SystemProxyManager.disableSync()
            persistState(proxyOwnedByUs: false)
        }
        if usingPrivilegedCore {
            TunHelperManager.disableListenersSync()
        } else {
            MihomoProcessManager.stopSync(pidFileURL: storage.pidFileURL)
        }
    }

    private func isActiveCoreListening(on port: Int) async -> Bool {
        if usingPrivilegedCore {
            guard let cfg = try? await client?.fetchConfigs(),
                  cfg.mixedPort == port else {
                return false
            }
            return !MihomoProcessManager.isLocalPortAvailable(port)
        }
        return await processManager.isListening(on: port)
    }

    public func relaunchApp() {
        shutdownCleanly()
        let bundleURL = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        if bundleURL.pathExtension == "app" {
            let escaped = bundleURL.path.replacingOccurrences(of: "'", with: "'\\''")
            task.arguments = ["-c", "sleep 0.4 && open -n '\(escaped)'"]
        } else if let execPath = Bundle.main.executableURL?.path {
            let escaped = execPath.replacingOccurrences(of: "'", with: "'\\''")
            task.arguments = ["-c", "sleep 0.4 && '\(escaped)' &"]
        }
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
        NSApplication.shared.terminate(nil)
    }

    public func importSystemBypassDomains() async {
        await mergeSystemBypassDomainsIfNeeded(showFeedback: true)
    }

    private func mergeSystemBypassDomainsIfNeeded(showFeedback: Bool) async {
        let existing = await systemProxyManager.readCurrentBypassDomains()
        guard !existing.isEmpty else {
            if showFeedback { showToast("系统中没有可导入的绕过域名") }
            return
        }
        var merged = settings.bypassDomains
        var seen = Set(merged.map { $0.lowercased() })
        var added = 0
        for domain in existing {
            if seen.insert(domain.lowercased()).inserted {
                merged.append(domain)
                added += 1
            }
        }
        if added > 0 {
            settings.bypassDomains = merged
            persistState()
            appendLocalLog(level: "info", message: "已从系统导入并保留 \(added) 条绕过域名")
            if showFeedback { showToast("已导入 \(added) 条绕过域名") }
        } else if showFeedback {
            showToast("系统绕过域名已全部包含")
        }
    }

    private func startProxyGuard() {
        proxyGuardTask?.cancel()
        proxyGuardTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, !self.isShuttingDown else { break }
                guard !self.isBusyProxy, !self.isBusyCore else { continue }

                let status = await self.systemProxyManager.currentStatus()
                self.liveSystemProxyStatus = status

                guard self.settings.systemProxyEnabled,
                      self.settings.proxyGuardEnabled,
                      self.coreStatus.isRunning else {
                    continue
                }

                if !status.matches(port: self.settings.mixedPort) {
                    let listening = await self.isActiveCoreListening(on: self.settings.mixedPort)
                    if listening && !self.isBusyProxy && !self.isBusyCore {
                        do {
                            try await self.systemProxyManager.enable(
                                port: self.settings.mixedPort,
                                bypassDomains: self.settings.bypassDomains
                            )
                            self.liveSystemProxyStatus = await self.systemProxyManager.currentStatus()
                            self.appendLocalLog(
                                level: "warning",
                                message: "检测到系统代理被其他程序修改或关闭，已自动恢复至 127.0.0.1:\(self.settings.mixedPort)"
                            )
                        } catch {
                            self.appendLocalLog(level: "error", message: "系统代理守护恢复失败: \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Config Compilation & Hot Reload

    public func compileCurrentConfig(controllerPort: Int? = nil, controllerSecret: String? = nil) -> String {
        let baseYAML: String?
        if let profile = activeProfile {
            baseYAML = storage.loadProfileYAML(for: profile)
        } else {
            baseYAML = nil
        }

        return ConfigCompiler.compile(
            baseYAML: baseYAML,
            customRules: customRules,
            customProxyGroups: customProxyGroups,
            rawOverrideYAML: rawOverrideYAML,
            settings: settings,
            controllerPort: controllerPort ?? 19090,
            controllerSecret: controllerSecret ?? "preview"
        )
    }

    public func applyConfigAndReload() async {
        persistState()
        guard let binaryURL = storage.locateMihomoBinary(customPath: settings.customMihomoPath) else {
            coreStatus = .missingBinary
            errorBanner = "未找到 mihomo 内核，请在「设置」中下载或选择内核文件"
            return
        }
        guard let client else {
            await startCore()
            return
        }
        let port = await client.port
        let secret = await client.secret

        do {
            let compiled = compileCurrentConfig(controllerPort: port, controllerSecret: secret)
            let candidateURL = try storage.writeValidationConfig(compiled)
            try await processManager.validateConfig(
                binaryURL: binaryURL,
                dataDir: storage.baseDirectory,
                configURL: candidateURL
            )
            try storage.writeRuntimeConfig(compiled)
            if usingPrivilegedCore {
                try await tunHelperManager.writeRuntimeConfig(compiled)
                try await client.reloadConfig(payload: compiled)
            } else {
                try await client.reloadConfig(path: storage.runtimeConfigURL.path)
            }
            coreStatus = .running(proxyPort: settings.mixedPort, controllerPort: port, privileged: usingPrivilegedCore)
            errorBanner = nil

            // Confirm our active core is still listening on `settings.mixedPort`.
            if await !isActiveCoreListening(on: settings.mixedPort) {
                await restartCore()
                return
            }

            if settings.systemProxyEnabled {
                try? await systemProxyManager.enable(
                    port: settings.mixedPort,
                    bypassDomains: settings.bypassDomains
                )
            }
            await refreshProxiesAndRules()
            onStatusBarNeedsUpdate?()
            showToast("配置已校验并热重载")
        } catch {
            errorBanner = error.localizedDescription
            appendLocalLog(level: "error", message: error.localizedDescription)
        }
    }

    public func updateMixedPort(_ newPort: Int) async {
        guard !isBusyCore, !isBusyProxy else { return }
        guard (1024...65535).contains(newPort) else {
            errorBanner = "端口号必须在 1024~65535 之间"
            return
        }

        if newPort == settings.mixedPort {
            let alreadyListening = await isActiveCoreListening(on: newPort)
            if alreadyListening {
                showToast("当前已监听端口 \(newPort)")
                return
            }
        }

        if newPort != settings.mixedPort && !MihomoProcessManager.isLocalPortAvailable(newPort) {
            errorBanner = "端口 \(newPort) 正被其他程序（如 Clash Verge）占用，请先完全退出后再切换"
            return
        }

        settings.mixedPort = newPort
        persistState()
        await restartCore()

        if await isActiveCoreListening(on: newPort) {
            if settings.systemProxyEnabled {
                isBusyProxy = true
                defer { isBusyProxy = false }
                try? await systemProxyManager.enable(
                    port: newPort,
                    bypassDomains: settings.bypassDomains
                )
                liveSystemProxyStatus = await systemProxyManager.currentStatus()
            }
            showToast("已切换并监听端口 \(newPort)")
        }
    }

    // MARK: - Mode / Proxy / TUN Controls

    public func switchMode(_ newMode: ProxyMode) async {
        settings.mode = newMode
        persistState()
        onStatusBarNeedsUpdate?()
        if let client {
            do {
                try await client.patchMode(newMode)
                showToast("已切换至\(newMode.displayName)模式")
                scheduleSilentExitIPRefresh()
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }

    public func cycleMode() async {
        let next: ProxyMode
        switch settings.mode {
        case .rule: next = .global
        case .global: next = .direct
        case .direct: next = .rule
        }
        await switchMode(next)
    }

    public func toggleSystemProxy() async {
        guard !isBusyProxy else { return }
        isBusyProxy = true
        defer { isBusyProxy = false }

        let target = !settings.systemProxyEnabled
        if target {
            if !coreStatus.isRunning {
                errorBanner = "请先启动 mihomo 内核后再开启系统代理"
                return
            }

            if await !isActiveCoreListening(on: settings.mixedPort) {
                await restartCore()
                if await !isActiveCoreListening(on: settings.mixedPort) {
                    errorBanner = "SwiftClash 未能监听端口 \(settings.mixedPort)（可能被其他程序占用），已阻止开启系统代理以免断网"
                    return
                }
            }

            await mergeSystemBypassDomainsIfNeeded(showFeedback: false)
            do {
                try await systemProxyManager.enable(
                    port: settings.mixedPort,
                    bypassDomains: settings.bypassDomains
                )
                let status = await systemProxyManager.currentStatus()
                liveSystemProxyStatus = status
                if !status.matches(port: settings.mixedPort) {
                    errorBanner = "系统代理已调用，但 scutil 显示当前为 \(status.httpEnabled ? "端口 \(status.httpPort ?? -1)" : "未启用")，请检查权限或冲突程序"
                } else {
                    errorBanner = nil
                }
                settings.systemProxyEnabled = true
                persistState(proxyOwnedByUs: true)
                showToast("系统代理已开启 (127.0.0.1:\(settings.mixedPort))")
            } catch {
                settings.systemProxyEnabled = false
                persistState(proxyOwnedByUs: false)
                errorBanner = error.localizedDescription
            }
        } else {
            settings.systemProxyEnabled = false
            await systemProxyManager.disable()
            liveSystemProxyStatus = await systemProxyManager.currentStatus()
            persistState(proxyOwnedByUs: false)
            showToast("系统代理已关闭")
        }
        onStatusBarNeedsUpdate?()
    }

    private func scheduleSilentExitIPRefresh(delayMs: Int = 700) {
        exitIPRefreshTask?.cancel()
        exitIPRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, !self.isShuttingDown, self.coreStatus.isRunning else { return }
            await self.checkExitIP(silent: true)
        }
    }

    public func checkExitIP(silent: Bool = false) async {
        guard !isCheckingExitIP else { return }
        isCheckingExitIP = true
        defer { isCheckingExitIP = false }

        let port = settings.mixedPort
        guard await isActiveCoreListening(on: port) else {
            if !silent {
                errorBanner = "SwiftClash 未在端口 \(port) 监听，无法查询出口 IP"
            }
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 6
        config.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": port,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": port
        ]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let providers: [(url: String, parse: ([String: Any]) -> ExitIPInfo?)] = [
            ("https://get.geojs.io/v1/ip/geo.json", { obj in
                guard let ip = obj["ip"] as? String, !ip.isEmpty else { return nil }
                let cc = (obj["country_code"] as? String) ?? ""
                let city = (obj["city"] as? String) ?? ""
                let country = (obj["country"] as? String) ?? ""
                let location = [city, country].filter { !$0.isEmpty }.joined(separator: ", ")
                return ExitIPInfo(ip: ip, countryCode: cc, location: location)
            }),
            ("https://ifconfig.co/json", { obj in
                guard let ip = obj["ip"] as? String, !ip.isEmpty else { return nil }
                let cc = (obj["country_iso"] as? String) ?? ""
                let city = (obj["city"] as? String) ?? ""
                let country = (obj["country"] as? String) ?? ""
                let location = [city, country].filter { !$0.isEmpty }.joined(separator: ", ")
                return ExitIPInfo(ip: ip, countryCode: cc, location: location)
            }),
            ("https://api.country.is/", { obj in
                guard let ip = obj["ip"] as? String, !ip.isEmpty else { return nil }
                let cc = (obj["country"] as? String) ?? ""
                return ExitIPInfo(ip: ip, countryCode: cc, location: cc)
            }),
            ("https://api.ipify.org?format=json", { obj in
                guard let ip = obj["ip"] as? String, !ip.isEmpty else { return nil }
                return ExitIPInfo(ip: ip, countryCode: "", location: "")
            })
        ]

        var lastError: Error?
        for provider in providers {
            guard let url = URL(string: provider.url) else { continue }
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, http.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let info = provider.parse(obj) {
                    exitIP = info
                    if !silent {
                        errorBanner = nil
                        showToast("当前出口: \(info.displaySummary)")
                    }
                    return
                }
            } catch {
                lastError = error
            }
        }

        if !silent {
            if let lastError {
                errorBanner = "查询出口 IP 失败: \(lastError.localizedDescription)"
            } else {
                errorBanner = "未能获取出口 IP，请稍后重试"
            }
        }
    }

    public func testProxyConnectivity() async {
        isTestingConnectivity = true
        defer { isTestingConnectivity = false }

        let port = settings.mixedPort
        guard await isActiveCoreListening(on: port) else {
            errorBanner = "SwiftClash 未在端口 \(port) 监听，无法测试连通性"
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 8
        config.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": port,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": port
        ]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let start = Date()
        do {
            guard let url = URL(string: "https://www.gstatic.com/generate_204") else { return }
            let (_, response) = try await session.data(from: url)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
                errorBanner = nil
                showToast("代理连通正常 (127.0.0.1:\(port) · \(ms)ms)")
                appendLocalLog(level: "info", message: "代理连通测试成功: 127.0.0.1:\(port) HTTP \(http.statusCode) (\(ms)ms)")
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                errorBanner = "代理返回异常状态码: HTTP \(code)"
            }
        } catch {
            errorBanner = "代理连通测试失败 (127.0.0.1:\(port)): \(error.localizedDescription)"
            appendLocalLog(level: "error", message: "代理连通测试失败: \(error.localizedDescription)")
        }
    }

    public func installAndEnablePrivilegedCore(enableTun: Bool? = nil) async {
        guard !isManagingHelper, !isBusyCore else { return }
        guard let binaryURL = storage.locateMihomoBinary(customPath: settings.customMihomoPath) else {
            errorBanner = "未找到 mihomo 二进制文件，无法安装特权服务"
            return
        }

        isManagingHelper = true
        defer { isManagingHelper = false }

        let previousTun = settings.tunEnabled
        if let enableTun {
            settings.tunEnabled = enableTun
        }

        do {
            storage.seedGeoDatabasesIfMissing()
            let creds: PrivilegedHelperCredentials
            if let existing = await tunHelperManager.loadCredentials() {
                creds = existing
            } else {
                let controllerPort: Int
                if MihomoProcessManager.isLocalPortAvailable(19097) {
                    controllerPort = 19097
                } else {
                    controllerPort = try MihomoProcessManager.findFreeLocalPort()
                }
                creds = PrivilegedHelperCredentials(
                    port: controllerPort,
                    secret: MihomoProcessManager.generateRandomSecret()
                )
            }

            let compiled = compileCurrentConfig(controllerPort: creds.port, controllerSecret: creds.secret)
            let candidateURL = try storage.writeValidationConfig(compiled)
            try await processManager.validateConfig(
                binaryURL: binaryURL,
                dataDir: storage.baseDirectory,
                configURL: candidateURL
            )

            stopStreams()
            await processManager.stop()
            usingPrivilegedCore = false

            try await tunHelperManager.installAndStart(
                binaryURL: binaryURL,
                initialConfigYAML: compiled,
                credentials: creds,
                userDataDir: storage.baseDirectory,
                scratchDir: storage.baseDirectory
            )

            settings.privilegedCoreEnabled = true
            persistState()
            tunHelperStatus = await tunHelperManager.status()
            await startCore()
            showToast(enableTun == true ? "特权核心与 TUN 已启用" : "特权核心服务已启用")
        } catch {
            settings.tunEnabled = previousTun
            persistState()
            errorBanner = error.localizedDescription
            appendLocalLog(level: "error", message: error.localizedDescription)
            await startCore()
        }
        onStatusBarNeedsUpdate?()
    }

    public func toggleTun() async {
        guard !isManagingHelper else { return }
        let target = !settings.tunEnabled

        if usingPrivilegedCore {
            settings.tunEnabled = target
            persistState()
            await applyConfigAndReload()
            if errorBanner == nil {
                showToast(target ? "TUN 模式已开启（免密热切换）" : "TUN 模式已关闭")
            }
            onStatusBarNeedsUpdate?()
            return
        }

        if target {
            await installAndEnablePrivilegedCore(enableTun: true)
        } else {
            settings.tunEnabled = false
            persistState()
            showToast("TUN 模式已关闭")
            onStatusBarNeedsUpdate?()
        }
    }

    public func uninstallTunHelper() async {
        guard !isManagingHelper else { return }
        isManagingHelper = true
        defer { isManagingHelper = false }

        do {
            stopStreams()
            try await tunHelperManager.uninstall()
            usingPrivilegedCore = false
            settings.privilegedCoreEnabled = false
            settings.tunEnabled = false
            client = nil
            tunHelperStatus = .notInstalled
            persistState()
            await startCore()
            showToast("已卸载特权服务，已切回非 root 模式")
        } catch {
            errorBanner = error.localizedDescription
        }
        onStatusBarNeedsUpdate?()
    }

    // MARK: - Proxies & Delay Testing

    public func refreshProxiesAndRules() async {
        guard let client else { return }
        do {
            let map = try await client.fetchProxies()
            proxyNodes = map
            orderedGroupNames = buildOrderedGroupNames(from: map)
        } catch {
            appendLocalLog(level: "warning", message: "获取节点列表失败: \(error.localizedDescription)")
        }

        if let rules = try? await client.fetchRules() {
            activeRules = rules
        }
    }

    private func scheduleInitialDelayCheckIfNeeded() {
        guard !didRunInitialDelayCheck else { return }
        guard let primaryGroup = orderedGroupNames.first(where: { $0 != "GLOBAL" && (proxyNodes[$0]?.isSelectable ?? false) }) else {
            return
        }
        let members = proxyNodes[primaryGroup]?.all ?? []
        let hasCachedDelay = members.contains { (proxyNodes[$0]?.latestDelay ?? 0) > 0 }
        guard !hasCachedDelay else {
            didRunInitialDelayCheck = true
            return
        }
        didRunInitialDelayCheck = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            await self?.testGroupDelay(group: primaryGroup)
        }
    }

    private func buildOrderedGroupNames(from map: [String: MihomoProxyNode]) -> [String] {
        var orderedNonGlobal: [String] = []
        var seen = Set<String>()
        if let globalAll = map["GLOBAL"]?.all {
            for name in globalAll where name != "GLOBAL" {
                if let node = map[name], node.isGroup, seen.insert(name).inserted {
                    orderedNonGlobal.append(name)
                }
            }
        }
        let remaining = map.compactMap { name, node -> String? in
            guard name != "GLOBAL", node.isGroup, !seen.contains(name) else { return nil }
            return name
        }.sorted()
        orderedNonGlobal.append(contentsOf: remaining)

        let selectable = orderedNonGlobal.filter { map[$0]?.isSelectable == true }
        let readOnly = orderedNonGlobal.filter { map[$0]?.isSelectable != true }
        var result = selectable + readOnly
        if map["GLOBAL"] != nil {
            result.append("GLOBAL")
        }
        return result
    }

    private func recordRecentProxy(_ name: String) {
        guard name != "DIRECT", name != "REJECT" else { return }
        guard !ProxyNodeClassifier.isInfoNode(name) else { return }
        guard proxyNodes[name]?.isGroup != true else { return }
        var list = settings.recentProxies.filter { $0 != name }
        list.insert(name, at: 0)
        if list.count > 5 {
            list = Array(list.prefix(5))
        }
        if settings.recentProxies != list {
            settings.recentProxies = list
            persistState()
        }
    }

    public func selectProxy(group: String, node: String, forceCloseConnections: Bool? = nil) async {
        guard let client else { return }
        do {
            try await client.selectProxy(group: group, node: node)
            if let existing = proxyNodes[group] {
                proxyNodes[group] = MihomoProxyNode(
                    name: existing.name,
                    type: existing.type,
                    udp: existing.udp,
                    now: node,
                    all: existing.all,
                    history: existing.history,
                    alive: existing.alive
                )
            }

            let shouldClose = forceCloseConnections ?? settings.closeConnectionsOnProxySwitch
            var closedCount = 0
            if shouldClose, let active = try? await client.fetchConnections() {
                let matching = active.filter { $0.chains.contains(group) }
                if !matching.isEmpty {
                    closedCount = await withTaskGroup(of: Bool.self) { taskGroup in
                        for conn in matching {
                            let id = conn.id
                            taskGroup.addTask {
                                (try? await client.closeConnection(id: id)) != nil
                            }
                        }
                        var count = 0
                        for await ok in taskGroup where ok { count += 1 }
                        return count
                    }
                }
            }

            if closedCount > 0 {
                showToast("\(group) → \(node)（已断开 \(closedCount) 条旧连接）")
            } else {
                showToast("\(group) → \(node)")
            }
            recordRecentProxy(node)
            scheduleSilentExitIPRefresh()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func testSingleProxyDelay(name: String) async {
        guard let client, !isTestingNodes.contains(name) else { return }
        guard name != "DIRECT", name != "REJECT" else { return }
        let targetName = ProxyChainResolver.resolveLeafNode(for: name, in: proxyNodes)?.name ?? name
        guard targetName != "DIRECT", targetName != "REJECT" else { return }

        isTestingNodes.insert(name)
        defer { isTestingNodes.remove(name) }

        do {
            let delay = try await client.testProxyDelay(
                name: targetName,
                testURL: settings.delayTestURL,
                timeoutMs: settings.delayTestTimeoutMs
            )
            if let existing = proxyNodes[targetName] {
                proxyNodes[targetName] = MihomoProxyNode(
                    name: existing.name,
                    type: existing.type,
                    udp: existing.udp,
                    now: existing.now,
                    all: existing.all,
                    history: [MihomoDelayHistory(time: nil, delay: delay)],
                    alive: true
                )
            }
        } catch {
            if let existing = proxyNodes[targetName] {
                proxyNodes[targetName] = MihomoProxyNode(
                    name: existing.name,
                    type: existing.type,
                    udp: existing.udp,
                    now: existing.now,
                    all: existing.all,
                    history: [],
                    alive: false
                )
            }
        }
    }

    public func testAllGroupsDelay() async {
        guard let client, !isTestingAllGroups else { return }
        var seen = Set<String>()
        var uniqueLeafs: [String] = []
        for groupName in orderedGroupNames where groupName != "GLOBAL" {
            for member in proxyNodes[groupName]?.all ?? [] {
                guard member != "DIRECT", member != "REJECT" else { continue }
                if settings.hideInfoNodes && ProxyNodeClassifier.isInfoNode(member) { continue }
                if let node = proxyNodes[member], !node.isGroup, seen.insert(member).inserted {
                    uniqueLeafs.append(member)
                }
            }
        }
        guard !uniqueLeafs.isEmpty else { return }

        isTestingAllGroups = true
        defer { isTestingAllGroups = false }

        let delays = await client.testGroupDelays(
            names: uniqueLeafs,
            testURL: settings.delayTestURL,
            timeoutMs: settings.delayTestTimeoutMs
        )
        for (name, delay) in delays {
            if let existing = proxyNodes[name] {
                let history = delay > 0 ? [MihomoDelayHistory(time: nil, delay: delay)] : []
                proxyNodes[name] = MihomoProxyNode(
                    name: existing.name,
                    type: existing.type,
                    udp: existing.udp,
                    now: existing.now,
                    all: existing.all,
                    history: history,
                    alive: delay > 0
                )
            }
        }
        showToast("全部 \(uniqueLeafs.count) 个节点测速完成")
    }

    public func setCloseConnectionsOnProxySwitch(_ enabled: Bool) {
        settings.closeConnectionsOnProxySwitch = enabled
        persistState()
    }

    public func setSilentLaunch(_ enabled: Bool) {
        settings.silentLaunch = enabled
        persistState()
    }

    public func setShowInDock(_ enabled: Bool) {
        settings.showInDock = enabled
        persistState()
        onActivationPolicyNeedsUpdate?()
    }

    public func setHideInfoNodes(_ enabled: Bool) {
        settings.hideInfoNodes = enabled
        persistState()
    }

    public func setSortProxiesByDelay(_ enabled: Bool) {
        settings.sortProxiesByDelay = enabled
        persistState()
    }

    public func setHideTimedOutProxies(_ enabled: Bool) {
        settings.hideTimedOutProxies = enabled
        persistState()
    }

    public func focusActiveSearch() {
        searchFocusTick += 1
    }

    public func setProxyViewStyle(_ style: ProxyViewStyle) {
        settings.proxyViewStyle = style
        persistState()
    }

    public func setHideReadOnlyGroups(_ enabled: Bool) {
        settings.hideReadOnlyGroups = enabled
        persistState()
    }

    public func setAutoFailoverEnabled(_ enabled: Bool) {
        settings.autoFailoverEnabled = enabled
        persistState()
        if enabled {
            startFailoverWatchdogIfEnabled()
            showToast("已开启节点无响应自动故障切换")
        } else {
            failoverTask?.cancel()
            failoverTask = nil
            consecutiveFailoverMissesByGroup.removeAll()
            showToast("已关闭自动故障切换")
        }
    }

    public func setGlobalHotkeysEnabled(_ enabled: Bool) {
        settings.globalHotkeysEnabled = enabled
        persistState()
        onGlobalHotkeysNeedsUpdate?()
        showToast(enabled ? "已开启全局快捷键" : "已关闭全局快捷键")
    }

    private func startFailoverWatchdogIfEnabled() {
        failoverTask?.cancel()
        failoverTask = nil
        consecutiveFailoverMissesByGroup.removeAll()
        guard settings.autoFailoverEnabled, coreStatus.isRunning else { return }

        failoverTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                guard !Task.isCancelled, let self, !self.isShuttingDown else { break }
                guard self.settings.autoFailoverEnabled,
                      self.coreStatus.isRunning,
                      self.settings.mode != .direct,
                      let client = self.client else { continue }

                let selectableGroups = self.orderedGroupNames.filter {
                    $0 != "GLOBAL" && (self.proxyNodes[$0]?.isSelectable ?? false)
                }
                for groupName in selectableGroups {
                    guard !Task.isCancelled, !self.isShuttingDown else { break }
                    guard let group = self.proxyNodes[groupName],
                          let currentName = group.now,
                          currentName != "DIRECT",
                          currentName != "REJECT" else { continue }

                    let leaf = ProxyChainResolver.resolveLeafNode(for: currentName, in: self.proxyNodes)
                    let probeName = leaf?.name ?? currentName
                    guard probeName != "DIRECT", probeName != "REJECT" else { continue }

                    do {
                        _ = try await client.testProxyDelay(
                            name: probeName,
                            testURL: self.settings.delayTestURL,
                            timeoutMs: min(4000, self.settings.delayTestTimeoutMs)
                        )
                        self.consecutiveFailoverMissesByGroup[groupName] = 0
                    } catch {
                        let misses = (self.consecutiveFailoverMissesByGroup[groupName] ?? 0) + 1
                        self.consecutiveFailoverMissesByGroup[groupName] = misses
                        guard misses >= 2 else { continue }
                        self.consecutiveFailoverMissesByGroup[groupName] = 0

                        let currentRegion = ProxyRegionClassifier.classify(probeName)
                        await self.testGroupDelay(group: groupName)
                        let candidates = (self.proxyNodes[groupName]?.all ?? []).compactMap { name -> (name: String, delay: Int, region: ProxyRegion)? in
                            guard name != currentName, name != "DIRECT", name != "REJECT" else { return nil }
                            if self.settings.hideInfoNodes && ProxyNodeClassifier.isInfoNode(name) { return nil }
                            let node = self.proxyNodes[name]
                            let targetLeaf = node?.isGroup == true
                                ? ProxyChainResolver.resolveLeafNode(for: name, in: self.proxyNodes)
                                : node
                            guard let delay = targetLeaf?.latestDelay, delay > 0 else { return nil }
                            return (name, delay, ProxyRegionClassifier.classify(targetLeaf?.name ?? name))
                        }
                        let sameRegionBest = currentRegion == .other ? nil : candidates.filter { $0.region == currentRegion }.min(by: { $0.delay < $1.delay })
                        guard let best = sameRegionBest ?? candidates.min(by: { $0.delay < $1.delay }) else {
                            self.appendLocalLog(level: "warning", message: "「\(groupName)」节点 \(probeName) 连续无响应，但未找到可替代的存活节点")
                            continue
                        }
                        await self.selectProxy(group: groupName, node: best.name)
                        self.appendLocalLog(level: "warning", message: "「\(groupName)」节点 \(probeName) 连续无响应，已自动切换至 \(best.name) (\(best.delay) ms)")
                        self.showToast("「\(groupName)」无响应，已切换至 \(best.name) (\(best.delay) ms)")
                    }
                }
            }
        }
    }

    public func diagnoseInRuleTester(host: String, process: String = "") {
        let trimmedHost = host == "-" ? "" : host
        let trimmedProc = process == "-" ? "" : process
        ruleTestQuery = trimmedHost
        ruleTestProcess = trimmedProc
        liveRuleProbeHost = ""
        liveRuleProbeRule = ""
        liveRuleProbeChain = []
        liveRuleProbeFailed = false
        rulesSubTabRaw = "tester"
        selectedTab = .rules
        if !RuleTester.normalizeHost(trimmedHost).isEmpty {
            let normalized = RuleTester.normalizeHost(trimmedHost)
            Task { [weak self] in
                guard let self else { return }
                if let res = await self.probeRouteLive(urlOrHost: trimmedHost) {
                    self.liveRuleProbeHost = normalized
                    self.liveRuleProbeRule = res.rule
                    self.liveRuleProbeChain = res.chain
                } else {
                    self.liveRuleProbeFailed = true
                }
            }
        }
    }

    public func runNetworkDiagnostics() async {
        guard !isRunningDiagnostics else { return }
        isRunningDiagnostics = true
        showDiagnosticsSheet = true
        defer { isRunningDiagnostics = false }

        var results: [DiagnosticCheckItem] = []
        let port = settings.mixedPort

        // 1. Core & listening port
        let listening = await isActiveCoreListening(on: port)
        results.append(DiagnosticCheckItem(
            id: "core",
            title: "Mihomo 内核与监听端口",
            passed: coreStatus.isRunning && listening,
            detail: (coreStatus.isRunning && listening)
                ? "\(usingPrivilegedCore ? "特权服务 (root)" : "普通模式") · 127.0.0.1:\(port) 正在监听"
                : (coreStatus.isRunning ? "内核运行中但未监听端口 \(port)" : coreStatus.displayText)
        ))

        // 2. System proxy alignment
        let sysStatus = await systemProxyManager.currentStatus()
        liveSystemProxyStatus = sysStatus
        let proxyMatched = sysStatus.matches(port: port)
        results.append(DiagnosticCheckItem(
            id: "sysproxy",
            title: "macOS 系统代理状态",
            passed: proxyMatched || settings.tunEnabled,
            detail: proxyMatched
                ? "HTTP / HTTPS 已指向 127.0.0.1:\(port)"
                : (settings.tunEnabled ? "TUN 模式已接管全局流量" : "未指向 127.0.0.1:\(port)（当前为\(sysStatus.httpEnabled ? "端口 \(sysStatus.httpPort ?? -1)" : "未开启")）")
        ))

        // 3. Active node delay
        let primaryGroup = orderedGroupNames.first { $0 != "GLOBAL" && (proxyNodes[$0]?.isSelectable ?? false) }
        if let primaryGroup, let now = proxyNodes[primaryGroup]?.now, let activeClient = client {
            let leaf = ProxyChainResolver.resolveLeafNode(for: now, in: proxyNodes)
            let targetName = leaf?.name ?? now
            if targetName == "DIRECT" || targetName == "REJECT" {
                results.append(DiagnosticCheckItem(id: "node", title: "当前选中节点延迟", passed: true, detail: "\(primaryGroup) → \(targetName)（内置规则）"))
            } else {
                do {
                    let delay = try await activeClient.testProxyDelay(
                        name: targetName,
                        testURL: settings.delayTestURL,
                        timeoutMs: settings.delayTestTimeoutMs
                    )
                    results.append(DiagnosticCheckItem(id: "node", title: "当前选中节点延迟", passed: delay > 0, detail: "\(targetName) · \(delay) ms"))
                } catch {
                    results.append(DiagnosticCheckItem(id: "node", title: "当前选中节点延迟", passed: false, detail: "\(targetName) 测速失败: \(error.localizedDescription)"))
                }
            }
        } else {
            results.append(DiagnosticCheckItem(id: "node", title: "当前选中节点延迟", passed: false, detail: "未检测到可用策略组或内核未连接"))
        }

        // 4. Proxy HTTPS connectivity
        if listening {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 6
            config.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": port,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port
            ]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let start = Date()
            if let url = URL(string: "https://www.gstatic.com/generate_204"),
               let (_, resp) = try? await session.data(from: url),
               let http = resp as? HTTPURLResponse, (200..<400).contains(http.statusCode) {
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                results.append(DiagnosticCheckItem(id: "https", title: "代理 HTTPS 连通性", passed: true, detail: "gstatic.com/generate_204 · HTTP \(http.statusCode) (\(ms) ms)"))
            } else {
                results.append(DiagnosticCheckItem(id: "https", title: "代理 HTTPS 连通性", passed: false, detail: "经 127.0.0.1:\(port) 访问 gstatic.com 失败或超时"))
            }
        } else {
            results.append(DiagnosticCheckItem(id: "https", title: "代理 HTTPS 连通性", passed: false, detail: "代理端口未监听，跳过测试"))
        }

        // 5. Exit IP via HTTPS GeoIP
        await checkExitIP(silent: true)
        if let info = exitIP {
            results.append(DiagnosticCheckItem(id: "exitip", title: "出口 IP 与归属地", passed: true, detail: info.displaySummary))
        } else {
            results.append(DiagnosticCheckItem(id: "exitip", title: "出口 IP 与归属地", passed: false, detail: "未能获取出口 IP，请检查节点是否可用"))
        }

        diagnosticResults = results
    }

    public func runningAppProcessNames() -> [String] {
        var names = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            if app.activationPolicy == .regular || app.activationPolicy == .accessory {
                if let exec = app.executableURL?.lastPathComponent, !exec.isEmpty {
                    names.insert(exec)
                } else if let localized = app.localizedName, !localized.isEmpty {
                    names.insert(localized)
                }
            }
        }
        for conn in connections {
            let p = conn.displayProcess
            if p != "-" && !p.isEmpty {
                names.insert(p)
            }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Favorites & Select Fastest

    public func isFavoriteProxy(_ name: String) -> Bool {
        settings.favoriteProxies.contains(name)
    }

    public func toggleFavoriteProxy(_ name: String) {
        if let idx = settings.favoriteProxies.firstIndex(of: name) {
            settings.favoriteProxies.remove(at: idx)
            showToast("已取消收藏: \(name)")
        } else {
            settings.favoriteProxies.append(name)
            showToast("已收藏节点: \(name)")
        }
        persistState()
    }

    public func selectFastestProxy(in groupName: String, region: ProxyRegion? = nil) async {
        guard let group = proxyNodes[groupName], group.isSelectable, let members = group.all, !members.isEmpty else {
            return
        }
        let candidates = members.filter { member in
            guard member != "DIRECT", member != "REJECT" else { return false }
            if settings.hideInfoNodes && ProxyNodeClassifier.isInfoNode(member) { return false }
            guard let node = proxyNodes[member] else { return false }
            if let region {
                let leafName = node.isGroup ? (ProxyChainResolver.resolveLeafNode(for: member, in: proxyNodes)?.name ?? member) : member
                if ProxyRegionClassifier.classify(leafName) != region { return false }
            }
            return true
        }
        guard !candidates.isEmpty else {
            if let region {
                showToast("「\(groupName)」中没有\(region.displayName)节点")
            }
            return
        }

        let hasCached = candidates.contains { name in
            let leaf = proxyNodes[name]?.isGroup == true
                ? ProxyChainResolver.resolveLeafNode(for: name, in: proxyNodes)
                : proxyNodes[name]
            return (leaf?.latestDelay ?? 0) > 0
        }
        if !hasCached {
            await testGroupDelay(group: groupName)
        }

        let best = candidates.compactMap { name -> (name: String, delay: Int)? in
            let leaf = proxyNodes[name]?.isGroup == true
                ? ProxyChainResolver.resolveLeafNode(for: name, in: proxyNodes)
                : proxyNodes[name]
            guard let delay = leaf?.latestDelay, delay > 0 else { return nil }
            return (name, delay)
        }.min(by: { $0.delay < $1.delay })

        guard let best else {
            showToast(region.map { "「\(groupName)」暂无可用\($0.displayName)节点，请先测速" } ?? "「\(groupName)」暂无可用节点，请先测速")
            return
        }
        await selectProxy(group: groupName, node: best.name)
        showToast(region.map { "已选\($0.displayName)最快: \(best.name) (\(best.delay) ms)" } ?? "已选最快节点: \(best.name) (\(best.delay) ms)")
    }

    // MARK: - Visual Custom Proxy Groups

    public func addCustomProxyGroup(_ group: CustomProxyGroup) async {
        customProxyGroups.append(group)
        showToast("已创建策略组: \(group.name)")
        await applyConfigAndReload()
    }

    public func updateCustomProxyGroup(_ group: CustomProxyGroup) async {
        guard let idx = customProxyGroups.firstIndex(where: { $0.id == group.id }) else { return }
        customProxyGroups[idx] = group
        showToast("已更新策略组: \(group.name)")
        await applyConfigAndReload()
    }

    public func toggleCustomProxyGroup(id: UUID) async {
        guard let idx = customProxyGroups.firstIndex(where: { $0.id == id }) else { return }
        customProxyGroups[idx].enabled.toggle()
        await applyConfigAndReload()
    }

    public func deleteCustomProxyGroup(id: UUID) async {
        customProxyGroups.removeAll { $0.id == id }
        await applyConfigAndReload()
    }

    // MARK: - Scheduled Profile Auto-Update

    public func setProfileAutoUpdateHours(_ hours: Int) {
        settings.profileAutoUpdateHours = max(0, hours)
        persistState()
        startProfileAutoUpdateScheduler()
        if hours > 0 {
            showToast("已开启订阅自动更新（每 \(hours) 小时）")
        } else {
            showToast("已关闭订阅自动更新")
        }
    }

    private func startProfileAutoUpdateScheduler() {
        profileAutoUpdateTask?.cancel()
        profileAutoUpdateTask = nil
        let hours = settings.profileAutoUpdateHours
        guard hours > 0 else { return }

        profileAutoUpdateTask = Task { [weak self] in
            let interval = TimeInterval(hours * 3600)
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                guard let self, !self.isShuttingDown else { break }
                let staleRemote = self.profiles.filter { $0.isRemote && Date().timeIntervalSince($0.updatedAt) >= interval }
                for profile in staleRemote {
                    if Task.isCancelled { break }
                    await self.refreshProfile(profile)
                }
                try? await Task.sleep(for: .seconds(900)) // check every 15 minutes
            }
        }
    }

    // MARK: - Live Kernel Route Probe

    public func probeRouteLive(urlOrHost: String) async -> (rule: String, chain: [String])? {
        let host = RuleTester.normalizeHost(urlOrHost)
        guard !host.isEmpty else { return nil }
        guard !isProbingRoute else { return nil }
        isProbingRoute = true
        defer { isProbingRoute = false }

        let port = settings.mixedPort
        guard await isActiveCoreListening(on: port) else {
            errorBanner = "SwiftClash 未在端口 \(port) 监听，无法执行实测"
            return nil
        }

        let targetURLString = urlOrHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http")
            ? urlOrHost.trimmingCharacters(in: .whitespacesAndNewlines)
            : "https://\(host)/"
        guard let url = URL(string: targetURLString) else { return nil }

        let beforeLogCount = logs.count
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 6
        config.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": port,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": port
        ]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        _ = try? await session.data(for: req)

        // Check active connections first for exact structured rule/chain.
        if let active = try? await client?.fetchConnections(),
           let hit = active.first(where: { $0.displayHost.lowercased() == host }) {
            let ruleText = hit.rulePayload.isEmpty ? hit.rule : "\(hit.rule)(\(hit.rulePayload))"
            return (ruleText, hit.chains.reversed())
        }

        // Fall back to recent log entries emitted by Mihomo during the probe.
        try? await Task.sleep(for: .milliseconds(250))
        let newSlice = logs.count >= beforeLogCount ? Array(logs.dropFirst(beforeLogCount)) : Array(logs.suffix(60))
        let searchPool = (newSlice + logs.suffix(80)).reversed()
        for entry in searchPool {
            let text = entry.payload
            guard text.lowercased().contains(host), text.contains(" match "), text.contains(" using ") else {
                continue
            }
            if let matchRange = text.range(of: " match "),
               let usingRange = text.range(of: " using ", range: matchRange.upperBound..<text.endIndex) {
                let ruleText = String(text[matchRange.upperBound..<usingRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let usingText = String(text[usingRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                let parsedChain = usingText
                    .replacingOccurrences(of: "]", with: "")
                    .split(separator: "[")
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                return (ruleText, parsedChain)
            }
        }
        return nil
    }

    public func testGroupDelay(group: String) async {
        guard let client, let nodeNames = proxyNodes[group]?.all, !nodeNames.isEmpty else { return }
        isTestingGroup.insert(group)
        defer { isTestingGroup.remove(group) }

        let targets = nodeNames.filter { name in
            guard let n = proxyNodes[name] else { return false }
            if settings.hideInfoNodes && ProxyNodeClassifier.isInfoNode(name) { return false }
            return !n.isGroup && name != "DIRECT" && name != "REJECT"
        }
        let testList = targets.isEmpty ? nodeNames : targets
        let delays = await client.testGroupDelays(
            names: testList,
            testURL: settings.delayTestURL,
            timeoutMs: settings.delayTestTimeoutMs
        )

        for (name, delay) in delays {
            if let existing = proxyNodes[name] {
                let history = delay > 0 ? [MihomoDelayHistory(time: nil, delay: delay)] : []
                proxyNodes[name] = MihomoProxyNode(
                    name: existing.name,
                    type: existing.type,
                    udp: existing.udp,
                    now: existing.now,
                    all: existing.all,
                    history: history,
                    alive: delay > 0
                )
            }
        }
        showToast("\(group) 测速完成")
    }

    // MARK: - Profiles

    private func fetchSubscriptionWithFallback(url: String, viaProxy: Bool) async throws -> FetchedSubscription {
        if viaProxy {
            guard await isActiveCoreListening(on: settings.mixedPort) else {
                throw SubscriptionFetcherError.invalidURL("当前代理端口 \(settings.mixedPort) 未在监听，无法通过代理拉取")
            }
            return try await SubscriptionFetcher.fetch(from: url, proxyPort: settings.mixedPort)
        }
        do {
            return try await SubscriptionFetcher.fetch(from: url)
        } catch let firstError {
            // Auto-fallback to local proxy if core is listening and direct fetch failed.
            if coreStatus.isRunning, await isActiveCoreListening(on: settings.mixedPort) {
                appendLocalLog(level: "info", message: "直连拉取订阅失败，尝试通过本地代理 127.0.0.1:\(settings.mixedPort) 重试…")
                do {
                    return try await SubscriptionFetcher.fetch(from: url, proxyPort: settings.mixedPort)
                } catch {
                    throw firstError
                }
            }
            throw firstError
        }
    }

    public func addProfileFromURL(name: String, url: String, viaProxy: Bool = false) async {
        let placeholderId = UUID()
        refreshingProfileIds.insert(placeholderId)
        defer { refreshingProfileIds.remove(placeholderId) }

        do {
            let fetched = try await fetchSubscriptionWithFallback(url: url, viaProxy: viaProxy)
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = Profile(
                name: trimmedName.isEmpty ? (fetched.suggestedName ?? "新订阅") : trimmedName,
                url: url.trimmingCharacters(in: .whitespacesAndNewlines),
                updatedAt: Date(),
                subscriptionInfo: fetched.subscriptionInfo,
                nodeCount: fetched.summary.nodeCount,
                groupCount: fetched.summary.groupCount,
                ruleCount: fetched.summary.ruleCount
            )
            try storage.saveProfileYAML(fetched.yaml, for: profile)
            profiles.append(profile)
            if activeProfileId == nil {
                activeProfileId = profile.id
            }
            persistState()
            showToast("订阅已添加: \(profile.name)（\(fetched.summary.nodeCount) 节点）")
            if activeProfileId == profile.id {
                await applyConfigAndReload()
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func importLocalProfile(from fileURL: URL) async {
        do {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let normalized = ConfigCompiler.stripBOMAndNormalize(content)
            let summary = SubscriptionSummary.inspect(normalized)
            let name = fileURL.deletingPathExtension().lastPathComponent
            let profile = Profile(
                name: name,
                url: nil,
                updatedAt: Date(),
                nodeCount: summary.nodeCount,
                groupCount: summary.groupCount,
                ruleCount: summary.ruleCount
            )
            try storage.saveProfileYAML(normalized, for: profile)
            profiles.append(profile)
            activeProfileId = profile.id
            persistState()
            showToast("已导入本地配置: \(name)（\(summary.nodeCount) 节点）")
            await applyConfigAndReload()
        } catch {
            errorBanner = "导入配置失败: \(error.localizedDescription)"
        }
    }

    @discardableResult
    public func refreshProfile(_ profile: Profile, viaProxy: Bool = false) async -> Bool {
        guard let url = profile.url, !url.isEmpty else {
            showToast("本地配置无需刷新")
            return false
        }
        guard !refreshingProfileIds.contains(profile.id) else { return false }
        refreshingProfileIds.insert(profile.id)
        defer { refreshingProfileIds.remove(profile.id) }

        do {
            let fetched = try await fetchSubscriptionWithFallback(url: url, viaProxy: viaProxy)

            // Validate before overwriting the saved YAML so a broken upstream response never corrupts a working profile.
            if let binaryURL = storage.locateMihomoBinary(customPath: settings.customMihomoPath) {
                let controllerPort = client != nil ? await client!.port : 19090
                let controllerSecret = client != nil ? await client!.secret : "validate"
                let compiled = ConfigCompiler.compile(
                    baseYAML: fetched.yaml,
                    customRules: customRules,
                    customProxyGroups: customProxyGroups,
                    rawOverrideYAML: rawOverrideYAML,
                    settings: settings,
                    controllerPort: controllerPort,
                    controllerSecret: controllerSecret
                )
                let candidateURL = try storage.writeValidationConfig(compiled)
                try await processManager.validateConfig(
                    binaryURL: binaryURL,
                    dataDir: storage.baseDirectory,
                    configURL: candidateURL
                )
            }

            var updated = profile
            updated.updatedAt = Date()
            if let info = fetched.subscriptionInfo {
                updated.subscriptionInfo = info
            }
            updated.nodeCount = fetched.summary.nodeCount
            updated.groupCount = fetched.summary.groupCount
            updated.ruleCount = fetched.summary.ruleCount
            try storage.saveProfileYAML(fetched.yaml, for: updated)
            if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
                profiles[idx] = updated
            }
            profileErrors.removeValue(forKey: profile.id)
            persistState()
            let viaLabel = viaProxy ? "（经代理）" : ""
            showToast("订阅已更新: \(updated.name)（\(fetched.summary.nodeCount) 节点）\(viaLabel)")
            if activeProfileId == profile.id {
                await applyConfigAndReload()
            }
            return true
        } catch {
            profileErrors[profile.id] = error.localizedDescription
            errorBanner = "\(profile.name) 更新失败: \(error.localizedDescription)"
            appendLocalLog(level: "error", message: "订阅 \(profile.name) 更新失败: \(error.localizedDescription)")
            return false
        }
    }

    public func refreshAllProfiles() async {
        let remotes = profiles.filter(\.isRemote)
        guard !remotes.isEmpty else {
            showToast("没有可更新的远程订阅")
            return
        }
        var succeeded = 0
        var failed = 0
        for profile in remotes {
            if await refreshProfile(profile) {
                succeeded += 1
            } else {
                failed += 1
            }
        }
        if failed == 0 {
            showToast("全部 \(succeeded) 个订阅已更新")
        } else {
            showToast("更新完成：成功 \(succeeded) 个，失败 \(failed) 个")
        }
    }

    public func revealProfileInFinder(_ profile: Profile) {
        let url = storage.profileFileURL(for: profile)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            showToast("配置文件不存在")
        }
    }

    public func switchProfile(_ profile: Profile) async {
        activeProfileId = profile.id
        persistState()
        await applyConfigAndReload()
    }

    public func updateProfile(id: UUID, name: String, url: String?, refreshAfter: Bool) async {
        guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = profiles[idx]
        if !trimmedName.isEmpty {
            updated.name = trimmedName
        }
        updated.url = (trimmedURL?.isEmpty == true) ? nil : trimmedURL
        profiles[idx] = updated
        persistState()
        showToast("已更新订阅信息: \(updated.name)")
        if refreshAfter && updated.isRemote {
            await refreshProfile(updated)
        }
    }

    public func loadProfileYAML(for profile: Profile) -> String {
        storage.loadProfileYAML(for: profile) ?? ""
    }

    public func saveProfileYAMLContent(profileId: UUID, yaml: String) async -> Bool {
        guard let idx = profiles.firstIndex(where: { $0.id == profileId }) else { return false }
        let normalized = ConfigCompiler.stripBOMAndNormalize(yaml)
        guard let binaryURL = storage.locateMihomoBinary(customPath: settings.customMihomoPath) else {
            errorBanner = "未找到 mihomo 内核，无法校验 YAML 配置"
            return false
        }

        do {
            let controllerPort = client != nil ? await client!.port : 19090
            let controllerSecret = client != nil ? await client!.secret : "validate"
            let compiled = ConfigCompiler.compile(
                baseYAML: normalized,
                customRules: customRules,
                customProxyGroups: customProxyGroups,
                rawOverrideYAML: rawOverrideYAML,
                settings: settings,
                controllerPort: controllerPort,
                controllerSecret: controllerSecret
            )
            let candidateURL = try storage.writeValidationConfig(compiled)
            try await processManager.validateConfig(
                binaryURL: binaryURL,
                dataDir: storage.baseDirectory,
                configURL: candidateURL
            )

            let summary = SubscriptionSummary.inspect(normalized)
            var updated = profiles[idx]
            updated.updatedAt = Date()
            updated.nodeCount = summary.nodeCount
            updated.groupCount = summary.groupCount
            updated.ruleCount = summary.ruleCount
            try storage.saveProfileYAML(normalized, for: updated)
            profiles[idx] = updated
            persistState()
            errorBanner = nil

            if activeProfileId == profileId {
                await applyConfigAndReload()
            } else {
                showToast("YAML 已校验并保存")
            }
            return true
        } catch {
            errorBanner = error.localizedDescription
            appendLocalLog(level: "error", message: error.localizedDescription)
            return false
        }
    }

    public func deleteProfile(_ profile: Profile) async {
        storage.deleteProfileYAML(for: profile)
        profileErrors.removeValue(forKey: profile.id)
        profiles.removeAll { $0.id == profile.id }
        if activeProfileId == profile.id {
            activeProfileId = profiles.first?.id
            persistState()
            await applyConfigAndReload()
        } else {
            persistState()
        }
    }

    // MARK: - Custom Rules

    public func addCustomRule(_ rule: CustomRule) async {
        customRules.insert(rule, at: 0)
        await applyConfigAndReload()
    }

    public func addBatchCustomRules(_ rules: [CustomRule]) async {
        guard !rules.isEmpty else { return }
        var added = 0
        for rule in rules.reversed() {
            let duplicate = customRules.contains {
                $0.type == rule.type && $0.payload.lowercased() == rule.payload.lowercased()
            }
            if !duplicate {
                customRules.insert(rule, at: 0)
                added += 1
            }
        }
        if added > 0 {
            showToast("已批量添加 \(added) 条规则")
            await applyConfigAndReload()
        } else {
            showToast("所选规则已全部存在，无需重复添加")
        }
    }

    public func applyRuleTemplate(_ template: RuleTemplate) async {
        let proxyTarget = orderedGroupNames.first { $0 != "GLOBAL" && (proxyNodes[$0]?.isSelectable ?? false) } ?? "PROXY"
        let templateRules = RuleTemplateCatalog.rules(for: template, proxyTarget: proxyTarget)
        var added = 0
        for rule in templateRules.reversed() {
            let duplicate = customRules.contains {
                $0.type == rule.type && $0.payload.lowercased() == rule.payload.lowercased()
            }
            if !duplicate {
                customRules.insert(rule, at: 0)
                added += 1
            }
        }
        if added > 0 {
            showToast("已应用「\(template.displayName)」（新增 \(added) 条）")
            await applyConfigAndReload()
        } else {
            showToast("「\(template.displayName)」的规则已全部存在")
        }
    }

    public func addQuickRuleFromConnection(
        host: String,
        target: String,
        type: CustomRuleType = .domainSuffix
    ) async {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let rule = CustomRule(enabled: true, type: type, payload: trimmed, target: target)
        // Avoid duplicate exact entries.
        customRules.removeAll { $0.type == type && $0.payload.lowercased() == trimmed.lowercased() }
        customRules.insert(rule, at: 0)
        showToast("已添加规则: \(rule.formattedRule)")
        await applyConfigAndReload()
    }

    public func toggleCustomRule(id: UUID) async {
        guard let idx = customRules.firstIndex(where: { $0.id == id }) else { return }
        customRules[idx].enabled.toggle()
        await applyConfigAndReload()
    }

    public func updateCustomRule(_ updated: CustomRule) async {
        guard let idx = customRules.firstIndex(where: { $0.id == updated.id }) else { return }
        customRules[idx] = updated
        showToast("已更新规则")
        await applyConfigAndReload()
    }

    public func deleteCustomRule(id: UUID) async {
        customRules.removeAll { $0.id == id }
        await applyConfigAndReload()
    }

    public func moveCustomRule(from index: Int, direction: Int) async {
        let newIndex = index + direction
        guard customRules.indices.contains(index), customRules.indices.contains(newIndex) else { return }
        customRules.swapAt(index, newIndex)
        await applyConfigAndReload()
    }

    // MARK: - Connections

    public func closeConnection(id: String) async {
        guard let client else { return }
        try? await client.closeConnection(id: id)
    }

    public func closeAllConnections() async {
        guard let client else { return }
        try? await client.closeAllConnections()
        showToast("已断开全部连接")
    }

    // MARK: - Core Binary Management

    public func installMihomoFromGitHub() async {
        isDownloadingCore = true
        errorBanner = nil
        defer { isDownloadingCore = false }

        do {
            let tag = try await MihomoDownloader.downloadLatest(to: storage.installedMihomoURL)
            refreshBinaryLocation()
            showToast("已安装 Mihomo \(tag)")
            await restartCore()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func setCustomMihomoPath(_ path: String) async {
        settings.customMihomoPath = path
        persistState()
        refreshBinaryLocation()
        if binaryPath != nil {
            await restartCore()
        }
    }

    public func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            errorBanner = "设置开机自启失败: \(error.localizedDescription)"
        }
    }

    public func setShowSpeedInMenuBar(_ enabled: Bool) {
        settings.showSpeedInMenuBar = enabled
        persistState()
        onStatusBarNeedsUpdate?()
    }

    public func updateDelayTestConfig(url: String, timeoutMs: Int) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            errorBanner = "测速地址必须是有效的 http/https URL"
            return
        }
        let clampedTimeout = min(15000, max(500, timeoutMs))
        settings.delayTestURL = trimmed
        settings.delayTestTimeoutMs = clampedTimeout
        persistState()
        errorBanner = nil
        showToast("已保存测速配置（超时 \(clampedTimeout) ms）")
    }

    public func exportStateBackup(to url: URL) throws {
        let state = AppPersistedState(
            profiles: profiles,
            activeProfileId: activeProfileId,
            customRules: customRules,
            customProxyGroups: customProxyGroups,
            rawOverrideYAML: rawOverrideYAML,
            settings: settings,
            systemProxyWasActiveByUs: false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: url, options: .atomic)
        showToast("已导出配置备份")
    }

    public func importStateBackup(from url: URL) async throws {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let imported = try decoder.decode(AppPersistedState.self, from: data)
        self.customRules = imported.customRules
        self.customProxyGroups = imported.customProxyGroups
        self.rawOverrideYAML = imported.rawOverrideYAML
        self.settings = imported.settings
        if !imported.profiles.isEmpty {
            let existingById = Set(self.profiles.map(\.id))
            for profile in imported.profiles where !existingById.contains(profile.id) {
                self.profiles.append(profile)
            }
            if let importedActive = imported.activeProfileId,
               self.profiles.contains(where: { $0.id == importedActive }) {
                self.activeProfileId = importedActive
            }
        }
        persistState()
        onStatusBarNeedsUpdate?()
        onActivationPolicyNeedsUpdate?()
        onGlobalHotkeysNeedsUpdate?()
        showToast("已恢复配置备份（规则 \(imported.customRules.count) 条）")
        await applyConfigAndReload()
    }

    // MARK: - Utilities

    public func copyTerminalProxyCommand() {
        let port = settings.mixedPort
        let command = "export https_proxy=http://127.0.0.1:\(port) http_proxy=http://127.0.0.1:\(port) all_proxy=socks5://127.0.0.1:\(port)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        showToast("已复制终端代理命令")
    }

    public func revealDataDirectoryInFinder() {
        try? storage.ensureDirectories()
        NSWorkspace.shared.open(storage.baseDirectory)
    }

    public func openKernelLogFile() {
        let logURL = usingPrivilegedCore
            ? URL(fileURLWithPath: TunHelperManager.logFilePath)
            : storage.mihomoLogURL
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.open(logURL)
        } else {
            showToast("日志文件尚未生成: \(logURL.lastPathComponent)")
        }
    }

    public func clearLogs() {
        pendingLogs.removeAll()
        logs.removeAll()
    }

    public func syncVisibleTabState() {
        if selectedTab == .usage {
            syncUsageSnapshotNow()
        } else if selectedTab == .logs {
            flushPendingLogs()
        }
    }

    private func syncUsageSnapshotNow() {
        usageStore = usageTracker.store
        lastUsagePublishDate = Date()
    }

    private func flushPendingLogs() {
        logFlushTask?.cancel()
        logFlushTask = nil
        guard !pendingLogs.isEmpty else { return }
        logs.append(contentsOf: pendingLogs)
        pendingLogs.removeAll(keepingCapacity: true)
        if logs.count > maxLogCount {
            logs.removeFirst(logs.count - maxLogCount)
        }
        lastLogFlushDate = Date()
    }

    public func clearUsageStats() {
        usageTracker.reset()
        usageStore = usageTracker.store
        saveUsageIfDue(force: true)
        showToast("已清空流量统计")
    }

    private func saveUsageIfDue(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastUsageSaveDate) >= 15 else { return }
        lastUsageSaveDate = now
        let snapshot = usageTracker.store
        let storageCopy = storage
        if force {
            var pruned = snapshot
            pruned.prune()
            try? storageCopy.saveUsageStore(pruned)
        } else {
            Task.detached(priority: .utility) {
                var pruned = snapshot
                pruned.prune()
                try? storageCopy.saveUsageStore(pruned)
            }
        }
    }

    public func showToast(_ message: String) {
        toastMessage = message
        toastClearTask?.cancel()
        toastClearTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    // MARK: - WebSocket Streams

    private func startStreams(with client: MihomoClient) {
        stopStreams()

        let trafficTask = Task { [weak self] in
            let stream = await client.trafficStream()
            for await item in stream {
                if Task.isCancelled { break }
                guard let self else { break }
                self.traffic = item
                self.trafficHistory.append(item)
                if self.trafficHistory.count > 24 {
                    self.trafficHistory.removeFirst(self.trafficHistory.count - 24)
                }
                self.usageSampleHistory.append(item)
                if self.usageSampleHistory.count > 60 {
                    self.usageSampleHistory.removeFirst(self.usageSampleHistory.count - 60)
                }
                if self.settings.showSpeedInMenuBar {
                    self.onStatusBarNeedsUpdate?()
                }
            }
        }

        let connectionsTask = Task { [weak self] in
            let stream = await client.connectionsStream()
            for await snap in stream {
                if Task.isCancelled { break }
                guard let self else { break }
                self.totalUpload = snap.uploadTotal ?? 0
                self.totalDownload = snap.downloadTotal ?? 0
                self.coreMemory = snap.memory ?? 0
                self.isConnectionsStreamAlive = true

                if self.usageTracker.ingest(snapshot: snap) {
                    let now = Date()
                    if self.selectedTab == .usage || now.timeIntervalSince(self.lastUsagePublishDate) >= 10 {
                        self.usageStore = self.usageTracker.store
                        self.lastUsagePublishDate = now
                    }
                    self.saveUsageIfDue()
                }

                // Throttle heavy connection-array updates when Connections tab isn't visible.
                let now = Date()
                if !self.isConnectionsPaused && (self.selectedTab == .connections || now.timeIntervalSince(self.lastConnectionsUpdate) >= 2.0) {
                    self.connections = snap.connections ?? []
                    self.lastConnectionsUpdate = now
                }
            }
        }

        let logLevel = settings.logLevel == .silent ? .error : settings.logLevel
        isLogStreamActive = true
        let logsTask = Task { [weak self] in
            let stream = await client.logsStream(level: logLevel)
            for await entry in stream {
                if Task.isCancelled { break }
                guard let self, !self.isLogsPaused else { continue }
                self.appendLog(entry)
            }
            self?.isLogStreamActive = false
        }

        streamTasks = [trafficTask, connectionsTask, logsTask]
    }

    private func stopStreams() {
        isLogStreamActive = false
        isConnectionsStreamAlive = false
        flushPendingLogs()
        for task in streamTasks {
            task.cancel()
        }
        streamTasks.removeAll()
    }

    private func appendLocalLog(level: String, message: String) {
        guard !isLogsPaused else { return }
        appendLog(MihomoLogEntry(type: level, payload: message), immediate: true)
    }

    private func appendLog(_ entry: MihomoLogEntry, immediate: Bool = false) {
        pendingLogs.append(entry)
        if pendingLogs.count > maxLogCount {
            pendingLogs.removeFirst(pendingLogs.count - maxLogCount)
        }
        let now = Date()
        if immediate || (selectedTab == .logs && now.timeIntervalSince(lastLogFlushDate) >= 0.4) {
            flushPendingLogs()
        } else if selectedTab == .logs && logFlushTask == nil {
            logFlushTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                self.flushPendingLogs()
            }
        }
    }
}
