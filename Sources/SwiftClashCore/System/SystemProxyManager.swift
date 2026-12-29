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
        Self.listEnabledServicesSync()
    }

    public func enable(host: String = "127.0.0.1", port: Int, bypassDomains: [String]) throws {
        let services = Self.listEnabledServicesSync()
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
        let services = listEnabledServicesSync()
        for service in services {
            runNetworkSetup(["-setwebproxystate", service, "off"])
            runNetworkSetup(["-setsecurewebproxystate", service, "off"])
            runNetworkSetup(["-setsocksfirewallproxystate", service, "off"])
        }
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
