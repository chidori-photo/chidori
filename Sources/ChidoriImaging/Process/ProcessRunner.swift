import Darwin
import Foundation

enum ProcessRunnerError: Error, Equatable, Sendable {
    /// The tool couldn't be started at all.
    case launchFailed
    /// The process hadn't ended, or its output hadn't been read to the end,
    /// when the time limit passed.
    case timedOut
    case cancelled
    case outputTooLarge
}

struct ProcessOutput: Equatable, Sendable {
    /// What the process returned, or 128 plus the number of the signal that
    /// ended it, as in a shell.
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

/// Runs a tool without a shell, with limits on its time and output.
///
/// One thread does everything for a process: it starts it, reads both of its
/// pipes and waits for its end (`ChildProcess`). Work on Dispatch's global
/// queues may never start while other work blocks their threads, and the output
/// would then be missing.
enum ProcessRunner {
    /// The limit for stdout and for stderr.
    static let maxOutputBytes = 1_048_576

    /// Runs the process and blocks the calling thread until it ends. Only for
    /// threads that may block, such as those of `NASReader`.
    ///
    /// macOS can't end a process that waits for a stalled NAS, not even with
    /// SIGKILL. The thread then stays blocked beyond the time limit. `NASReader`
    /// expects that: it lets its caller go on and counts the thread as stuck.
    static func runBlocking(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double,
        cancellation: ProcessCancellation = ProcessCancellation(),
        hooks: ProcessHooks = ProcessHooks()
    ) throws -> ProcessOutput {
        let process = try ChildProcess(
            executablePath: executablePath,
            arguments: arguments,
            timeoutSeconds: timeoutSeconds,
            cancellation: cancellation,
            hooks: hooks
        )
        defer { process.waitForExit() }
        return try process.result().get()
    }
}

/// The system calls that tests replace or watch.
struct ProcessHooks: Sendable {
    /// Runs right after the process has started.
    var didLaunch: @Sendable (pid_t) -> Void = { _ in }
    var kill: @Sendable (pid_t, Int32) -> Void = { _ = Darwin.kill($0, $1) }
    var read: @Sendable (Int32, UnsafeMutableRawPointer, Int) -> Int = { Darwin.read($0, $1, $2) }
    /// Blocks until the process has ended. WNOWAIT leaves it a zombie, which still
    /// has its ID.
    var waitUntilEnded: @Sendable (pid_t) -> Void = {
        var info = siginfo_t()
        while waitid(P_PID, id_t($0), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
    }
}

/// Lets any thread cancel a process at any time, even before it starts.
///
/// It only wakes the thread that waits for the process. While chidori runs, that
/// thread alone sends signals, so none can reach another process that got the
/// same ID later. Quitting is the exception (`RunningProcesses`).
///
/// `@unchecked Sendable` tells the compiler that `lock` protects the state.
final class ProcessCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var events: EventQueue?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            cancelled = true
            events?.wake()
        }
    }

    /// Wakes `events` when canceled from now on. An earlier cancellation shows
    /// in `isCancelled`.
    fileprivate func connect(to events: EventQueue) {
        lock.withLock { self.events = events }
    }
}

/// All processes that were started and haven't ended. macOS would let them go on
/// after chidori has quit, so quitting ends them.
///
/// Quitting doesn't wait for the threads that run them, so it sends the signals
/// itself. macOS can't give a process's ID to another one before `waitpid` was
/// called for it. That and forgetting the ID happen together, under `lock`, so
/// every ID in `processes` still stands for the process that was started.
///
/// `@unchecked Sendable` tells the compiler that `lock` protects the state.
final class RunningProcesses: @unchecked Sendable {
    static let shared = RunningProcesses()

    private let lock = NSLock()
    private var processes: Set<pid_t> = []
    private var ended = false

    private init() {
        // `exit` calls this function, and AppKit calls `exit` when the user quits.
        atexit { RunningProcesses.shared.endAll() }
    }

    /// Whether chidori quits. A process that ends now may have been ended by that,
    /// so its result says nothing about the file it read.
    var areEnded: Bool { lock.withLock { ended } }

    /// Starts a process with `launch`, unless chidori quits.
    fileprivate func start(
        _ launch: () throws(ProcessRunnerError) -> pid_t
    ) throws(ProcessRunnerError) -> pid_t {
        lock.lock()
        defer { lock.unlock() }
        guard !ended else {
            throw .cancelled
        }
        let process = try launch()
        processes.insert(process)
        return process
    }

    /// Forgets a process that has ended, like macOS, and returns its status. It must
    /// have ended: this would block all others until it has, and quitting too.
    fileprivate func remove(_ process: pid_t) -> Int32 {
        lock.withLock {
            var status: Int32 = 0
            while waitpid(process, &status, 0) == -1, errno == EINTR {}
            processes.remove(process)
            return status
        }
    }

