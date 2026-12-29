import Foundation

public actor SystemProxyManager {
    private static let networksetupPath = "/usr/sbin/networksetup"

    public init() {}

    public func listEnabledServices() -> [String] {
        Self.listEnabledServicesSync()
    }

    public func enable(host: String = "127.0.0.1", port: Int, bypassDomains: [String]) throws {
        let services = Self.listEnabledServicesSync()
        let portStr = String(port)
        let bypass = bypassDomains.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        for service in services {
            Self.runNetworkSetup(["-setwebproxy", service, host, portStr])
            Self.runNetworkSetup(["-setwebproxystate", service, "on"])
            Self.runNetworkSetup(["-setsecurewebproxy", service, host, portStr])
            Self.runNetworkSetup(["-setsecurewebproxystate", service, "on"])
            Self.runNetworkSetup(["-setsocksfirewallproxy", service, host, portStr])
            Self.runNetworkSetup(["-setsocksfirewallproxystate", service, "on"])
            if !bypass.isEmpty {
                Self.runNetworkSetup(["-setproxybypassdomains", service] + bypass)
            }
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
