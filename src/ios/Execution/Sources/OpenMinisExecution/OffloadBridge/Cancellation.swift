/**
 * [INPUT]: depends on Foundation UUID and os OSAllocatedUnfairLock
 * [OUTPUT]: exports OffloadCancellationReason and OffloadCancellationToken
 * [POS]: cooperative cancellation primitive for Execution/OffloadBridge; the bridge, Swipterm adapter, legacy adapter, and command handlers share it
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import os

public enum OffloadCancellationReason: Equatable, Sendable {
    case guestAbort
    case facadeStop
    case sessionEnded
    case timeout
    case swiftTaskCancellation
    case custom(String)

    public var diagnosticDescription: String {
        switch self {
        case .guestAbort: return "guest abort"
        case .facadeStop: return "facade stop"
        case .sessionEnded: return "session ended"
        case .timeout: return "timeout"
        case .swiftTaskCancellation: return "Swift task cancellation"
        case let .custom(value): return value
        }
    }
}

/// Thread-safe cancellation token shared by the bridge and command-specific
/// migration adapters. Cancellation is cooperative: observers must be quick
/// and non-blocking, and handlers must check `isCancelled` or use the token to
/// unblock their own waits.
public final class OffloadCancellationToken: @unchecked Sendable {
    private struct State {
        var reason: OffloadCancellationReason?
        var waiters: [CheckedContinuation<OffloadCancellationReason, Never>] = []
        var observers: [UUID: @Sendable (OffloadCancellationReason) -> Void] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var isCancelled: Bool {
        state.withLock { $0.reason != nil }
    }

    public var cancellationReason: OffloadCancellationReason? {
        state.withLock { $0.reason }
    }

    public func cancel(_ newReason: OffloadCancellationReason) {
        let transition: (continuations: [CheckedContinuation<OffloadCancellationReason, Never>], callbacks: [@Sendable (OffloadCancellationReason) -> Void])? = state.withLock { state in
            if state.reason != nil {
                return nil
            }
            state.reason = newReason
            let continuations = state.waiters
            state.waiters.removeAll()
            return (continuations, state.observers.values.map { $0 })
        }
        guard let transition else {
            return
        }

        for continuation in transition.continuations {
            continuation.resume(returning: newReason)
        }
        for callback in transition.callbacks {
            callback(newReason)
        }
    }

    public func wait() async -> OffloadCancellationReason {
        await withCheckedContinuation { continuation in
            let existing = state.withLock { state -> OffloadCancellationReason? in
                if let reason = state.reason {
                    return reason
                }
                state.waiters.append(continuation)
                return nil
            }
            if let existing {
                continuation.resume(returning: existing)
            }
        }
    }

    @discardableResult
    public func onCancel(_ observer: @escaping @Sendable (OffloadCancellationReason) -> Void) -> UUID {
        let id = UUID()
        let existing = state.withLock { state -> OffloadCancellationReason? in
            if let reason = state.reason {
                return reason
            }
            state.observers[id] = observer
            return nil
        }
        if let existing {
            observer(existing)
        }
        return id
    }

    public func removeObserver(_ id: UUID) {
        _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }
}
