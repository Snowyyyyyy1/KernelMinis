/**
 * [INPUT]: depends on Foundation NSLock and UUID
 * [OUTPUT]: provides ExecutionCancellationRegistry to the coordinator
 * [POS]: lock-protected nonisolated cancellation snapshot for OpenMinis/Execution; mirrors the stop path that must not enter the coordinator actor
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Lock-protected mirror of live executions. The coordinator actor can be
/// busy or blocked behind runtime work when Stop is pressed; this registry is
/// the only state the nonisolated cancellation path is allowed to touch.
final class ExecutionCancellationRegistry: @unchecked Sendable {
    struct Entry: Sendable {
        let id: UUID
        let sessionID: String
        let ownerID: String?
        let markStopRequested: @Sendable () -> Void
        let signalTermination: @Sendable () -> Void
        let abandonAfterGrace: @Sendable () -> Void
    }

    typealias InterruptionObserver = @Sendable (String?, String?) -> Void

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]
    private var interruptionObservers: [UUID: InterruptionObserver] = [:]

    func add(_ entry: Entry) {
        lock.lock()
        entries[entry.id] = entry
        lock.unlock()
    }

    func remove(_ id: UUID) {
        lock.lock()
        entries.removeValue(forKey: id)
        lock.unlock()
    }

    func contains(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[id] != nil
    }

    func addInterruptionObserver(_ observer: @escaping InterruptionObserver) -> UUID {
        let id = UUID()
        lock.lock()
        interruptionObservers[id] = observer
        lock.unlock()
        return id
    }

    func removeInterruptionObserver(_ id: UUID) {
        lock.lock()
        interruptionObservers.removeValue(forKey: id)
        lock.unlock()
    }

    func observers() -> [InterruptionObserver] {
        lock.lock()
        defer { lock.unlock() }
        return Array(interruptionObservers.values)
    }

    func removeSession(_ sessionID: String) {
        lock.lock()
        entries = entries.filter { $0.value.sessionID != sessionID }
        lock.unlock()
    }

    /// Selection rule mirrors ISHExecutionCoordinator.stopAllNonisolated:
    /// ownerless entries belong to their workspace/session key, while entries
    /// with an owner belong to that issuing owner.
    func matching(sessionID: String?, ownerID: String?) -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.filter { entry in
            if let sessionID, entry.sessionID != sessionID {
                return false
            }
            if let ownerID, (entry.ownerID ?? entry.sessionID) != ownerID {
                return false
            }
            return true
        }
    }
}
