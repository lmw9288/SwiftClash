import Darwin
import Foundation
import Security

public enum MihomoProcessError: LocalizedError, Sendable {
    case binaryNotFound
    case portAllocationFailed
    case validationFailed(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "未找到 mihomo 内核二进制文件，请在设置中下载或指定路径"
        case .portAllocationFailed:
            return "无法分配本地控制端口"
        case .validationFailed(let output):
            return "配置校验失败（已保留当前可用配置）：\n\(output)"
        case .launchFailed(let message):
            return "启动 mihomo 失败: \(message)"
        }
    }
}

public actor MihomoProcessManager {
    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private let pidFileURL: URL

    public private(set) var activePort: Int?
    public private(set) var activeSecret: String?
    public private(set) var activePID: Int32?
    public private(set) var isRunning: Bool = false

    public init(pidFileURL: URL) {
        self.pidFileURL = pidFileURL
    }

    /// Finds an available ephemeral TCP port on 127.0.0.1.
    public static func findFreeLocalPort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw MihomoProcessError.portAllocationFailed
        }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(0).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw MihomoProcessError.portAllocationFailed
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else {
            throw MihomoProcessError.portAllocationFailed
        }

        return Int(UInt16(bigEndian: boundAddr.sin_port))
    }

    /// Returns `true` if no active TCP listener owns `port` and it can be bound with `SO_REUSEADDR`
    /// (avoids false positives from lingering `TIME_WAIT` sockets after a proxy restart).
    public static func isLocalPortAvailable(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        if hasActiveTCPListener(address: "127.0.0.1", port: port) {
            return false
        }
        return canBindIPv4WithReuseAddr(address: "127.0.0.1", port: port)
    }

    private static func hasActiveTCPListener(address: String, port: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr(address))

        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult == 0 {
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let polled = Darwin.poll(&pfd, 1, 150)
        guard polled > 0 else {
            return false
        }

        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 {
            return soError == 0
        }
        return false
    }

    private static func canBindIPv4WithReuseAddr(address: String, port: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr(address))

        let result = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    /// Returns `preferred` if free, otherwise the first available port in `fallbackRange` (or an ephemeral port).
    public static func resolveAvailableProxyPort(
        preferred: Int,
        fallbackRange: ClosedRange<Int> = 7897...7950
    ) -> Int {
        if isLocalPortAvailable(preferred) {
            return preferred
        }
        for candidate in fallbackRange where candidate != preferred {
            if isLocalPortAvailable(candidate) {
                return candidate
            }
        }
        return (try? findFreeLocalPort()) ?? preferred
    }

    /// Generates a 32-character cryptographically random hex string for `external-controller` secret.
    public static func generateRandomSecret(byteCount: Int = 16) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// Reaps any stale SwiftClash-managed `mihomo` process recorded in `pidFileURL`.
    public func cleanupStaleProcess() {
        guard let content = try? String(contentsOf: pidFileURL, encoding: .utf8),
              let pid = Int32(content.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else {
            return
        }
        defer { try? FileManager.default.removeItem(at: pidFileURL) }

        // Only terminate if the PID is still alive and looks like mihomo.
        if kill(pid, 0) == 0 && Self.processNameContainsMihomo(pid: pid) {
            kill(pid, SIGTERM)
            for _ in 0..<10 {
                if kill(pid, 0) != 0 { return }
                usleep(100_000)
            }
            kill(pid, SIGKILL)
        }
    }

    private static func processNameContainsMihomo(pid: Int32) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-p", String(pid), "-o", "comm="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = (String(data: data, encoding: .utf8) ?? "").lowercased()
            return output.contains("mihomo") || output.contains("clash")
        } catch {
            return false
        }
    }

    /// Runs `mihomo -t -d <dataDir> -f <configURL>` to validate a candidate config before applying it.
    public func validateConfig(binaryURL: URL, dataDir: URL, configURL: URL) throws {
        let task = Process()
        task.executableURL = binaryURL
        task.arguments = ["-t", "-d", dataDir.path, "-f", configURL.path]

        let outPipe = Pipe()
        let errPipe = Pipe()
        task.standardOutput = outPipe
        task.standardError = errPipe

        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            throw MihomoProcessError.validationFailed(error.localizedDescription)
        }

        if task.terminationStatus != 0 {
            let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let combined = [stdout, stderr]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw MihomoProcessError.validationFailed(combined.isEmpty ? "退出码 \(task.terminationStatus)" : combined)
        }
    }

    public func start(
        binaryURL: URL,
        dataDir: URL,
        configURL: URL,
        port: Int,
        secret: String,
        onLogLine: @escaping @Sendable (String) -> Void,
        onUnexpectedExit: @escaping @Sendable (Int32) -> Void
    ) throws {
        stop()
        cleanupStaleProcess()

        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = ["-d", dataDir.path, "-f", configURL.path]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") {
                onLogLine(String(line))
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") {
                onLogLine(String(line))
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            let terminatedPID = terminated.processIdentifier
            let status = terminated.terminationStatus
            let wasUnexpected = status != 0 && status != 15 && status != 9
            Task {
                await self?.handleTermination(pid: terminatedPID, status: status, unexpected: wasUnexpected, callback: onUnexpectedExit)
            }
        }

        do {
            try proc.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            throw MihomoProcessError.launchFailed(error.localizedDescription)
        }

        self.process = proc
        self.stdoutPipe = outPipe
        self.stderrPipe = errPipe
        self.activePort = port
        self.activeSecret = secret
        self.activePID = proc.processIdentifier
        self.isRunning = true

        try? String(proc.processIdentifier).write(to: pidFileURL, atomically: true, encoding: .utf8)
    }

    /// Returns `true` only if **this exact managed `mihomo` PID** is listening on TCP `port`.
    public func isListening(on port: Int) -> Bool {
        guard let pid = activePID, kill(pid, 0) == 0 else { return false }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            return output.contains("LISTEN")
        } catch {
            return false
        }
    }

    private func handleTermination(pid: Int32, status: Int32, unexpected: Bool, callback: @escaping @Sendable (Int32) -> Void) {
        // Ignore stale exit callbacks from a previously stopped/restarted process.
        guard self.activePID == pid else { return }
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        stderrPipe = nil
        process = nil
        activePID = nil
        isRunning = false
        try? FileManager.default.removeItem(at: pidFileURL)
        if unexpected {
            callback(status)
        }
    }

    public func stop() {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil

        if let proc = process, proc.isRunning {
            proc.terminationHandler = nil
            let pid = proc.processIdentifier
            proc.terminate()
            let deadline = Date().addingTimeInterval(1.5)
            while proc.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
        }

        process = nil
        stdoutPipe = nil
        stderrPipe = nil
        activePort = nil
        activeSecret = nil
        activePID = nil
        isRunning = false
        try? FileManager.default.removeItem(at: pidFileURL)
    }

    /// Synchronous best-effort termination for `applicationWillTerminate`.
    public static func stopSync(pidFileURL: URL) {
        guard let content = try? String(contentsOf: pidFileURL, encoding: .utf8),
              let pid = Int32(content.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else {
            return
        }
        if kill(pid, 0) == 0 && processNameContainsMihomo(pid: pid) {
            kill(pid, SIGTERM)
            for _ in 0..<10 {
                if kill(pid, 0) != 0 { break }
                usleep(50_000)
            }
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
        try? FileManager.default.removeItem(at: pidFileURL)
    }
}
