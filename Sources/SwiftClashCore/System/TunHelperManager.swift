import Darwin
import Foundation

public struct PrivilegedHelperCredentials: Codable, Equatable, Sendable {
    public let port: Int
    public let secret: String

    public init(port: Int, secret: String) {
        self.port = port
        self.secret = secret
    }
}

public enum TunHelperStatus: String, Equatable, Sendable {
    case notInstalled
    case installedStopped
    case installedRunning

    public var displayName: String {
        switch self {
        case .notInstalled: return "未安装（非 root 模式）"
        case .installedStopped: return "已安装（未运行）"
        case .installedRunning: return "运行中（root 特权服务）"
        }
    }
}

public enum TunHelperError: LocalizedError, Sendable {
    case adminCancelledOrFailed(String)

    public var errorDescription: String? {
        switch self {
        case .adminCancelledOrFailed(let msg):
            return "特权核心服务操作未完成: \(msg)"
        }
    }
}

/// Manages a lightweight root LaunchDaemon helper (`com.swiftclash.helper`) for running `mihomo`
/// with UID 0 privileges without requiring a paid Apple Developer NetworkExtension entitlement.
///
/// Running as UID 0 enables macOS 27+ `PROCESS-NAME` matching (`net.inet.tcp.pcblist_n`),
/// instant port-7890 handoffs across root daemons, and seamless TUN toggling.
/// Installation requests administrator privileges once via `osascript` (Touch ID / password).
public actor TunHelperManager {
    public static let label = "com.swiftclash.helper"
    public static let plistPath = "/Library/LaunchDaemons/com.swiftclash.helper.plist"
    public static let helperDir = "/Library/Application Support/SwiftClashHelper"
    public static let mihomoCopyPath = "/Library/Application Support/SwiftClashHelper/mihomo"
    public static let runnerPath = "/Library/Application Support/SwiftClashHelper/run-mihomo.sh"
    public static let dataDirPath = "/Library/Application Support/SwiftClashHelper/data"
    public static let configDirPath = "/Library/Application Support/SwiftClashHelper/config"
    public static let activeConfigPath = "/Library/Application Support/SwiftClashHelper/config/runtime.yaml"
    public static let credentialsPath = "/Library/Application Support/SwiftClashHelper/config/controller.json"
    public static let logFilePath = "/var/log/swiftclash-helper.log"
    public static let newsyslogConfPath = "/etc/newsyslog.d/com.swiftclash.helper.conf"

    /// macOS `newsyslog` config that rotates `/var/log/swiftclash-helper.log` at 5 MB,
    /// keeps 3 gzipped archives, and uses `N` (no signal) so `mihomo` isn't disturbed.
    public static let newsyslogConfContent = """
    # logfilename                      [owner:group]  mode  count  size(KB)  when  flags
    /var/log/swiftclash-helper.log     root:wheel     644   3      5120      *     ZN
    """

    public static func currentLogFileSizeBytes(usingPrivilegedCore: Bool, fallbackURL: URL) -> Int64? {
        let path = usingPrivilegedCore ? logFilePath : fallbackURL.path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else {
            return nil
        }
        return size.int64Value
    }

    public init() {}

    public func status() async -> TunHelperStatus {
        guard FileManager.default.fileExists(atPath: Self.plistPath) else {
            return .notInstalled
        }
        let result = await AsyncProcessRunner.run(
            executable: "/bin/launchctl",
            arguments: ["print", "system/\(Self.label)"],
            timeoutSeconds: 3.0
        )
        return result.exitCode == 0 ? .installedRunning : .installedStopped
    }

    public func loadCredentials() -> PrivilegedHelperCredentials? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: Self.credentialsPath)) else {
            return nil
        }
        return try? JSONDecoder().decode(PrivilegedHelperCredentials.self, from: data)
    }

    public func writeRuntimeConfig(_ yaml: String) throws {
        let configURL = URL(fileURLWithPath: Self.activeConfigPath)
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
    }

    public func lastLogError() -> String? {
        let logURL = URL(fileURLWithPath: Self.logFilePath)
        guard let handle = try? FileHandle(forReadingFrom: logURL) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let tailBytes: UInt64 = 8192
        let offset = fileSize > tailBytes ? fileSize - tailBytes : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let lines = text.split(separator: "\n").map(String.init)
        return lines.last { line in
            let lower = line.lowercased()
            return lower.contains("level=error")
                || lower.contains("server error")
                || lower.contains("bind:")
                || lower.contains("address already in use")
        }
    }

    public func installAndStart(
        binaryURL: URL,
        initialConfigYAML: String,
        credentials: PrivilegedHelperCredentials,
        userDataDir: URL,
        scratchDir: URL
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: scratchDir, withIntermediateDirectories: true)

        let tempConfigURL = scratchDir.appendingPathComponent("helper-runtime-\(UUID().uuidString).yaml")
        let tempCredsURL = scratchDir.appendingPathComponent("helper-controller-\(UUID().uuidString).json")
        let tempScriptURL = scratchDir.appendingPathComponent("install-helper-\(UUID().uuidString).sh")
        defer {
            try? fm.removeItem(at: tempConfigURL)
            try? fm.removeItem(at: tempCredsURL)
            try? fm.removeItem(at: tempScriptURL)
        }

        try initialConfigYAML.write(to: tempConfigURL, atomically: true, encoding: .utf8)
        let credsData = try JSONEncoder().encode(credentials)
        try credsData.write(to: tempCredsURL, options: .atomic)

        let uid = Darwin.getuid()
        let gid = Darwin.getgid()

        let script = """
        #!/bin/sh
        set -e
        mkdir -p "\(Self.helperDir)" "\(Self.dataDirPath)" "\(Self.configDirPath)"
        chown root:wheel "\(Self.helperDir)" "\(Self.dataDirPath)"
        chmod 755 "\(Self.helperDir)" "\(Self.dataDirPath)"

        cp "\(escapeForShell(binaryURL.path))" "\(Self.mihomoCopyPath)"
        chown root:wheel "\(Self.mihomoCopyPath)"
        chmod 755 "\(Self.mihomoCopyPath)"

        for f in Country.mmdb geoip.dat geosite.dat ASN.mmdb cache.db; do
            SRC="\(escapeForShell(userDataDir.path))/$f"
            DST="\(Self.dataDirPath)/$f"
            if [ -f "$SRC" ] && [ ! -f "$DST" ]; then
                cp "$SRC" "$DST"
                chown root:wheel "$DST"
                chmod 644 "$DST"
            fi
        done

        cp "\(escapeForShell(tempConfigURL.path))" "\(Self.activeConfigPath)"
        cp "\(escapeForShell(tempCredsURL.path))" "\(Self.credentialsPath)"
        chown \(uid):\(gid) "\(Self.configDirPath)" "\(Self.activeConfigPath)" "\(Self.credentialsPath)"
        chmod 700 "\(Self.configDirPath)"
        chmod 600 "\(Self.activeConfigPath)" "\(Self.credentialsPath)"

        cat > "\(Self.runnerPath)" <<'EOF'
        #!/bin/sh
        export SAFE_PATHS="\(Self.configDirPath)"
        exec "\(Self.mihomoCopyPath)" -d "\(Self.dataDirPath)" -f "\(Self.activeConfigPath)"
        EOF
        chown root:wheel "\(Self.runnerPath)"
        chmod 755 "\(Self.runnerPath)"

        touch "\(Self.logFilePath)"
        chown root:wheel "\(Self.logFilePath)"
        chmod 644 "\(Self.logFilePath)"

        mkdir -p /etc/newsyslog.d
        cat > "\(Self.newsyslogConfPath)" <<'EOF'
        \(Self.newsyslogConfContent)
        EOF
        chown root:wheel "\(Self.newsyslogConfPath)"
        chmod 644 "\(Self.newsyslogConfPath)"

        cat > "\(Self.plistPath)" <<'EOF'
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(Self.label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(Self.runnerPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardOutPath</key>
            <string>\(Self.logFilePath)</string>
            <key>StandardErrorPath</key>
            <string>\(Self.logFilePath)</string>
        </dict>
        </plist>
        EOF
        chown root:wheel "\(Self.plistPath)"
        chmod 644 "\(Self.plistPath)"

        launchctl bootout system/\(Self.label) 2>/dev/null || true
        launchctl bootstrap system "\(Self.plistPath)"
        launchctl kickstart -k system/\(Self.label)
        """
        try script.write(to: tempScriptURL, atomically: true, encoding: .utf8)
        try await runAsAdmin(scriptURL: tempScriptURL)
    }

    public func stop() async throws {
        guard FileManager.default.fileExists(atPath: Self.plistPath) else { return }
        let script = """
        #!/bin/sh
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        """
        try await runAsAdminScriptContent(script)
    }

    public func uninstall() async throws {
        let script = """
        #!/bin/sh
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        rm -f "\(Self.plistPath)" "\(Self.logFilePath)" "\(Self.newsyslogConfPath)"
        rm -rf "\(Self.helperDir)"
        """
        try await runAsAdminScriptContent(script)
    }

    /// Synchronous best-effort listener shutdown for `applicationWillTerminate` when privileged core is active.
    public static func disableListenersSync() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: credentialsPath)),
              let creds = try? JSONDecoder().decode(PrivilegedHelperCredentials.self, from: data) else {
            return
        }
        _ = AsyncProcessRunner.runSyncWithTimeout(
            executable: "/usr/bin/curl",
            arguments: [
                "-sS",
                "-m", "1",
                "-X", "PATCH",
                "-H", "Authorization: Bearer \(creds.secret)",
                "-H", "Content-Type: application/json",
                "-d", "{\"mixed-port\":0,\"tun\":{\"enable\":false}}",
                "http://127.0.0.1:\(creds.port)/configs"
            ],
            timeoutSeconds: 1.2
        )
    }

    private func runAsAdminScriptContent(_ script: String) async throws {
        let tempScriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftclash-helper-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: tempScriptURL) }
        try script.write(to: tempScriptURL, atomically: true, encoding: .utf8)
        try await runAsAdmin(scriptURL: tempScriptURL)
    }

    private func runAsAdmin(scriptURL: URL) async throws {
        let escapedPath = scriptURL.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"/bin/sh \" & quoted form of \"\(escapedPath)\" with administrator privileges"

        let result = await AsyncProcessRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", appleScript],
            timeoutSeconds: 90.0
        )

        if result.timedOut {
            throw TunHelperError.adminCancelledOrFailed("管理员授权超时")
        }
        if result.exitCode != 0 {
            let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TunHelperError.adminCancelledOrFailed(err.isEmpty ? "退出码 \(result.exitCode)" : err)
        }
    }

    private func escapeForShell(_ path: String) -> String {
        path.replacingOccurrences(of: "\"", with: "\\\"")
    }
}
