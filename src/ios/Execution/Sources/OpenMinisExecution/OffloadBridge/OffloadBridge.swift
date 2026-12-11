/**
 * [INPUT]: depends on ExecutionContext, BinaryIO, Cancellation, CommandCatalog, Invocation, and ErrorMapping in Execution/OffloadBridge
 * [OUTPUT]: exports OffloadCommandBridge, inflight snapshots, cancellation controls, and registration/routing behavior
 * [POS]: central invocation router and cancellation/timeout supervisor for Execution/OffloadBridge; transport adapters register handlers here and facade code interrupts them here
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import os

public enum OffloadInflightState: Equatable, Sendable {
    case running
    case cancellationRequested(OffloadCancellationReason)
    case abandoned(OffloadCancellationReason)
}

public struct OffloadInflightSnapshot: Equatable, Sendable {
    public var invocationID: UUID
    public var commandName: String
    public var sessionID: String?
    public var ownerID: String?
    public var startedAt: Date
    public var state: OffloadInflightState

    public init(
        invocationID: UUID,
        commandName: String,
        sessionID: String?,
        ownerID: String?,
        startedAt: Date,
        state: OffloadInflightState
    ) {
        self.invocationID = invocationID
        self.commandName = commandName
        self.sessionID = sessionID
        self.ownerID = ownerID
        self.startedAt = startedAt
        self.state = state
    }
}

private enum HandlerOutcome: Sendable {
    case completed(Int32)
    case failed(MappedOffloadError)
}

private enum RaceEvent: Sendable {
    case handler(HandlerOutcome)
    case timeout
    case cancelled(OffloadCancellationReason)
}

private final class FirstCompletion<Value: Sendable>: @unchecked Sendable {
    private struct State {
        var result: Value?
        var continuations: [CheckedContinuation<Value, Never>] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func complete(_ value: Value) {
        let continuations = state.withLock { state in
            if state.result != nil {
                return [CheckedContinuation<Value, Never>]()
            }
            state.result = value
            let continuations = state.continuations
            state.continuations.removeAll()
            return continuations
        }
        for continuation in continuations {
            continuation.resume(returning: value)
        }
    }

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            let existing = state.withLock { state -> Value? in
                if let result = state.result {
                    return result
                }
                state.continuations.append(continuation)
                return nil
            }
            if let existing {
                continuation.resume(returning: existing)
            }
        }
    }
}

/// Data-driven registry, invocation router, timeout supervisor, and explicit
/// cancellation owner for migrated native offload commands.
///
/// The bridge intentionally separates "request cancellation" from "wait for
/// the handler". Cancellation only flips a cooperative token and optionally
/// invokes command-specific abort hooks. If a handler does not finish inside
/// the grace window, the caller receives an abandoned result instead of being
/// blocked behind a wedged framework or synchronization primitive.
public actor OffloadCommandBridge {
    public struct Configuration: Equatable, Sendable {
        public var defaultCancellationGrace: TimeInterval
        public var defaultTimeout: TimeInterval?
        public var writesInfrastructureDiagnostics: Bool

        public init(
            defaultCancellationGrace: TimeInterval = 3,
            defaultTimeout: TimeInterval? = nil,
            writesInfrastructureDiagnostics: Bool = true
        ) {
            self.defaultCancellationGrace = defaultCancellationGrace
            self.defaultTimeout = defaultTimeout
            self.writesInfrastructureDiagnostics = writesInfrastructureDiagnostics
        }
    }

    private struct ExecutionEntry: Sendable {
        var descriptor: OffloadCommandDescriptor
        var handler: any OffloadCommandHandler
    }

    private struct InflightRecord {
        var snapshot: OffloadInflightSnapshot
        var cancellation: OffloadCancellationToken
    }

    private struct ExecutionOutcome {
        var result: OffloadResult
        var handlerTask: Task<HandlerOutcome, Never>
        var handlerFinished: Bool
    }

    private let configuration: Configuration
    private var entries: [String: ExecutionEntry] = [:]
    private var inflight: [UUID: InflightRecord] = [:]

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    public var registeredDescriptors: [OffloadCommandDescriptor] {
        entries.values.map(\.descriptor).sorted { $0.name < $1.name }
    }

    public var inflightSnapshots: [OffloadInflightSnapshot] {
        inflight.values.map(\.snapshot).sorted { $0.startedAt < $1.startedAt }
    }

    public func register(
        descriptor: OffloadCommandDescriptor,
        handler: any OffloadCommandHandler
    ) throws {
        guard !descriptor.name.isEmpty else {
            throw OffloadBridgeError.invalidRegistration("command name must not be empty")
        }
        guard entries[descriptor.name] == nil else {
            throw OffloadBridgeError.duplicateCommand(descriptor.name)
        }
        entries[descriptor.name] = ExecutionEntry(descriptor: descriptor, handler: handler)
    }

    public func isRegistered(commandName: String) -> Bool {
        entries[commandName] != nil
    }

    @discardableResult
    public func cancelInvocation(
        _ invocationID: UUID,
        reason: OffloadCancellationReason = .facadeStop
    ) -> Bool {
        guard let record = inflight[invocationID] else {
            return false
        }
        record.cancellation.cancel(reason)
        inflight[invocationID]?.snapshot.state = .cancellationRequested(reason)
        return true
    }

    /// Cancellation matching facade-core interruption semantics: nil session
    /// or owner is a wildcard, not a match for a missing value. When both are
    /// supplied, an invocation must match both.
    @discardableResult
    public func cancelMatching(
        sessionID: String? = nil,
        ownerID: String? = nil,
        reason: OffloadCancellationReason = .facadeStop
    ) -> Int {
        let matches = inflight.values.filter { record in
            (sessionID == nil || record.snapshot.sessionID == sessionID) &&
                (ownerID == nil || record.snapshot.ownerID == ownerID)
        }
        for match in matches {
            match.cancellation.cancel(reason)
            inflight[match.snapshot.invocationID]?.snapshot.state = .cancellationRequested(reason)
        }
        return matches.count
    }

    @discardableResult
    public func cancelSession(
        _ sessionID: String,
        reason: OffloadCancellationReason = .facadeStop
    ) -> Int {
        cancelMatching(sessionID: sessionID, reason: reason)
    }

    @discardableResult
    public func cancelOwner(
        _ ownerID: String,
        reason: OffloadCancellationReason = .facadeStop
    ) -> Int {
        cancelMatching(ownerID: ownerID, reason: reason)
    }

    @discardableResult
    public func cancelAll(reason: OffloadCancellationReason = .facadeStop) -> Int {
        cancelMatching(reason: reason)
    }

    /// Route one invocation. This method never blocks the actor waiting for
    /// lower-level locks directly; it awaits the handler race and remains
    /// reentrant for cancellation calls.
    public func handle(_ invocation: OffloadInvocation) async -> OffloadResult {
        guard let entry = entries[invocation.commandName] else {
            let mapped = OffloadErrorMapper.map(
                OffloadBridgeError.unknownCommand(invocation.commandName),
                commandName: invocation.commandName
            )
            await OffloadErrorMapper.write(mapped, to: invocation.standardError)
            return OffloadResult(exitStatus: mapped.status, termination: .completed, duration: 0, diagnostic: mapped.message)
        }

        let snapshot = OffloadInflightSnapshot(
            invocationID: invocation.context.invocationID,
            commandName: invocation.commandName,
            sessionID: invocation.context.sessionID,
            ownerID: invocation.context.ownerID,
            startedAt: invocation.context.requestedAt,
            state: .running
        )
        inflight[invocation.context.invocationID] = InflightRecord(
            snapshot: snapshot,
            cancellation: invocation.cancellation
        )

        let outcome = await withTaskCancellationHandler {
            await execute(entry: entry, invocation: invocation)
        } onCancel: {
            invocation.cancellation.cancel(.swiftTaskCancellation)
        }

        if outcome.handlerFinished {
            inflight.removeValue(forKey: invocation.context.invocationID)
        } else {
            if case let .abandoned(reason) = outcome.result.termination {
                inflight[invocation.context.invocationID]?.snapshot.state = .abandoned(reason)
            }
            let invocationID = invocation.context.invocationID
            Task {
                _ = await outcome.handlerTask.value
                self.finishInflight(invocationID)
            }
        }
        return outcome.result
    }

    private func finishInflight(_ invocationID: UUID) {
        inflight.removeValue(forKey: invocationID)
    }

    private func execute(
        entry: ExecutionEntry,
        invocation: OffloadInvocation
    ) async -> ExecutionOutcome {
        let started = Date()
        let first = FirstCompletion<RaceEvent>()
        let commandName = invocation.commandName
        let handlerTask = Task<HandlerOutcome, Never>.detached {
            do {
                let status = try await entry.handler.handle(invocation)
                return .completed(status)
            } catch {
                return .failed(OffloadErrorMapper.map(error, commandName: commandName))
            }
        }

        let handlerObserver = Task {
            first.complete(.handler(await handlerTask.value))
        }

        var timeoutTask: Task<Void, Never>?
        if let timeout = invocation.context.timeout ?? configuration.defaultTimeout, timeout > 0 {
            timeoutTask = Task {
                await sleep(seconds: timeout)
                first.complete(.timeout)
            }
        }

        let cancellationObserverID = invocation.cancellation.onCancel { reason in
            first.complete(.cancelled(reason))
        }

        let event = await first.wait()
        handlerObserver.cancel()
        timeoutTask?.cancel()
        invocation.cancellation.removeObserver(cancellationObserverID)

        switch event {
        case let .handler(outcome):
            if let reason = invocation.cancellation.cancellationReason {
                let termination: OffloadTermination = reason == .timeout ? .timedOut : .cancelled(reason)
                let status: Int32 = reason == .timeout ? 124 : 130
                let result = OffloadResult(
                    exitStatus: status,
                    termination: termination,
                    duration: Date().timeIntervalSince(started),
                    diagnostic: interruptionDiagnostic(reason: reason, invocation: invocation, abandoned: false)
                )
                return ExecutionOutcome(result: result, handlerTask: handlerTask, handlerFinished: true)
            }
            let result = await result(
                for: outcome,
                termination: .completed,
                started: started,
                invocation: invocation
            )
            return ExecutionOutcome(result: result, handlerTask: handlerTask, handlerFinished: true)
        case .timeout:
            return await finishAfterInterruption(
                reason: .timeout,
                termination: .timedOut,
                invocation: invocation,
                handlerTask: handlerTask,
                started: started
            )
        case let .cancelled(reason):
            return await finishAfterInterruption(
                reason: reason,
                termination: .cancelled(reason),
                invocation: invocation,
                handlerTask: handlerTask,
                started: started
            )
        }
    }

    private func finishAfterInterruption(
        reason: OffloadCancellationReason,
        termination: OffloadTermination,
        invocation: OffloadInvocation,
        handlerTask: Task<HandlerOutcome, Never>,
        started: Date
    ) async -> ExecutionOutcome {
        invocation.cancellation.cancel(reason)
        handlerTask.cancel()
        let grace = max(0, invocation.context.cancellationGrace ?? configuration.defaultCancellationGrace)
        if grace > 0 {
            let finished = FirstCompletion<Bool>()
            let completionObserver = Task {
                _ = await handlerTask.value
                finished.complete(true)
            }
            let graceTimer = Task {
                await sleep(seconds: grace)
                finished.complete(false)
            }
            let completed = await finished.wait()
            completionObserver.cancel()
            graceTimer.cancel()
            if completed {
                _ = await handlerTask.value
                let status: Int32 = reason == .timeout ? 124 : 130
                let result = OffloadResult(
                    exitStatus: status,
                    termination: termination,
                    duration: Date().timeIntervalSince(started),
                    diagnostic: interruptionDiagnostic(reason: reason, invocation: invocation, abandoned: false)
                )
                return ExecutionOutcome(result: result, handlerTask: handlerTask, handlerFinished: true)
            }
        }

        let status: Int32 = reason == .timeout ? 124 : 130
        let diagnostic = interruptionDiagnostic(reason: reason, invocation: invocation, abandoned: true)
        if configuration.writesInfrastructureDiagnostics {
            try? await invocation.standardError.writeUTF8(diagnostic + "\n")
        }
        let result = OffloadResult(
            exitStatus: status,
            termination: .abandoned(reason),
            duration: Date().timeIntervalSince(started),
            diagnostic: diagnostic
        )
        return ExecutionOutcome(result: result, handlerTask: handlerTask, handlerFinished: false)
    }

    private func result(
        for outcome: HandlerOutcome,
        termination: OffloadTermination,
        started: Date,
        invocation: OffloadInvocation
    ) async -> OffloadResult {
        let duration = Date().timeIntervalSince(started)
        switch outcome {
        case let .completed(status):
            return OffloadResult(exitStatus: status, termination: termination, duration: duration)
        case let .failed(mapped):
            await OffloadErrorMapper.write(mapped, to: invocation.standardError)
            return OffloadResult(exitStatus: mapped.status, termination: termination, duration: duration, diagnostic: mapped.message)
        }
    }

    private func interruptionDiagnostic(
        reason: OffloadCancellationReason,
        invocation: OffloadInvocation,
        abandoned: Bool
    ) -> String {
        let suffix = abandoned ? "invocation abandoned after cancellation grace" : "handler exited within cancellation grace"
        if reason == .timeout {
            let timeout = (invocation.context.timeout ?? configuration.defaultTimeout).map { String(format: "%.3f", $0) } ?? "unknown"
            return "\(invocation.commandName): timed out after \(timeout)s; \(suffix)"
        }
        return "\(invocation.commandName): \(reason.diagnosticDescription); \(suffix)"
    }
}

private func sleep(seconds: TimeInterval) async {
    guard seconds > 0 else { return }
    let maximum = Double(UInt64.max / 2) / 1_000_000_000
    let clamped = min(seconds, maximum)
    let nanoseconds = UInt64(clamped * 1_000_000_000)
    try? await Task.sleep(nanoseconds: nanoseconds)
}
