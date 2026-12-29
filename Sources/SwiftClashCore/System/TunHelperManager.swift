import Foundation

public enum TunHelperStatus: String, Equatable, Sendable {
    case notInstalled
    case installedStopped
    case installedRunning

    public var displayName: String {
        switch self {
        case .notInstalled: return "未安装 Helper"
        case .installedStopped: return "已安装 (未运行)"
        case .installedRunning: return "运行中 (Privileged)"
        }
    }
}

public enum TunHelperError: LocalizedError, Sendable {
    case adminCancelledOrFailed(String)

    public var errorDescription: String? {
        switch self {
        case .adminCancelledOrFailed(let msg):
            return "TUN Helper 操作未完成: \(msg)"
        }
    }
}

/// Manages a lightweight LaunchDaemon helper for TUN mode without requiring a paid
/// Apple Developer NetworkExtension entitlement.
///
/// Installation requests administrator privileges once via `osascript` (Touch ID / password).
public actor TunHelperManager {
    public static let label = "com.swiftclash.helper"
    public static let plistPath = "/Library/LaunchDaemons/com.swiftclash.helper.plist"
    public static let helperDir = "/Library/Application Support/SwiftClashHelper"
    public static let runnerPath = "/Library/Application Support/SwiftClashHelper/run-mihomo.sh"
    public static let activeConfigPath = "/Library/Application Support/SwiftClashHelper/runtime.yaml"
    public static let mihomoCopyPath = "/Library/Application Support/SwiftClashHelper/mihomo"
    public static let dataDirPath = "/Library/Application Support/SwiftClashHelper/data"

    public init() {}

    public func status() -> TunHelperStatus {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Self.plistPath) else {
            return .notInstalled
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["print", "system/\(Self.label)"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0 ? .installedRunning : .installedStopped
        } catch {
            return .installedStopped
        }
    }

    public func installAndStart(binaryURL: URL, configURL: URL) throws {
        let script = """
        set -e
        mkdir -p "\(Self.helperDir)" "\(Self.dataDirPath)"
        cp "\(escapeForShell(binaryURL.path))" "\(Self.mihomoCopyPath)"
        chmod 755 "\(Self.mihomoCopyPath)"
        cp "\(escapeForShell(configURL.path))" "\(Self.activeConfigPath)"
        chmod 644 "\(Self.activeConfigPath)"
        cat > "\(Self.runnerPath)" <<'EOF'
        #!/bin/sh
        exec "\(Self.mihomoCopyPath)" -d "\(Self.dataDirPath)" -f "\(Self.activeConfigPath)"
        EOF
        chmod 755 "\(Self.runnerPath)"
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
            <string>/var/log/swiftclash-helper.log</string>
            <key>StandardErrorPath</key>
            <string>/var/log/swiftclash-helper.err.log</string>
        </dict>
        </plist>
        EOF
        chown root:wheel "\(Self.plistPath)"
        chmod 644 "\(Self.plistPath)"
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        launchctl bootstrap system "\(Self.plistPath)"
        launchctl kickstart -k system/\(Self.label)
        """
        try runAsAdmin(shellScript: script)
    }

    public func stop() throws {
        guard FileManager.default.fileExists(atPath: Self.plistPath) else { return }
        let script = """
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        """
        try runAsAdmin(shellScript: script)
    }

    public func uninstall() throws {
        let script = """
        launchctl bootout system/\(Self.label) 2>/dev/null || true
        rm -f "\(Self.plistPath)"
        rm -rf "\(Self.helperDir)"
        """
        try runAsAdmin(shellScript: script)
    }

    private func runAsAdmin(shellScript: String) throws {
        let escaped = shellScript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")

        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]

        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            throw TunHelperError.adminCancelledOrFailed(error.localizedDescription)
        }

        if proc.terminationStatus != 0 {
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw TunHelperError.adminCancelledOrFailed(err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func escapeForShell(_ path: String) -> String {
        path.replacingOccurrences(of: "\"", with: "\\\"")
    }
}