    /// Ends every process for good, and returns their IDs. The tools only read, so
    /// SIGKILL does no harm, and nobody is left who could send it after a SIGTERM
    /// that did nothing.
    @discardableResult
    func endAll() -> Set<pid_t> {
        lock.withLock {
            ended = true
            for process in processes {
                kill(process, SIGKILL)
            }
            return processes
        }
    }
}

/// A process and its pipes. Only the thread that created it uses it.
private final class ChildProcess {
    private let hooks: ProcessHooks
    private let cancellation: ProcessCancellation
    private let events: EventQueue
    private let stdout: OutputPipe
    private let stderr: OutputPipe
    private let pid: pid_t
    /// Nil until the process has ended and macOS has forgotten it.
    private var exitCode: Int32?

    // This clock stands still while the Mac sleeps.
    private let clock = SuspendingClock()
    /// When to take the next step: the time limit, then SIGKILL, then giving up.
    private var deadline: SuspendingClock.Instant
    /// Why the process is being ended early.
    private var failure: ProcessRunnerError?
    private var isKilled = false

    /// Starts the process, unless it was already canceled.
    init(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double,
        cancellation: ProcessCancellation,
        hooks: ProcessHooks
    ) throws(ProcessRunnerError) {
        let limit = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0), 3600) : 3600
        deadline = clock.now + .seconds(limit)
        self.hooks = hooks
        self.cancellation = cancellation
        events = try EventQueue()
        stdout = try OutputPipe()
        stderr = try OutputPipe()
        cancellation.connect(to: events)
        guard !cancellation.isCancelled else {
            throw .cancelled
        }
        // The closure can't use `self`, which isn't complete yet.
        pid = try RunningProcesses.shared.start { [stdout, stderr] () throws(ProcessRunnerError) in
            try Self.launch(
                executablePath,
                arguments: arguments,
                stdout: stdout.writeEnd,
                stderr: stderr.writeEnd
            )
        }
        // The output ends when nobody holds a write end anymore.
        stdout.writeEnd.close()
        stderr.writeEnd.close()
        hooks.didLaunch(pid)
        events.watch(stdout.readEnd.number, for: EVFILT_READ)
        events.watch(stderr.readEnd.number, for: EVFILT_READ)
        if !events.watch(pid, for: EVFILT_PROC, NOTE_EXIT) {
            // The process has already ended, so there is no event for it.
            waitForExit()
        }
    }

    /// Reads the output until its end and waits for the process to end.
    ///
    /// A process that takes too long, writes too much or is canceled gets
    /// SIGTERM, then SIGKILL. If it hasn't ended even after that, this returns
    /// anyway, and `waitForExit` must wait for it.
    func result() -> Result<ProcessOutput, ProcessRunnerError> {
        while true {
            let now = clock.now
            if failure == nil {
                if cancellation.isCancelled || RunningProcesses.shared.areEnded {
                    stop(.cancelled)
                } else if let exitCode, stdout.isAtEnd, stderr.isAtEnd {
                    return .success(
                        ProcessOutput(exitCode: exitCode, stdout: stdout.data, stderr: stderr.data)
                    )
                } else if now >= deadline {
                    stop(.timedOut)
                }
            }
            if let failure {
                if exitCode != nil || (isKilled && now >= deadline) {
                    return .failure(failure)
                }
                if now >= deadline {
                    hooks.kill(pid, SIGKILL)
                    isKilled = true
                    deadline = now + .milliseconds(500)
                }
            }
            for event in events.next(within: clock.now.duration(to: deadline)) {
                switch Int32(event.filter) {
                case EVFILT_PROC:
                    waitForExit()
                case EVFILT_READ:
                    read(Int32(event.ident) == stdout.readEnd.number ? stdout : stderr)
                default:
                    break // Canceled, which the loop checks first.
                }
            }
        }
    }

    /// Blocks until the process has ended. Without this call, macOS would keep
    /// an ended process as a zombie.
    func waitForExit() {
        guard exitCode == nil else {
            return
        }
        hooks.waitUntilEnded(pid)
        let status = RunningProcesses.shared.remove(pid)
        let signal = status & 0x7F
        exitCode = signal == 0 ? (status >> 8) & 0xFF : 128 + signal
    }

    private func stop(_ reason: ProcessRunnerError) {
        failure = reason
        // Nobody needs the rest. A process that still writes gets an error
        // instead of waiting for a reader.
        stdout.readEnd.close()
        stderr.readEnd.close()
        if exitCode == nil {
            hooks.kill(pid, SIGTERM)
        }
        deadline = clock.now + .milliseconds(200)
    }

    private func read(_ pipe: OutputPipe) {
        // The other pipe may have stopped the process just before.
        guard failure == nil else {
            return
        }
        switch pipe.read(using: hooks.read) {
        case .more, .end:
            break
        case .tooLarge:
            stop(.outputTooLarge)
        case .failed:
            // Reading a pipe doesn't fail in practice. If it did, the end of
            // the output would never arrive.
            stop(.timedOut)
        }
    }

    private static func launch(
        _ executablePath: String,
        arguments: [String],
        stdout: Descriptor,
        stderr: Descriptor
    ) throws(ProcessRunnerError) -> pid_t {
        var files: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&files)
        defer { posix_spawn_file_actions_destroy(&files) }
        // ffmpeg reads commands from its input, so it gets an empty one.
        posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&files, stdout.number, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&files, stderr.number, STDERR_FILENO)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Without CLOEXEC_DEFAULT, tools that run at the same time would hold
        // each other's pipes open. The signal mask belongs to the calling
        // thread and could keep SIGTERM from the process.
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setflags(
            &attributes,
            Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK)
        )

        // C expects a list of C strings that ends with a null pointer.
        let argumentList = ([executablePath] + arguments).map { strdup($0) } + [nil]
        defer { argumentList.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(
            &pid, executablePath, &files, &attributes, argumentList, environ
        ) == 0 else {
            throw .launchFailed
        }
        return pid
    }
}

