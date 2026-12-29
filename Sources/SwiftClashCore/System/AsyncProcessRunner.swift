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

private final class ProcessOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()
    private var finished = false
    private var didTimeout = false
    private var timeoutWorkItem: DispatchWorkItem?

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

    func appendStdout(_ chunk: Data) {
        lock.lock()
        stdoutData.append(chunk)
        lock.unlock()
    }

    func appendStderr(_ chunk: Data) {
        lock.lock()
        stderrData.append(chunk)
        lock.unlock()
    }

    func markTimedOut() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        didTimeout = true
        return true
    }

    func tryFinish() -> (stdout: String, stderr: String, timedOut: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        if finished { return nil }
        finished = true
        let out = String(data: stdoutData, encoding: .utf8) ?? ""
        let err = String(data: stderrData, encoding: .utf8) ?? ""
        return (out, err, didTimeout)
    }
}

/// Runs short-lived system commands without blocking Swift Concurrency's cooperative thread pool,
/// draining stdout/stderr asynchronously to prevent pipe deadlocks and enforcing hard timeouts.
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

                let buffer = ProcessOutputBuffer()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        buffer.appendStdout(data)
                    }
                }
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        buffer.appendStderr(data)
                    }
                }

                let timeoutItem = DispatchWorkItem {
                    guard buffer.markTimedOut() else { return }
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

                buffer.setTimeout(timeoutItem)

                proc.terminationHandler = { terminated in
                    buffer.cancelTimeout()
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remainingOut.isEmpty {
                        buffer.appendStdout(remainingOut)
                    }
                    let remainingErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remainingErr.isEmpty {
                        buffer.appendStderr(remainingErr)
                    }

                    guard let snapshot = buffer.tryFinish() else { return }
                    continuation.resume(returning: ProcessResult(
                        exitCode: terminated.terminationStatus,
                        stdout: snapshot.stdout,
                        stderr: snapshot.stderr,
                        timedOut: snapshot.timedOut
                    ))
                }

                do {
                    try proc.run()
                    if let input, let inPipe {
                        if let data = input.data(using: .utf8) {
                            try? inPipe.fileHandleForWriting.write(contentsOf: data)
                        }
                        try? inPipe.fileHandleForWriting.close()
                    }
                    runnerQueue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)
                } catch {
                    buffer.cancelTimeout()
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    if buffer.tryFinish() != nil {
                        continuation.resume(returning: ProcessResult(
                            exitCode: -1,
                            stdout: "",
                            stderr: error.localizedDescription,
                            timedOut: false
                        ))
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

        let sema = DispatchSemaphore(value: 0)
        let buffer = ProcessOutputBuffer()

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                buffer.appendStdout(data)
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                buffer.appendStderr(data)
            }
        }

        proc.terminationHandler = { _ in
            sema.signal()
        }

        do {
            try proc.run()
            if let input, let inPipe {
                if let data = input.data(using: .utf8) {
                    try? inPipe.fileHandleForWriting.write(contentsOf: data)
                }
                try? inPipe.fileHandleForWriting.close()
            }
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            return ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }

        let waitResult = sema.wait(timeout: .now() + timeoutSeconds)
        var timedOut = false
        if waitResult == .timedOut {
            timedOut = true
            let pid = proc.processIdentifier
            if proc.isRunning {
                proc.terminate()
                _ = sema.wait(timeout: .now() + 0.2)
            }
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        let remainingOut = outPipe.fileHandleForReading.readDataToEndOfFile()
        if !remainingOut.isEmpty { buffer.appendStdout(remainingOut) }
        let remainingErr = errPipe.fileHandleForReading.readDataToEndOfFile()
        if !remainingErr.isEmpty { buffer.appendStderr(remainingErr) }

        let snapshot = buffer.tryFinish() ?? ("", "", timedOut)
        return ProcessResult(
            exitCode: timedOut ? -1 : proc.terminationStatus,
            stdout: snapshot.stdout,
            stderr: snapshot.stderr,
            timedOut: timedOut
        )
    }
}
