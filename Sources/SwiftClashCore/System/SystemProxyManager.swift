import Foundation

public enum SystemProxyError: LocalizedError, Sendable {
    case noServicesUpdated

    public var errorDescription: String? {
        switch self {
        case .noServicesUpdated:
            return "无法更新 macOS 系统代理设置（未找到可用网络服务或权限受限）"
        }
    }
}

public struct ScutilProxyStatus: Equatable, Sendable {
    public let httpEnabled: Bool
    public let httpPort: Int?
    public let httpsEnabled: Bool
    public let httpsPort: Int?
    public let socksEnabled: Bool
    public let socksPort: Int?

    public init(
        httpEnabled: Bool,
        httpPort: Int?,
        httpsEnabled: Bool,
        httpsPort: Int?,
        socksEnabled: Bool = false,
        socksPort: Int? = nil
    ) {
        self.httpEnabled = httpEnabled
        self.httpPort = httpPort
        self.httpsEnabled = httpsEnabled
        self.httpsPort = httpsPort
        self.socksEnabled = socksEnabled
        self.socksPort = socksPort
    }

    public func matches(port: Int) -> Bool {
        httpEnabled && httpPort == port && httpsEnabled && httpsPort == port
    }
}

public actor SystemProxyManager {
    private static let networksetupPath = "/usr/sbin/networksetup"
    private static let scutilPath = "/usr/sbin/scutil"

    /// Services that we explicitly turned proxy on for, so `disable()` cleans up cleanly.
    private var enabledServices: Set<String> = []

    public init() {}

    public func currentStatus() async -> ScutilProxyStatus {
        let result = await AsyncProcessRunner.run(
            executable: Self.scutilPath,
            arguments: ["--proxy"],
            timeoutSeconds: 3.0
        )
        guard result.exitCode == 0 else {
            return ScutilProxyStatus(httpEnabled: false, httpPort: nil, httpsEnabled: false, httpsPort: nil)
        }
        return Self.parseScutilProxyOutput(result.stdout)
    }

    public static func parseScutilProxyOutput(_ output: String) -> ScutilProxyStatus {
        var values: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let val = parts[1].trimmingCharacters(in: .whitespaces)
            values[key] = val
        }
        return ScutilProxyStatus(
            httpEnabled: values["HTTPEnable"] == "1",
            httpPort: values["HTTPPort"].flatMap(Int.init),
            httpsEnabled: values["HTTPSEnable"] == "1",
            httpsPort: values["HTTPSPort"].flatMap(Int.init),
            socksEnabled: values["SOCKSEnable"] == "1",
            socksPort: values["SOCKSPort"].flatMap(Int.init)
        )
    }

    /// Parses `PrimaryInterface : en0` from `scutil` `show State:/Network/Global/IPv4`.
    public static func parsePrimaryInterface(from scutilIPv4Output: String) -> String? {
        for line in scutilIPv4Output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("PrimaryInterface") {
                let parts = trimmed.split(separator: ":", maxSplits: 1)
                if parts.count == 2 {
                    let iface = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    return iface.isEmpty ? nil : iface
                }
            }
        }
        return nil
    }

    /// Parses `networksetup -listnetworkserviceorder` into `(serviceName, bsdDevice)` pairs,
    /// skipping `*` disabled items and virtual VPN entries without a physical device.
    public static func parseServiceMap(from serviceOrderOutput: String) -> [(name: String, device: String)] {
        var result: [(name: String, device: String)] = []
        var pendingName: String?

        for rawLine in serviceOrderOutput.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                pendingName = nil
                continue
            }
            if line.hasPrefix("An asterisk") {
                continue
            }

            if line.hasPrefix("("), !line.hasPrefix("(Hardware Port:") {
                guard let closeIdx = line.firstIndex(of: ")") else {
                    pendingName = nil
                    continue
                }
                let marker = line[line.index(after: line.startIndex)..<closeIdx].trimmingCharacters(in: .whitespaces)
                if marker == "*" {
                    pendingName = nil
                    continue
                }
                let name = line[line.index(after: closeIdx)...].trimmingCharacters(in: .whitespaces)
                pendingName = name.isEmpty ? nil : name
                continue
            }

            if let name = pendingName, line.hasPrefix("(Hardware Port:"), line.hasSuffix(")") {
                if let deviceRange = line.range(of: "Device:") {
                    let afterDevice = line[deviceRange.upperBound..<line.index(before: line.endIndex)]
                    let device = afterDevice.trimmingCharacters(in: .whitespaces)
                    if !device.isEmpty {
                        result.append((name: name, device: device))
                    }
                }
                pendingName = nil
            }
        }

        return result
    }

    public static func parseHardwareServices(from serviceOrderOutput: String) -> [String] {
        parseServiceMap(from: serviceOrderOutput).map(\.name)
    }

    public func listEnabledServices() async -> [String] {
        let map = await fetchServiceMap()
        return map.map(\.name)
    }

    /// Resolves ONLY the active primary network service (e.g. `Wi-Fi` for `en0`) so proxy toggles
    /// complete in ~200ms without touching unplugged adapters or virtual VPN services.
    public func resolvePrimaryService() async -> String? {
        async let ipv4Result = AsyncProcessRunner.run(
            executable: Self.scutilPath,
            arguments: [],
            input: "show State:/Network/Global/IPv4\n",
            timeoutSeconds: 2.0
        )
        async let orderResult = AsyncProcessRunner.run(
            executable: Self.networksetupPath,
            arguments: ["-listnetworkserviceorder"],
            timeoutSeconds: 3.0
        )

        let (ipv4, order) = await (ipv4Result, orderResult)
        let serviceMap = Self.parseServiceMap(from: order.stdout)
        guard !serviceMap.isEmpty else { return nil }

        if let primaryDevice = Self.parsePrimaryInterface(from: ipv4.stdout),
           let matched = serviceMap.first(where: { $0.device == primaryDevice }) {
            return matched.name
        }

        if let wifi = serviceMap.first(where: { $0.name == "Wi-Fi" }) {
            return wifi.name
        }

        return serviceMap.first?.name
    }

    public func readCurrentBypassDomains() async -> [String] {
        guard let service = await resolvePrimaryService() else { return [] }
        return await readBypassDomains(for: service)
    }

    private func readBypassDomains(for service: String) async -> [String] {
        let result = await AsyncProcessRunner.run(
            executable: Self.networksetupPath,
            arguments: ["-getproxybypassdomains", service],
            timeoutSeconds: 3.0
        )
        guard result.exitCode == 0 else { return [] }

        var list: [String] = []
        var seen: Set<String> = []
        for rawLine in result.stdout.split(separator: "\n") {
            let entry = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }
            if entry.lowercased().contains("there aren't any bypass domains") { continue }
            if seen.insert(entry).inserted {
                list.append(entry)
            }
        }
        return list
    }

    public func enable(host: String = "127.0.0.1", port: Int, bypassDomains: [String]) async throws {
        guard let service = await resolvePrimaryService() else {
            throw SystemProxyError.noServicesUpdated
        }

        let portStr = String(port)
        // `-setwebproxy`, `-setsecurewebproxy`, and `-setsocksfirewallproxy` already turn each proxy ON.
        let web = await AsyncProcessRunner.run(
            executable: Self.networksetupPath,
            arguments: ["-setwebproxy", service, host, portStr],
            timeoutSeconds: 4.0
        )
        let secure = await AsyncProcessRunner.run(
            executable: Self.networksetupPath,
            arguments: ["-setsecurewebproxy", service, host, portStr],
            timeoutSeconds: 4.0
        )
        let socks = await AsyncProcessRunner.run(
            executable: Self.networksetupPath,
            arguments: ["-setsocksfirewallproxy", service, host, portStr],
            timeoutSeconds: 4.0
        )

        let desiredBypass = bypassDomains
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !desiredBypass.isEmpty {
            let currentBypass = await readBypassDomains(for: service)
            if currentBypass != desiredBypass {
                _ = await AsyncProcessRunner.run(
                    executable: Self.networksetupPath,
                    arguments: ["-setproxybypassdomains", service] + desiredBypass,
                    timeoutSeconds: 4.0
                )
            }
        }

        guard web.exitCode == 0 && secure.exitCode == 0 && socks.exitCode == 0 else {
            throw SystemProxyError.noServicesUpdated
        }

        enabledServices.insert(service)
    }

    public func disable() async {
        var targets = enabledServices
        if let primary = await resolvePrimaryService() {
            targets.insert(primary)
        }
        enabledServices.removeAll()

        for service in targets {
            _ = await AsyncProcessRunner.run(
                executable: Self.networksetupPath,
                arguments: ["-setwebproxystate", service, "off"],
                timeoutSeconds: 3.0
            )
            _ = await AsyncProcessRunner.run(
                executable: Self.networksetupPath,
                arguments: ["-setsecurewebproxystate", service, "off"],
                timeoutSeconds: 3.0
            )
            _ = await AsyncProcessRunner.run(
                executable: Self.networksetupPath,
                arguments: ["-setsocksfirewallproxystate", service, "off"],
                timeoutSeconds: 3.0
            )
        }
    }

    /// Bounded synchronous cleanup strictly for `applicationWillTerminate` (primary service only, <= ~1.5s total).
    public static func disableSync() {
        let ipv4 = AsyncProcessRunner.runSyncWithTimeout(
            executable: scutilPath,
            arguments: [],
            input: "show State:/Network/Global/IPv4\n",
            timeoutSeconds: 0.4
        )
        let order = AsyncProcessRunner.runSyncWithTimeout(
            executable: networksetupPath,
            arguments: ["-listnetworkserviceorder"],
            timeoutSeconds: 0.5
        )
        let map = parseServiceMap(from: order.stdout)
        let service: String?
        if let primaryDevice = parsePrimaryInterface(from: ipv4.stdout),
           let matched = map.first(where: { $0.device == primaryDevice }) {
            service = matched.name
        } else {
            service = map.first(where: { $0.name == "Wi-Fi" })?.name ?? map.first?.name
        }

        guard let target = service else { return }
        _ = AsyncProcessRunner.runSyncWithTimeout(
            executable: networksetupPath,
            arguments: ["-setwebproxystate", target, "off"],
            timeoutSeconds: 0.5
        )
        _ = AsyncProcessRunner.runSyncWithTimeout(
            executable: networksetupPath,
            arguments: ["-setsecurewebproxystate", target, "off"],
            timeoutSeconds: 0.5
        )
        _ = AsyncProcessRunner.runSyncWithTimeout(
            executable: networksetupPath,
            arguments: ["-setsocksfirewallproxystate", target, "off"],
            timeoutSeconds: 0.5
        )
    }

    private func fetchServiceMap() async -> [(name: String, device: String)] {
        let order = await AsyncProcessRunner.run(
            executable: Self.networksetupPath,
            arguments: ["-listnetworkserviceorder"],
            timeoutSeconds: 3.0
        )
        return Self.parseServiceMap(from: order.stdout)
    }
}
