// Covers how tools are run, in features/indexing/metadata-readers.feature.
import Darwin
import Foundation
import Testing
import TestSupport
@testable import ChidoriImaging

/// Blocks more work on the global queue than it ever has threads (64), until
/// `release()`. The work waits without using the CPU. The queue starts work in
/// order, so whatever is added later doesn't start before the release.
private final class ExhaustedGlobalQueue {
    private let gate = DispatchGroup()
    private var isReleased = false

    init() {
        gate.enter()
        for _ in 0..<1000 {
            DispatchQueue.global(qos: .utility).async { [gate] in gate.wait() }
        }
    }

    func release() {
        if !isReleased {
            isReleased = true
            gate.leave()
        }
    }

    deinit {
        release()
    }
}

/// A value that one thread sets and another one reads.
private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    var value: Value? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// Returns whether `condition` became true. The limit only ends a failing test.
private func waitUntil(
    within limit: Duration = hangLimit,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline else {
            return false
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

private func runShell(
    _ script: String,
    timeoutSeconds: Double = 30,
    cancellation: ProcessCancellation = ProcessCancellation(),
    hooks: ProcessHooks = ProcessHooks()
) throws -> ProcessOutput {
    try ProcessRunner.runBlocking(
        executablePath: "/bin/sh",
        arguments: ["-c", script],
        timeoutSeconds: timeoutSeconds,
        cancellation: cancellation,
        hooks: hooks
    )
}

/// Runs a script on a thread of its own, because the caller has to go on.
private func runShellOnAThread(
    _ script: String,
    timeoutSeconds: Double,
    cancellation: ProcessCancellation = ProcessCancellation(),
    hooks: ProcessHooks
) -> Box<Result<ProcessOutput, any Error>> {
    let result = Box<Result<ProcessOutput, any Error>>()
    Thread {
        result.value = Result {
            try runShell(
                script, timeoutSeconds: timeoutSeconds, cancellation: cancellation, hooks: hooks
            )
        }
    }.start()
    return result
}

/// Whether macOS still knows the process. That includes a zombie, which has
/// ended but was never waited for.
private func exists(_ pid: pid_t) -> Bool {
    Darwin.kill(pid, 0) == 0
}

/// Blocks until the process has ended, but leaves it a zombie for the runner.
private func waitUntilEnded(_ pid: pid_t) {
    var info = siginfo_t()
    while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
}

@Suite struct ProcessRunnerTests {
    // MARK: - Complete output

    @Test func outputIsCompleteWhileTheGlobalQueueHasNoFreeThread() throws {
        let queue = ExhaustedGlobalQueue()
        defer { queue.release() }

        let output = try runShell("echo complete; echo warning >&2")

        #expect(String(decoding: output.stdout, as: UTF8.self) == "complete\n")
        #expect(String(decoding: output.stderr, as: UTF8.self) == "warning\n")
        #expect(output.exitCode == 0)
    }

    /// The shell ends at once, but a process it started still writes to one pipe.
    @Test(arguments: [
        "(sleep 1; echo late) 2>/dev/null & echo early",
        "(sleep 1; echo late >&2) >/dev/null & echo early >&2",
    ])
    func outputWrittenAfterTheProcessEndedIsNotCutOff(script: String) throws {
        let output = try runShell(script)
        #expect(output.stdout + output.stderr == Data("early\nlate\n".utf8))
    }

    /// Both pipes hold far less than this. Reading one after the other would
    /// wait forever in one of the two cases.
    @Test(arguments: [("1", "2"), ("2", "1")])
    func processThatFillsBothPipesDoesNotGetStuck(first: String, second: String) throws {
        let output = try runShell(
            "head -c 500000 /dev/zero >&\(first); head -c 500000 /dev/zero >&\(second)"
        )
        #expect(output.stdout.count == 500_000)
        #expect(output.stderr.count == 500_000)
    }

    @Test func outputThatCannotBeReadIsNeverASuccess() {
        let hooks = ProcessHooks(read: { _, _, _ in
            errno = EIO
            return -1
        })
        #expect(throws: ProcessRunnerError.timedOut) { try runShell("echo hello", hooks: hooks) }
    }

    @Test func readInterruptedByASignalIsRepeated() throws {
        let interrupted = Box<Bool>()
        let hooks = ProcessHooks(read: { number, buffer, count in
            guard interrupted.value != nil else {
                interrupted.value = true
                errno = EINTR
                return -1
            }
            return Darwin.read(number, buffer, count)
        })
        #expect(try runShell("echo hello", hooks: hooks).stdout == Data("hello\n".utf8))
    }

    // MARK: - Limits

    @Test(arguments: ["1", "2"])
    func outputMayReachTheLimitButNotExceedIt(pipe: String) throws {
        let limit = ProcessRunner.maxOutputBytes
        let output = try runShell("head -c \(limit) /dev/zero >&\(pipe)")
        #expect(output.stdout.count + output.stderr.count == limit)
        #expect(throws: ProcessRunnerError.outputTooLarge) {
            try runShell("head -c \(limit + 1) /dev/zero >&\(pipe)")
        }
    }

    @Test func processThatNeverStopsWritingIsEnded() {
        #expect(throws: ProcessRunnerError.outputTooLarge) { try runShell("exec yes") }
    }

    /// Both pipes have data at the same time, and the first read ends the process.
    @Test func reasonForEndingAProcessStaysTheFirstOne() {
        let hooks = ProcessHooks(didLaunch: waitUntilEnded, read: { number, _, _ in
            number >= 0 ? ProcessRunner.maxOutputBytes + 1 : -1
        })
        #expect(throws: ProcessRunnerError.outputTooLarge) {
            try runShell("echo a; echo b >&2", hooks: hooks)
        }
    }

    @Test func slowProcessIsEndedAtTheTimeLimit() {
        let pid = Box<pid_t>()
        let hooks = ProcessHooks(didLaunch: { pid.value = $0 })
        #expect(throws: ProcessRunnerError.timedOut) {
            try runShell("exec sleep 60", timeoutSeconds: 0.1, hooks: hooks)
        }
        #expect(pid.value.map(exists) == false)
    }

    /// The shell has ended, but the process it started keeps the pipes open.
    @Test func leftoverProcessThatHoldsThePipesCannotExceedTheTimeLimit() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-pid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }

        let hooks = ProcessHooks(didLaunch: waitUntilEnded)
        #expect(throws: ProcessRunnerError.timedOut) {
            try runShell("sleep 60 & echo $! > '\(file.path)'", timeoutSeconds: 0.1, hooks: hooks)
        }

        let text = try String(contentsOf: file, encoding: .utf8)
        let leftover = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        // It would be gone if the runner had waited for it.
        #expect(exists(leftover))
        kill(leftover, SIGKILL)
    }

    // MARK: - Cancellation

    @Test func processCanceledBeforeItsStartIsNeverStarted() {
        let cancellation = ProcessCancellation()
        cancellation.cancel()
        let pid = Box<pid_t>()
        let hooks = ProcessHooks(didLaunch: { pid.value = $0 })
        #expect(throws: ProcessRunnerError.cancelled) {
            try runShell("exec sleep 60", cancellation: cancellation, hooks: hooks)
        }
        #expect(pid.value == nil)
    }

    @Test func processCanceledWhileItStartsIsEnded() {
        let cancellation = ProcessCancellation()
        let pid = Box<pid_t>()
        let hooks = ProcessHooks(didLaunch: {
            pid.value = $0
            cancellation.cancel()
        })
        #expect(throws: ProcessRunnerError.cancelled) {
            try runShell("exec sleep 60", cancellation: cancellation, hooks: hooks)
        }
        #expect(pid.value.map(exists) == false)
    }

    /// The process ignores SIGTERM, and is only canceled once it does. Without
    /// a wake-up it would end by itself and get no signals.
    @Test func cancelingKillsAProcessThatIgnoresTermination() async throws {
        let isReady = Box<Bool>()
        let pid = Box<pid_t>()
        let signals = Box<[Int32]>()
        let hooks = ProcessHooks(
            didLaunch: { pid.value = $0 },
            kill: {
                signals.value = (signals.value ?? []) + [$1]
                Darwin.kill($0, $1)
            },
            read: {
                let count = Darwin.read($0, $1, $2)
                isReady.value = true
                return count
            }
        )
        let cancellation = ProcessCancellation()
        let result = runShellOnAThread(
            "trap '' TERM; echo ready; exec sleep 20",
            timeoutSeconds: 50, cancellation: cancellation, hooks: hooks
        )
        #expect(await waitUntil { isReady.value != nil })
        cancellation.cancel()

        #expect(await waitUntil { result.value != nil })
        #expect(throws: ProcessRunnerError.cancelled) { try result.value?.get() }
        #expect(signals.value == [SIGTERM, SIGKILL])
        let child = try #require(pid.value)
        #expect(!exists(child))
    }

    // MARK: - Nothing is left behind

    /// Stands for a process that waits for a stalled NAS: macOS can't end it
    /// yet, not even with SIGKILL. Only its own thread may wait for it.
    @Test func threadStaysBlockedByAProcessThatCannotBeEndedYet() async throws {
        let pid = Box<pid_t>()
        let isKilled = Box<Bool>()
        let isBlocked = Box<Bool>()
        let hooks = ProcessHooks(
            didLaunch: { pid.value = $0 },
            kill: { if $1 == SIGKILL { isKilled.value = true } },
            waitUntilEnded: {
                isBlocked.value = true
                waitUntilEnded($0)
            }
        )
        let result = runShellOnAThread("exec sleep 60", timeoutSeconds: 0.1, hooks: hooks)
        #expect(await waitUntil { isBlocked.value != nil })
        #expect(isKilled.value != nil)
        // Would wait until the first one has ended if the thread blocked others too.
        #expect(try runShell("exit 0").exitCode == 0)
        let child = try #require(pid.value)
        #expect(exists(child))
        #expect(result.value == nil)

        // Once it does end, it doesn't stay a zombie.
        kill(child, SIGKILL)
        #expect(await waitUntil { result.value != nil })
        #expect(throws: ProcessRunnerError.timedOut) { try result.value?.get() }
        #expect(!exists(child))
    }

    /// Other tests open files too, but nowhere near 100 at the same time.
    @Test func manyRunsLeaveNoOpenFilesOrProcesses() throws {
        func openFileCount() throws -> Int {
            try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        }
        let before = try openFileCount()
        for _ in 0..<200 {
            let pid = Box<pid_t>()
            let hooks = ProcessHooks(didLaunch: { pid.value = $0 })
            _ = try ProcessRunner.runBlocking(
                executablePath: "/usr/bin/true", arguments: [], timeoutSeconds: 30, hooks: hooks
            )
            #expect(pid.value.map(exists) == false)
            _ = try? ProcessRunner.runBlocking(
                executablePath: "/usr/bin/true", arguments: [], timeoutSeconds: 0
            )
            _ = try? ProcessRunner.runBlocking(
                executablePath: "/nonexistent/tool", arguments: [], timeoutSeconds: 30
            )
        }
        #expect(try openFileCount() < before + 100)
    }

    // MARK: - Quitting

    /// macOS doesn't end the processes of an app that quits. The test runs in a
    /// process of its own, which quits as AppKit does: with `exit`.
    @Test func quittingEndsTheRunningProcesses() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-quit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }

        await #expect(processExitsWith: .success) { [path = file.path as String] in
            let pid = Box<pid_t>()
            let hooks = ProcessHooks(didLaunch: { pid.value = $0 })
            _ = runShellOnAThread("exec sleep 60", timeoutSeconds: 50, hooks: hooks)
            #expect(await waitUntil { pid.value != nil })
            try String(try #require(pid.value)).write(toFile: path, atomically: true, encoding: .utf8)
            exit(EXIT_SUCCESS)
        }

        let child = try #require(pid_t(try String(contentsOf: file, encoding: .utf8)))
        #expect(await waitUntil { !exists(child) })
    }

    /// Threads go on for a moment while chidori quits. A video must not look
    /// damaged then, only because its process was ended.
    @Test func processEndedByQuittingCountsAsCanceled() async throws {
        await #expect(processExitsWith: .success) {
            let pid = Box<pid_t>()
            let hooks = ProcessHooks(didLaunch: { pid.value = $0 })
            let result = runShellOnAThread("exec sleep 60", timeoutSeconds: 50, hooks: hooks)
            #expect(await waitUntil { pid.value != nil })
            let process = try #require(pid.value)
            #expect(RunningProcesses.shared.endAll() == [process])
            #expect(await waitUntil { result.value != nil })
            #expect(throws: ProcessRunnerError.cancelled) { try result.value?.get() }

            // Nor does a new one start, which nobody would end.
            pid.value = nil
            #expect(throws: ProcessRunnerError.cancelled) { try runShell("exit 0", hooks: hooks) }
            #expect(pid.value == nil)
        }
    }

    /// Its ID may belong to a process of another app by now.
    @Test func quittingLeavesProcessesAloneThatEndedBefore() async {
        await #expect(processExitsWith: .success) {
            _ = try runShell("exit 0")
            #expect(RunningProcesses.shared.endAll().isEmpty)
        }
    }

    // MARK: - Starting and ending

    @Test func processThatEndsBeforeTheRunnerWatchesItIsNoticed() throws {
        let output = try runShell("echo quick; exit 3", hooks: ProcessHooks(didLaunch: waitUntilEnded))
        #expect(output.exitCode == 3)
        #expect(output.stdout == Data("quick\n".utf8))
    }

    @Test(arguments: ["/nonexistent/tool", "/etc/hosts"])
    func toolThatCannotBeStartedIsReported(path: String) {
        #expect(throws: ProcessRunnerError.launchFailed) {
            try ProcessRunner.runBlocking(executablePath: path, arguments: [], timeoutSeconds: 30)
        }
    }

    @Test func processEndedByASignalIsNotASuccess() throws {
        #expect(try runShell("kill -KILL $$").exitCode == 128 + SIGKILL)
    }

    /// Otherwise tools that run at the same time hold each other's pipes open.
    @Test func processGetsNoOpenFilesOfTheApp() throws {
        let file = open("/dev/null", O_RDONLY)
        try #require(file > 2)
        defer { close(file) }
        #expect(try runShell("test -e /dev/fd/\(file)").exitCode == 1)
    }

    @Test func processHasAnEmptyInput() throws {
        let output = try runShell("exec cat")
        #expect(output.exitCode == 0)
        #expect(output.stdout.isEmpty)
    }

    /// Threads can block signals, and a process inherits that from the thread
    /// that starts it. SIGTERM then wouldn't end it.
    @Test func signalsBlockedByTheThreadStillReachTheProcess() async {
        let exitCode = Box<Int32>()
        let thread = Thread {
            var signals = sigset_t()
            sigemptyset(&signals)
            sigaddset(&signals, SIGTERM)
            pthread_sigmask(SIG_BLOCK, &signals, nil)
            exitCode.value = (try? runShell("kill -TERM $$; exit 0"))?.exitCode ?? -1
        }
        thread.start()
        #expect(await waitUntil { exitCode.value != nil })
        #expect(exitCode.value == 128 + SIGTERM)
    }
}
