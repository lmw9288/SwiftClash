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

    public init(httpEnabled: Bool, httpPort: Int?, httpsEnabled: Bool, httpsPort: Int?) {
        self.httpEnabled = httpEnabled
        self.httpPort = httpPort
        self.httpsEnabled = httpsEnabled
        self.httpsPort = httpsPort
    }
}

public actor SystemProxyManager {
    private static let networksetupPath = "/usr/sbin/networksetup"

    public init() {}

    public func currentStatus() -> ScutilProxyStatus {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/scutil")
        proc.arguments = ["--proxy"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            return Self.parseScutilProxyOutput(output)
        } catch {
            return ScutilProxyStatus(httpEnabled: false, httpPort: nil, httpsEnabled: false, httpsPort: nil)
        }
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
            httpsPort: values["HTTPSPort"].flatMap(Int.init)
        )
    }

    public func listEnabledServices() -> [String] {
        Self.targetServicesSync()
    }

    public func readCurrentBypassDomains() -> [String] {
        let services = Self.targetServicesSync()
        // Prioritize Wi-Fi when present.
        let ordered = services.sorted { a, b in
            if a == "Wi-Fi" { return true }
            if b == "Wi-Fi" { return false }
            return a < b
        }

        var result: [String] = []
        var seen: Set<String> = []

        for service in ordered {
            let output = Self.runNetworkSetupCapturing(["-getproxybypassdomains", service])
            for rawLine in output.split(separator: "\n") {
                let entry = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty else { continue }
                if entry.lowercased().contains("there aren't any bypass domains") { continue }
                if seen.insert(entry).inserted {
                    result.append(entry)
                }
            }
        }
        return result
    }

    public func enable(host: String = "127.0.0.1", port: Int, bypassDomains: [String]) throws {
        let services = Self.targetServicesSync()
        let portStr = String(port)
        let bypass = bypassDomains.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        var succeededCount = 0
        for service in services {
            let webStatus = Self.runNetworkSetup(["-setwebproxy", service, host, portStr])
            let webOn = Self.runNetworkSetup(["-setwebproxystate", service, "on"])
            let secureStatus = Self.runNetworkSetup(["-setsecurewebproxy", service, host, portStr])
            let secureOn = Self.runNetworkSetup(["-setsecurewebproxystate", service, "on"])
            let socksStatus = Self.runNetworkSetup(["-setsocksfirewallproxy", service, host, portStr])
            let socksOn = Self.runNetworkSetup(["-setsocksfirewallproxystate", service, "on"])
            if !bypass.isEmpty {
                Self.runNetworkSetup(["-setproxybypassdomains", service] + bypass)
            }
            if webStatus == 0 && webOn == 0 && secureStatus == 0 && secureOn == 0 && socksStatus == 0 && socksOn == 0 {
                succeededCount += 1
            }
        }

        if succeededCount == 0 {
            throw SystemProxyError.noServicesUpdated
        }
    }

    public func disable() {
        Self.disableSync()
    }

    /// Synchronous best-effort cleanup used in `applicationWillTerminate` and crash recovery.
    public static func disableSync() {
        let services = targetServicesSync()
        for service in services {
            runNetworkSetup(["-setwebproxystate", service, "off"])
            runNetworkSetup(["-setsecurewebproxystate", service, "off"])
            runNetworkSetup(["-setsocksfirewallproxystate", service, "off"])
        }
    }

    /// Parses `networksetup -listnetworkserviceorder` and returns only enabled services backed by
    /// a real network device (filters out `*` disabled items and empty-device virtual VPN entries).
    public static func parseHardwareServices(from serviceOrderOutput: String) -> [String] {
        var result: [String] = []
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

            // Service header line: e.g. "(4) Wi-Fi" or "(*) Disabled Service"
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

            // Hardware line: e.g. "(Hardware Port: Wi-Fi, Device: en0)"
            if let name = pendingName, line.hasPrefix("(Hardware Port:"), line.hasSuffix(")") {
                if let deviceRange = line.range(of: "Device:") {
                    let afterDevice = line[deviceRange.upperBound..<line.index(before: line.endIndex)]
                    let device = afterDevice.trimmingCharacters(in: .whitespaces)
                    if !device.isEmpty {
                        result.append(name)
                    }
                }
                pendingName = nil
            }
        }

        return result
    }

    private static func targetServicesSync() -> [String] {
        let orderOutput = runNetworkSetupCapturing(["-listnetworkserviceorder"])
        let hardware = parseHardwareServices(from: orderOutput)
        if !hardware.isEmpty {
            return hardware
        }
        return listEnabledServicesSync()
    }

    private static func listEnabledServicesSync() -> [String] {
        let output = runNetworkSetupCapturing(["-listallnetworkservices"])
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return lines.compactMap { line in
            guard !line.isEmpty else { return nil }
            // Skip header ("An asterisk (*) denotes that a network service is disabled.")
            if line.hasPrefix("An asterisk") { return nil }
            // Skip disabled services marked with leading `*`.
            if line.hasPrefix("*") { return nil }
            return line
        }
    }

    @discardableResult
    private static func runNetworkSetup(_ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: networksetupPath)
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }

    private static func runNetworkSetupCapturing(_ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: networksetupPath)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}
