/**
 * [INPUT]: depends on Foundation and SwiptermKit process termination types
 * [OUTPUT]: provides capped output capture and per-run completion state
 * [POS]: internal binary stream/termination joiner for OpenMinis/Execution; SwiptermExecutionCoordinator drives it from pipe pump tasks
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import SwiptermKit

/// Tail-preserving capture buffer. The timeout compatibility path needs the
/// newest output, not the oldest; dropped bytes are counted so callers can
/// surface truncation explicitly instead of silently pretending completeness.
struct CappedData: Sendable {
    private(set) var data = Data()
    private(set) var droppedBytes = 0

    mutating func append(_ chunk: Data, limit: Int?) {
        guard !chunk.isEmpty else { return }
        guard let limit else {
            data.append(chunk)
            return
        }
        data.append(chunk)
        if data.count > limit {
            let overflow = data.count - max(0, limit)
            if overflow > 0 {
                data.removeFirst(overflow)
                droppedBytes += overflow
            }
        }
    }
}

/// Joins three asynchronous facts for one process: stdout EOF, stderr EOF,
/// and process termination. The continuation is resumed exactly once, either
/// when all three facts have arrived or when timeout/stop abandonment forces
/// an early result. All mutable state is lock-protected because pipe pumps,
/// the termination observer, timeout, and nonisolated Stop run concurrently.
final class ExecutionRunState: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private let events: ExecutionEventSink
    private let captureLimit: Int?
    private var stdoutCapture = CappedData()
    private var stderrCapture = CappedData()
    private var mergedCapture = CappedData()
    private var stdoutEOF = false
    private var stderrEOF = false
    private var processTermination: LinuxProcess.Termination?
    private var stopRequested = false
    private var eventsClosed = false
    private var finished = false
    private var continuation: CheckedContinuation<ExecutionResult, Never>?

    init(events: @escaping ExecutionEventSink, captureLimit: Int?) {
        self.events = events
        self.captureLimit = captureLimit
    }

    func installContinuation(_ continuation: CheckedContinuation<ExecutionResult, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func appendStdout(_ chunk: Data) {
        lock.lock()
        guard !eventsClosed else {
            lock.unlock()
            return
        }
        stdoutCapture.append(chunk, limit: captureLimit)
        mergedCapture.append(chunk, limit: captureLimit)
        events(.stdout(chunk))
        lock.unlock()
    }

    func appendStderr(_ chunk: Data) {
        lock.lock()
        guard !eventsClosed else {
            lock.unlock()
            return
        }
        stderrCapture.append(chunk, limit: captureLimit)
        mergedCapture.append(chunk, limit: captureLimit)
        events(.stderr(chunk))
        lock.unlock()
    }

    func closeStdout() {
        let completion = withLockUpdating {
            stdoutEOF = true
            return completeIfReadyLocked()
        }
        resume(completion)
    }

    func closeStderr() {
        let completion = withLockUpdating {
            stderrEOF = true
            return completeIfReadyLocked()
        }
        resume(completion)
    }

    func processTerminated(_ termination: LinuxProcess.Termination) {
        let completion = withLockUpdating {
            processTermination = termination
            return completeIfReadyLocked()
        }
        resume(completion)
    }

    func markStopRequested() {
        lock.lock()
        stopRequested = true
        lock.unlock()
    }

    /// Force completion for a timeout. Returns true only to the caller that
    /// won the one-shot completion race and therefore owns process cleanup.
    @discardableResult
    func finishTimedOut() -> Bool {
        forceFinish(.timedOut)
    }

    /// Force completion after Stop's grace period. The process may still be
    /// alive; callers must not represent this as proof of guest termination.
    @discardableResult
    func finishAbandonedAfterStop() -> Bool {
        forceFinish(.abandonedAfterStop)
    }

    private func forceFinish(_ termination: ExecutionTermination) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        finished = true
        eventsClosed = true
        let result = makeResultLocked(termination)
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
        return true
    }

    private func completeIfReadyLocked() -> (continuation: CheckedContinuation<ExecutionResult, Never>, result: ExecutionResult)? {
        guard !finished, let processTermination, stdoutEOF, stderrEOF else {
            return nil
        }
        finished = true
        eventsClosed = true
        let termination: ExecutionTermination
        if stopRequested {
            termination = .stopped
        } else {
            switch processTermination {
            case let .exited(status):
                termination = .exited(status)
            case let .signaled(signal):
                termination = .signaled(signal.rawValue)
            }
        }
        let result = makeResultLocked(termination)
        let continuation = self.continuation
        self.continuation = nil
        return continuation.map { ($0, result) }
    }

    private func makeResultLocked(_ termination: ExecutionTermination) -> ExecutionResult {
        ExecutionResult(
            termination: termination,
            stdout: stdoutCapture.data,
            stderr: stderrCapture.data,
            mergedOutput: mergedCapture.data,
            stdoutBytesDropped: stdoutCapture.droppedBytes,
            stderrBytesDropped: stderrCapture.droppedBytes
        )
    }

    private func withLockUpdating<T>(_ body: () -> T) -> T {
        lock.lock()
        let value = body()
        lock.unlock()
        return value
    }

    private func resume(_ completion: (continuation: CheckedContinuation<ExecutionResult, Never>, result: ExecutionResult)?) {
        guard let completion else { return }
        completion.continuation.resume(returning: completion.result)
    }
}
