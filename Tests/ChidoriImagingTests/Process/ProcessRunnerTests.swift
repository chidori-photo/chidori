// Covers how tools are run, in features/indexing/metadata-readers.feature.
import Darwin
import Foundation
import Testing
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
    within limit: Duration = .seconds(20),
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

private func runShell(_ script: String, timeoutSeconds: Double = 30) throws -> ProcessOutput {
    try ProcessRunner.runBlocking(
        executablePath: "/bin/sh",
        arguments: ["-c", script],
        timeoutSeconds: timeoutSeconds
    )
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

    @Test func runDoesNotWaitForAThreadOfTheGlobalQueue() async {
        let queue = ExhaustedGlobalQueue()
        defer { queue.release() }
        let result = Box<Result<ProcessOutput, any Error>>()
        let task = Task {
            do {
                result.value = .success(try await ProcessRunner.run(
                    executablePath: "/bin/echo",
                    arguments: ["complete"],
                    timeoutSeconds: 30
                ))
            } catch {
                result.value = .failure(error)
            }
        }

        #expect(await waitUntil(within: .seconds(10)) { result.value != nil })
        queue.release()
        await task.value
        #expect((try? result.value?.get().stdout) == Data("complete\n".utf8))
    }

    /// The shell ends at once, but a process it started still writes.
    @Test func outputWrittenAfterTheProcessEndedIsNotCutOff() throws {
        let output = try runShell("(sleep 1; echo late) & echo early")
        #expect(String(decoding: output.stdout, as: UTF8.self) == "early\nlate\n")
    }
}
