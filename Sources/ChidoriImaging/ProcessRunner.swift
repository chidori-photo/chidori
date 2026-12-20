import Foundation

enum ProcessRunnerError: Error, Equatable, Sendable {
    case launchFailed
    case timedOut
    case cancelled
}

struct ProcessOutput: Equatable, Sendable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

/// Runs a child process without a shell, drains stdout/stderr concurrently,
/// enforces a wall-clock timeout and terminates the process on task cancellation.
enum ProcessRunner {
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
    private let process = Process()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private let lock = NSLock()
    private var cancelled = false
    private var terminated = false

    init(executablePath: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = outPipe
        process.standardError = errPipe
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let shouldTerminate = !terminated
        terminated = true
        lock.unlock()
        if shouldTerminate {
            process.terminate()
        }
    }

    private func terminateForTimeout() {
        lock.lock()
        let shouldTerminate = !terminated
        terminated = true
        lock.unlock()
        if shouldTerminate {
            process.terminate()
        }
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run(timeoutSeconds: Double) -> Result<ProcessOutput, ProcessRunnerError> {
        if isCancelled {
            return .failure(.cancelled)
        }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            return .failure(isCancelled ? .cancelled : .launchFailed)
        }
        if isCancelled {
            cancel()
        }

        let outBox = DataBox()
        let errBox = DataBox()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.set(Self.readAll(from: self.outPipe.fileHandleForReading))
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.set(Self.readAll(from: self.errPipe.fileHandleForReading))
            readers.leave()
        }

        let clampedSeconds = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0), 3600) : 3600
        let waitResult = done.wait(
            timeout: .now() + .milliseconds(Int((clampedSeconds * 1000).rounded()))
        )
        if waitResult == .timedOut {
            terminateForTimeout()
            _ = done.wait(timeout: .now() + .milliseconds(500))
            _ = readers.wait(timeout: .now() + .milliseconds(500))
            return .failure(isCancelled ? .cancelled : .timedOut)
        }
        if isCancelled {
            _ = done.wait(timeout: .now() + .milliseconds(500))
            _ = readers.wait(timeout: .now() + .milliseconds(500))
            return .failure(.cancelled)
        }
        _ = readers.wait(timeout: .now() + .milliseconds(500))
        return .success(
            ProcessOutput(
                exitCode: process.terminationStatus,
                stdout: outBox.value(),
                stderr: errBox.value()
            )
        )
    }

    private static func readAll(from handle: FileHandle) -> Data {
        var data = Data()
        while true {
            let chunk = (try? handle.read(upToCount: 4096)) ?? Data()
            if chunk.isEmpty {
                break
            }
            data.append(chunk)
        }
        return data
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func value() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
