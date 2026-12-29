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
    public private(set) var lastStartupError: String?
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

    /// Returns `true` if no active TCP listener owns `port`.
    /// Intentionally ignores `TIME_WAIT` sockets because Go's `net.Listen` inside `mihomo`
    /// sets `SO_REUSEADDR` natively and binds `TIME_WAIT` ports immediately.
    public static func isLocalPortAvailable(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        return !hasActiveTCPListener(address: "127.0.0.1", port: port)
    }

    /// Returns `true` if the current UID can actually `bind()` `127.0.0.1:<port>` with `SO_REUSEADDR`
    /// (matching Go's `net.Listen` inside `mihomo`). Returns `false` when root-owned `FIN_WAIT_2` /
    /// `TIME_WAIT` PCBs linger on XNU after a privileged proxy exits.
    public static func canBindLoopback(_ port: Int) -> Bool {
        guard (1...65535).contains(port) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bindResult == 0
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
        let polled = Darwin.poll(&pfd, 1, 80)
        if polled == 0 {
            // Loopback EINPROGRESS that didn't immediately ECONNREFUSED indicates a full/busy listener backlog.
            return true
        }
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
    public func cleanupStaleProcess() async {
        guard let content = try? String(contentsOf: pidFileURL, encoding: .utf8),
              let pid = Int32(content.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else {
            return
        }
        defer { try? FileManager.default.removeItem(at: pidFileURL) }

        guard kill(pid, 0) == 0 else { return }
        let isMihomo = await Self.processNameContainsMihomoAsync(pid: pid)
        if isMihomo {
            kill(pid, SIGTERM)
            for _ in 0..<10 {
                if kill(pid, 0) != 0 { return }
                try? await Task.sleep(for: .milliseconds(80))
            }
            kill(pid, SIGKILL)
        }
    }

    private static func processNameContainsMihomoAsync(pid: Int32) async -> Bool {
        let result = await AsyncProcessRunner.run(
            executable: "/bin/ps",
            arguments: ["-p", String(pid), "-o", "comm="],
            timeoutSeconds: 2.0
        )
        let output = result.stdout.lowercased()
        return output.contains("mihomo") || output.contains("clash")
    }

    private static func processNameContainsMihomoSync(pid: Int32) -> Bool {
        let result = AsyncProcessRunner.runSyncWithTimeout(
            executable: "/bin/ps",
            arguments: ["-p", String(pid), "-o", "comm="],
            timeoutSeconds: 0.5
        )
        let output = result.stdout.lowercased()
        return output.contains("mihomo") || output.contains("clash")
    }

    /// Runs `mihomo -t -d <dataDir> -f <configURL>` asynchronously with timeout and safe pipe draining.
    public func validateConfig(binaryURL: URL, dataDir: URL, configURL: URL) async throws {
        let result = await AsyncProcessRunner.run(
            executable: binaryURL.path,
            arguments: ["-t", "-d", dataDir.path, "-f", configURL.path],
            timeoutSeconds: 8.0
        )

        if result.timedOut {
            throw MihomoProcessError.validationFailed("配置校验超时")
        }

        if result.exitCode != 0 {
            let combined = [result.stdout, result.stderr]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw MihomoProcessError.validationFailed(combined.isEmpty ? "退出码 \(result.exitCode)" : combined)
        }
    }

    public func start(
        binaryURL: URL,
        dataDir: URL,
        configURL: URL,
        port: Int,
        secret: String,
        logFileURL: URL? = nil,
        onLogLine: @escaping @Sendable (String) -> Void,
        onUnexpectedExit: @escaping @Sendable (Int32) -> Void
    ) async throws {
        await stop()
        await cleanupStaleProcess()
        lastStartupError = nil

        let logHandle: FileHandle?
        if let logFileURL {
            FileManager.default.createFile(atPath: logFileURL.path, contents: nil)
            logHandle = try? FileHandle(forWritingTo: logFileURL)
        } else {
            logHandle = nil
        }
        let logLock = NSLock()
        let writeLine: @Sendable (String) -> Void = { [weak self] line in
            if let logHandle, let data = (line + "\n").data(using: .utf8) {
                logLock.lock()
                try? logHandle.write(contentsOf: data)
                logLock.unlock()
            }
            let lower = line.lowercased()
            if lower.contains("level=error") || lower.contains("server error") || lower.contains("bind:") || lower.contains("address already in use") {
                Task { await self?.recordStartupError(line) }
            }
            onLogLine(line)
        }

        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = ["-d", dataDir.path, "-f", configURL.path]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") {
                writeLine(String(line))
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") {
                writeLine(String(line))
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            logLock.lock()
            try? logHandle?.close()
            logLock.unlock()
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
            try? logHandle?.close()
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

    private func recordStartupError(_ line: String) {
        self.lastStartupError = line
    }

    /// Returns `true` only if **this exact managed `mihomo` PID** is listening on TCP `port`.
    public func isListening(on port: Int) async -> Bool {
        guard let pid = activePID, kill(pid, 0) == 0 else { return false }
        let result = await AsyncProcessRunner.run(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-a", "-p", String(pid), "-iTCP:\(port)", "-sTCP:LISTEN"],
            timeoutSeconds: 2.5
        )
        return result.stdout.contains("LISTEN")
    }

    private func handleTermination(pid: Int32, status: Int32, unexpected: Bool, callback: @escaping @Sendable (Int32) -> Void) {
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

    public func stop() async {
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil

        if let proc = process, proc.isRunning {
            proc.terminationHandler = nil
            let pid = proc.processIdentifier
            proc.terminate()
            let deadline = Date().addingTimeInterval(1.5)
            while proc.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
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
        if kill(pid, 0) == 0 && processNameContainsMihomoSync(pid: pid) {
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