/// One output of a process, kept in memory up to the limit.
private final class OutputPipe {
    enum ReadResult {
        case more
        case end
        case tooLarge
        case failed
    }

    let readEnd: Descriptor
    let writeEnd: Descriptor
    private(set) var data = Data()
    private(set) var isAtEnd = false
    /// As much as a pipe holds.
    private var buffer = [UInt8](repeating: 0, count: 65_536)

    init() throws(ProcessRunnerError) {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else {
            throw .launchFailed
        }
        readEnd = Descriptor(ends[0])
        writeEnd = Descriptor(ends[1])
    }

    /// Reads once. Only call this after an event, or it can block.
    func read(using read: (Int32, UnsafeMutableRawPointer, Int) -> Int) -> ReadResult {
        let number = readEnd.number
        return buffer.withUnsafeMutableBytes { bytes in
            guard let start = bytes.baseAddress else {
                return .failed
            }
            let count = read(number, start, bytes.count)
            if count < 0 {
                return errno == EINTR ? .more : .failed
            }
            if count == 0 {
                isAtEnd = true
                // An open pipe would go on reporting its end.
                readEnd.close()
                return .end
            }
            guard data.count + count <= ProcessRunner.maxOutputBytes else {
                return .tooLarge
            }
            data.append(contentsOf: bytes[..<count])
            return .more
        }
    }
}

/// A *kqueue* of macOS: lets one thread wait for data in several pipes, the end
/// of a process and a wake-up from another thread, all at once.
private final class EventQueue {
    private static let wakeUp: Int32 = 0
    private let descriptor: Descriptor

    init() throws(ProcessRunnerError) {
        descriptor = Descriptor(kqueue())
        // EV_CLEAR reports each wake-up only once.
        guard descriptor.number >= 0,
              change(Self.wakeUp, EVFILT_USER, flags: EV_ADD | EV_CLEAR, 0) else {
            throw .launchFailed
        }
    }

    /// Returns false if macOS refuses, for a process because it has ended.
    @discardableResult
    func watch(_ number: Int32, for filter: Int32, _ options: UInt32 = 0) -> Bool {
        change(number, filter, flags: EV_ADD, options)
    }

    /// Can be called on any thread, and also before `next`.
    func wake() {
        _ = change(Self.wakeUp, EVFILT_USER, flags: 0, UInt32(NOTE_TRIGGER))
    }

    /// Blocks until something happens or the time has passed.
    func next(within limit: Duration) -> [kevent] {
        let (seconds, attoseconds) = max(.zero, limit).components
        var timeout = timespec(tv_sec: Int(seconds), tv_nsec: Int(attoseconds / 1_000_000_000))
        return Array<kevent>(unsafeUninitializedCapacity: 4) { buffer, count in
            // -1 means a signal interrupted the wait: the caller then tries again.
            count = max(0, Int(kevent(descriptor.number, nil, 0, buffer.baseAddress, 4, &timeout)))
        }
    }

    private func change(_ number: Int32, _ filter: Int32, flags: Int32, _ options: UInt32) -> Bool {
        var change = kevent(
            ident: UInt(number),
            filter: Int16(filter),
            flags: UInt16(flags),
            fflags: options,
            data: 0,
            udata: nil
        )
        return kevent(descriptor.number, &change, 1, nil, 0, nil) == 0
    }
}

/// An open file descriptor. It is closed with the object at the latest.
private final class Descriptor {
    private(set) var number: Int32

    init(_ number: Int32) {
        self.number = number
    }

    func close() {
        if number >= 0 {
            Darwin.close(number)
            number = -1
        }
    }

    deinit {
        close()
    }
}
