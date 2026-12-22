import Darwin
import Foundation

enum ProcessRunnerError: Error, Equatable, Sendable {
    case launchFailed
    case timedOut
    case cancelled
    case outputTooLarge
}

struct ProcessOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

/// Runs a child process without a shell, drains bounded stdout/stderr
/// concurrently, enforces a wall-clock timeout and terminates on cancellation.
enum ProcessRunner {
    static let maxOutputBytes = 1_048_576

    /// Runs the process and blocks the calling thread until it ends. Only for
    /// threads that may block, such as those of `NASReader`.
    static func runBlocking(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double
    ) throws -> ProcessOutput {
        try ProcessJob(executablePath: executablePath, arguments: arguments)
            .run(timeoutSeconds: timeoutSeconds)
            .get()
    }

    static func run(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double
    ) async throws -> ProcessOutput {
        try Task.checkCancellation()
        let job = ProcessJob(executablePath: executablePath, arguments: arguments)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Blocking wait and pipe reads run on a global queue, never on
                // the caller's actor or the main thread.
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: job.run(timeoutSeconds: timeoutSeconds))
                }
            }
        } onCancel: {
            job.cancel()
        }
    }
}

/// Reference box for `Process` and pipe handles so queue/cancellation closures
/// can capture them safely under Swift 6 strict concurrency.
private final class ProcessJob: @unchecked Sendable {
    private enum LaunchState {
        case idle
        case launching
        case launched
        case terminated
    }

    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let lock = NSLock()
    private var state: LaunchState = .idle
    private var cancelled = false

    init(executablePath: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = outPipe
        process.standardError = errPipe
    }

    /// Marks cancellation and terminates only if `process.run()` already
    /// succeeded; Foundation traps if `terminate()` is called before launch.
    func cancel() {
        lock.lock()
        cancelled = true
        var shouldTerminate = false
        if state == .launched {
            state = .terminated
            shouldTerminate = true
        }
        lock.unlock()
        if shouldTerminate {
            process.terminate()
        }
    }

    private func terminateForTimeout() {
        lock.lock()
        var shouldTerminate = false
        if state == .launched {
            state = .terminated
            shouldTerminate = true
        }
        lock.unlock()
        if shouldTerminate {
            process.terminate()
        }
    }

    private func forceKill() {
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run(timeoutSeconds: Double) -> Result<ProcessOutput, ProcessRunnerError> {
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }

        lock.lock()
        if cancelled {
            state = .terminated
            lock.unlock()
            return .failure(.cancelled)
        }
        state = .launching
        lock.unlock()

        do {
            try process.run()
        } catch {
            lock.lock()
            let wasCancelled = cancelled
            state = .terminated
            lock.unlock()
            return .failure(wasCancelled ? .cancelled : .launchFailed)
        }

        lock.lock()
        let cancelledAtLaunch = cancelled
        if cancelledAtLaunch && state == .launching {
            state = .terminated
        } else if !cancelledAtLaunch {
            state = .launched
        }
        lock.unlock()
        if cancelledAtLaunch {
            process.terminate()
        }

        let outBox = DataBox()
        let errBox = DataBox()
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.fill(result: Self.readBounded(from: outHandle))
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.fill(result: Self.readBounded(from: errHandle))
            readers.leave()
        }

        let clampedSeconds = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0), 3600) : 3600
        let waitResult = done.wait(
            timeout: .now() + .milliseconds(Int((clampedSeconds * 1000).rounded()))
        )
        if waitResult == .timedOut {
            terminateForTimeout()
            if done.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
                forceKill()
                _ = done.wait(timeout: .now() + .milliseconds(500))
            }
            _ = readers.wait(timeout: .now() + .milliseconds(500))
            return .failure(isCancelled ? .cancelled : .timedOut)
        }
        if isCancelled {
            _ = readers.wait(timeout: .now() + .milliseconds(500))
            return .failure(.cancelled)
        }
        _ = readers.wait(timeout: .now() + .milliseconds(500))
        if outBox.truncated || errBox.truncated {
            return .failure(.outputTooLarge)
        }
        return .success(
            ProcessOutput(
                exitCode: process.terminationStatus,
                stdout: outBox.value,
                stderr: errBox.value
            )
        )
    }

    /// Drains a pipe to EOF, retaining at most `ProcessRunner.maxOutputBytes`.
    /// Reading continues after the cap so the child never blocks on a full pipe.
    private static func readBounded(from handle: FileHandle) -> (data: Data, truncated: Bool) {
        var data = Data()
        var truncated = false
        let limit = ProcessRunner.maxOutputBytes
        while true {
            let chunk = (try? handle.read(upToCount: 4096)) ?? Data()
            if chunk.isEmpty {
                break
            }
            let remaining = limit - data.count
            if remaining > 0 {
                data.append(chunk.prefix(remaining))
            }
            if chunk.count > remaining {
                truncated = true
            }
        }
        return (data, truncated)
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedData = Data()
    private var storedTruncated = false

    func fill(result: (data: Data, truncated: Bool)) {
        lock.lock()
        storedData = result.data
        storedTruncated = result.truncated
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return storedData
    }

    var truncated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedTruncated
    }
}
