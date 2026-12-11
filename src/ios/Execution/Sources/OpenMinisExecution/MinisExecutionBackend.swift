/**
 * [INPUT]: depends on Foundation URL and the execution model
 * [OUTPUT]: exports the MinisExecutionBackend facade protocol
 * [POS]: backend-independent boundary for OpenMinis UI/agent callers; SwiptermExecutionCoordinator is the Swipterm implementation
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Stable execution facade for OpenMinis UI, chat, agent, and session code.
/// SwiptermKit types deliberately do not appear here: callers depend on the
/// execution contract, not on `LinuxRuntime`, so the iSH backend can remain
/// behind the same boundary during migration and rollback.
///
/// Integration boundary notes:
/// - callers must stop passing implicit global state; session ID, cwd, env,
///   argv, and owner ID belong in `ExecutionRequest.context` / `command`.
/// - caller-owned environment secrets are injected by the legacy adapter's
///   environment provider; this protocol never reads EnvVarStore directly.
/// - interruption is request/dispatch semantics, not an awaitable guarantee
///   that the guest process has exited.
public protocol MinisExecutionBackend: Sendable {
    /// Ensure host-side per-session bucket directories exist and the session
    /// can be used by later executions. This is idempotent and non-destructive.
    func prepareSession(_ sessionID: String) async throws

    /// Forget execution bookkeeping for a removed session. Like the current
    /// coordinator, this does not delete host data and does not kill already
    /// running processes; callers must interrupt first when they want that.
    func removeSession(_ sessionID: String) async

    /// Run one independent guest process. Implementations must preserve
    /// stdout/stderr as separate binary streams and must not serialize behind
    /// other executions in the same session.
    func run(
        _ request: ExecutionRequest,
        events: @escaping ExecutionEventSink
    ) async throws -> ExecutionResult

    /// Dispatch interruption for matching in-flight processes. `sessionID`
    /// nil means every session; `ownerID` nil means every owner within the
    /// selected sessions. Returns the number of executions selected when the
    /// request was snapshotted, not the number proven to have died.
    @discardableResult
    func interrupt(sessionID: String?, ownerID: String?) -> Int

    /// Dispatch interruption for every in-flight execution.
    @discardableResult
    func interruptAll() -> Int

    /// Resolve a host-backed guest path. Per-session buckets require the
    /// explicit session ID; implementations may use a compatibility mounted
    /// session fallback only during migration, never as the primary route.
    func hostURL(for linuxPath: String, sessionID: String?) async -> URL?

    /// Reconcile user external mounts. Security-scoped bookmark activation is
    /// a caller integration responsibility; this facade receives already
    /// resolved host paths and only owns runtime mount state.
    func applyExternalMounts(_ mounts: [ExternalMountSpec]) async throws
}

public extension MinisExecutionBackend {
    @discardableResult
    func interruptAll() -> Int {
        interrupt(sessionID: nil, ownerID: nil)
    }
}
