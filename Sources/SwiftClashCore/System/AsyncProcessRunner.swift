import Darwin
import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }
}

private final class ProcessStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var exitCode: Int32 = -1
    private var didTimeout = false
    private var resumed = false
    private var timeoutWorkItem: DispatchWorkItem?

    func setStdout(_ data: Data) {
        lock.lock()
        stdoutData = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderrData = data
        lock.unlock()
    }

    func setExitCode(_ code: Int32) {
        lock.lock()
        exitCode = code
        lock.unlock()
    }

    func setTimeout(_ item: DispatchWorkItem) {
        lock.lock()
        timeoutWorkItem = item
        lock.unlock()
    }

    func cancelTimeout() {
        lock.lock()
        let item = timeoutWorkItem
        timeoutWorkItem = nil
        lock.unlock()
        item?.cancel()
    }

    func markTimedOut() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return false }
        didTimeout = true
        return true
    }

    func buildResultOnce() -> ProcessResult? {
        lock.lock()
        defer { lock.unlock() }
        if resumed { return nil }
        resumed = true
        return ProcessResult(
            exitCode: didTimeout ? -1 : exitCode,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? "",
            timedOut: didTimeout
        )
    }
}

/// Runs short-lived system commands without blocking Swift Concurrency's cooperative thread pool.
/// Uses dedicated pipe-draining reads synchronized via `DispatchGroup` to eliminate both
/// 64KB pipe deadlocks and `readabilityHandler` vs `readDataToEndOfFile()` races.
public enum AsyncProcessRunner {
    private static let runnerQueue = DispatchQueue(
        label: "com.swiftclash.process-runner",
        qos: .userInitiated,
        attributes: .concurrent
    )

    public static func run(
        executable: String,
        arguments: [String],
        input: String? = nil,
        timeoutSeconds: Double = 5.0
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            runnerQueue.async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                var inPipe: Pipe?
                if input != nil {
                    let pipe = Pipe()
                    proc.standardInput = pipe
                    inPipe = pipe
                } else {
                    proc.standardInput = FileHandle.nullDevice
                }

                let box = ProcessStateBox()
                let group = DispatchGroup()

                let timeoutItem = DispatchWorkItem {
                    guard box.markTimedOut() else { return }
                    if proc.isRunning {
                        let pid = proc.processIdentifier
                        proc.terminate()
                        runnerQueue.asyncAfter(deadline: .now() + 0.3) {
                            if proc.isRunning {
                                kill(pid, SIGKILL)
                            }
                        }
                    }
                }
                box.setTimeout(timeoutItem)

                group.enter()
                proc.terminationHandler = { terminated in
                    box.cancelTimeout()
                    box.setExitCode(terminated.terminationStatus)
                    group.leave()
                }

                do {
                    try proc.run()
                } catch {
                    box.cancelTimeout()
                    group.leave()
                    if let result = box.buildResultOnce() {
                        continuation.resume(returning: ProcessResult(
                            exitCode: -1,
                            stdout: "",
                            stderr: error.localizedDescription,
                            timedOut: result.timedOut
                        ))
                    }
                    return
                }

                if let input, let inPipe {
                    if let data = input.data(using: .utf8) {
                        try? inPipe.fileHandleForWriting.write(contentsOf: data)
                    }
                    try? inPipe.fileHandleForWriting.close()
                }

                group.enter()
                runnerQueue.async {
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    box.setStdout(data)
                    group.leave()
                }

                group.enter()
                runnerQueue.async {
                    let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                    box.setStderr(data)
                    group.leave()
                }

                runnerQueue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

                group.notify(queue: runnerQueue) {
                    if let result = box.buildResultOnce() {
                        continuation.resume(returning: result)
                    }
                }
            }
        }
    }

    /// Synchronous bounded-timeout runner strictly for `applicationWillTerminate` emergency cleanup.
    public static func runSyncWithTimeout(
        executable: String,
        arguments: [String],
        input: String? = nil,
        timeoutSeconds: Double = 1.0
    ) -> ProcessResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var inPipe: Pipe?
        if input != nil {
            let pipe = Pipe()
            proc.standardInput = pipe
            inPipe = pipe
        } else {
            proc.standardInput = FileHandle.nullDevice
        }

        let box = ProcessStateBox()
        let group = DispatchGroup()

        group.enter()
        proc.terminationHandler = { terminated in
            box.setExitCode(terminated.terminationStatus)
            group.leave()
        }

        do {
            try proc.run()
        } catch {
            group.leave()
            return ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }

        if let input, let inPipe {
            if let data = input.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
        }

        group.enter()
        runnerQueue.async {
            box.setStdout(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        group.enter()
        runnerQueue.async {
            box.setStderr(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        let waitResult = group.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            _ = box.markTimedOut()
            let pid = proc.processIdentifier
            if proc.isRunning {
                proc.terminate()
                if group.wait(timeout: .now() + 0.2) == .timedOut, proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }

        return box.buildResultOnce() ?? ProcessResult(exitCode: -1, stdout: "", stderr: "", timedOut: true)
    }
}
