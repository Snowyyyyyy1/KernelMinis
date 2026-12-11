/**
 * [INPUT]: depends on Foundation, SwiptermKit pipe stdio/process control, SwiptermKernel native kernel, execution layout/model, and offload registration types
 * [OUTPUT]: exports SwiptermExecutionCoordinator, its configuration, runtime errors, low-level host-command registration hook, and offload registration overloads
 * [POS]: Swipterm implementation of the MinisExecutionBackend facade in OpenMinis/Execution; owns boot, hidden mounts, per-run pipes, timeout, and cancellation dispatch
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import SwiptermKernel
import SwiptermKit

public enum SwiptermExecutionError: Error, Equatable, Sendable, LocalizedError {
    case runtimeNotBooted
    case runtimeBootInProgress
    case duplicateHostCommand(String)
    case guestPathNotDirectory(String)
    case invalidExternalMount(String)
    case externalMountFailures([String])

    public var errorDescription: String? {
        switch self {
        case .runtimeNotBooted:
            return "The Linux runtime is not booted."
        case .runtimeBootInProgress:
            return "The Linux runtime is already booting."
        case let .duplicateHostCommand(name):
            return "A host command named '\(name)' is already registered."
        case let .guestPathNotDirectory(path):
            return "Guest path '\(path)' exists but is not a directory."
        case let .invalidExternalMount(path):
            return "External mount guest path '\(path)' must be under /var/minis/mounts."
        case let .externalMountFailures(paths):
            return "Failed to reconcile external mounts: \(paths.joined(separator: ", "))."
        }
    }
}

/// Low-level registration record for Execution/OffloadBridge. This hook is
/// intentionally not part of `MinisExecutionBackend`: agent/UI callers must
/// never see `HostCommandInvocation`, while the offload adapter owned beside
/// this module needs one narrow seam into SwiptermKit's transport.
public struct SwiptermHostCommandRegistration: Sendable {
    public var name: String
    public var handler: @Sendable (HostCommandInvocation) async throws -> Int32

    public init(
        name: String,
        handler: @escaping @Sendable (HostCommandInvocation) async throws -> Int32
    ) {
        self.name = name
        self.handler = handler
    }
}

private final class CompatibilityProcessIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var next: Int32 = 10_000

    func make() -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        let value = next
        next = next == Int32.max ? 10_000 : next + 1
        return value
    }
}

/// Holds the unstructured pump/observer tasks for a run so they can be
/// started after the result continuation exists and cancelled when it returns.
/// The termination observer is deliberately not cancelled: SwiptermKit's
/// `LinuxProcess.termination` continuation is not cancellation-aware, and
/// cancelling the observing task would not remove that waiter.
private final class ExecutionTaskSet: @unchecked Sendable {
    private let lock = NSLock()
    private var cancellableTasks: [Task<Void, Never>] = []

    func add(_ task: Task<Void, Never>) {
        lock.lock()
        cancellableTasks.append(task)
        lock.unlock()
    }

    func cancelAndRemoveAll() {
        lock.lock()
        let tasks = cancellableTasks
        cancellableTasks.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
    }
}

/// Swipterm-backed execution coordinator. Its concurrency contract follows
/// the post-2026-05-25 ISH coordinator: every run is a fresh process and there
/// is no FIFO or per-session serialization. Session identity is explicit in
/// `ExecutionContext`; the guest filesystem view is created by
/// `minis-session-exec` in a private mount namespace for each process.
public actor SwiptermExecutionCoordinator: MinisExecutionBackend {
    public struct Configuration: Sendable {
        public var rootImage: URL
        public var layout: MinisExecutionLayout
        public var hostname: String
        public var readyTimeout: TimeInterval
        public var defaultCommandTimeout: TimeInterval
        public var stopAbandonGrace: TimeInterval
        public var terminationEscalationDelay: TimeInterval
        public var consoleOutput: (@Sendable (Data) -> Void)?

        public init(
            rootImage: URL,
            layout: MinisExecutionLayout,
            hostname: String = "openminis",
            readyTimeout: TimeInterval = 30,
            defaultCommandTimeout: TimeInterval = 300,
            stopAbandonGrace: TimeInterval = 3,
            terminationEscalationDelay: TimeInterval = 1,
            consoleOutput: (@Sendable (Data) -> Void)? = nil
        ) {
            self.rootImage = rootImage
            self.layout = layout
            self.hostname = hostname
            self.readyTimeout = readyTimeout
            self.defaultCommandTimeout = defaultCommandTimeout
            self.stopAbandonGrace = stopAbandonGrace
            self.terminationEscalationDelay = terminationEscalationDelay
            self.consoleOutput = consoleOutput
        }
    }

    private static let signalQueue = DispatchQueue(label: "com.openminis.execution.swipterm.signal", qos: .userInitiated)

    private let configuration: Configuration
    private let cancellationRegistry = ExecutionCancellationRegistry()
    private let processIDs = CompatibilityProcessIDs()
    private var runtime: LinuxRuntime?
    private var bootInProgress = false
    private var hostCommandRegistrations: [SwiptermHostCommandRegistration] = []
    private var externalMounts: [ExternalMountSpec] = []
    private var appliedExternalMounts: [String: ExternalMountSpec] = [:]
    private var lastPreparedSessionID: String?

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    /// Boot the runtime in managed mode with the native Swipterm kernel. The
    /// app integration layer owns when this is called; `run` deliberately
    /// throws instead of lazily booting, preserving ISHCoordinator's
    /// kernelNotBooted contract.
    public func boot() async throws {
        if runtime != nil { return }
        guard !bootInProgress else { throw SwiptermExecutionError.runtimeBootInProgress }
        bootInProgress = true
        defer { bootInProgress = false }

        MinisExecutionMigrationSeam.setSwiptermExecutionActive(true)
        do {
        try configuration.layout.ensureHostDirectories()
        let registrations = hostCommandRegistrations
        let layout = configuration.layout
        let linuxConfiguration = LinuxRuntime.Configuration(
            root: configuration.rootImage,
            initMode: .managed,
            kernel: .native(.swipterm),
            hostname: configuration.hostname,
            consoleOutput: configuration.consoleOutput
        )
        let booted = try await LinuxRuntime.boot(linuxConfiguration) { runtime in
            try await prepareGuestRuntime(runtime, layout: layout)
            for registration in registrations {
                try await runtime.registerCommand(named: registration.name, handler: registration.handler)
            }
        }
        do {
            try await booted.waitReady(timeout: configuration.readyTimeout)
        } catch {
            booted.shutdown()
            throw error
        }
        runtime = booted
        try await reconcileExternalMounts()
        } catch {
            MinisExecutionMigrationSeam.setSwiptermExecutionActive(false)
            throw error
        }
    }

    /// Shut down the runtime. Executions already in flight are runtime objects
    /// and may finish or fail as the VM tears down; this method does not
    /// fabricate results for them.
    public func shutdown() {
        guard let runtime else { return }
        self.runtime = nil
        appliedExternalMounts.removeAll()
        runtime.shutdown()
    }

    /// Best-effort lifecycle forwarding for app background/foreground hooks.
    /// These are no-ops before boot or after shutdown, matching LinuxRuntime's
    /// own best-effort behavior for a partially torn-down runtime.
    public func suspend() {
        runtime?.suspend()
    }

    public func resume() {
        runtime?.resume()
    }

    public func reclaimMemory() {
        runtime?.reclaimMemory()
    }

    /// Read-only snapshots used only by the execution/offload integration layer.
    public func layoutSnapshot() -> MinisExecutionLayout {
        configuration.layout
    }

    public func externalMountSnapshot() -> [ExternalMountSpec] {
        externalMounts
    }

    public func timingSnapshot() -> (defaultCommandTimeout: TimeInterval, cancellationGrace: TimeInterval) {
        (configuration.defaultCommandTimeout, configuration.stopAbandonGrace)
    }

    /// Nonblocking observers are invoked after the in-flight process snapshot is
    /// selected. They must dispatch, never wait; the offload bridge uses this
    /// seam to keep owner/session cancellation inside one contract.
    @discardableResult
    nonisolated public func addInterruptionObserver(_ observer: @escaping @Sendable (String?, String?) -> Void) -> UUID {
        cancellationRegistry.addInterruptionObserver(observer)
    }

    nonisolated public func removeInterruptionObserver(_ id: UUID) {
        cancellationRegistry.removeInterruptionObserver(id)
    }

    func runtimeForIntegration() throws -> LinuxRuntime {
        guard let runtime else { throw SwiptermExecutionError.runtimeNotBooted }
        return runtime
    }

    /// Register a host command for the offload bridge. Pre-boot registrations
    /// are applied inside LinuxRuntime.boot's prepare phase; post-boot
    /// registrations are forwarded directly. This method is intentionally
    /// narrow transport glue. TODO(execution-integration): the OffloadBridge
    /// owner adapts legacy fd-based handlers to this hook; UI/agent code must
    /// continue to use MinisExecutionBackend and never HostCommandInvocation.
    public func registerHostCommand(_ registration: SwiptermHostCommandRegistration) async throws {
        guard !hostCommandRegistrations.contains(where: { $0.name == registration.name }) else {
            throw SwiptermExecutionError.duplicateHostCommand(registration.name)
        }
        // Registration during boot would be ambiguous: the boot prepare
        // closure has already snapshotted the pre-boot list. Fail explicitly
        // rather than silently losing that registration.
        guard !bootInProgress else { throw SwiptermExecutionError.runtimeBootInProgress }
        if let runtime {
            try await runtime.registerCommand(named: registration.name, handler: registration.handler)
        }
        hostCommandRegistrations.append(registration)
    }

    public func registerHostCommand(
        named name: String,
        handler: @escaping @Sendable (HostCommandInvocation) async throws -> Int32
    ) async throws {
        try await registerHostCommand(SwiptermHostCommandRegistration(name: name, handler: handler))
    }

    /// Owned offload bridge. It is transport-neutral; the installer below is
    /// the only place where it is connected to SwiptermKit host commands.
    nonisolated public let offloadBridge = OffloadCommandBridge()

    @discardableResult
    public func installLegacyOffloads(
        bindings: [LegacyOffloadBinding],
        requireCompleteCatalog: Bool = true
    ) async throws -> SwiptermOffloadInstallReport {
        try await installLegacyOffloads(
            registrations: bindings.map { $0.makeRegistration() },
            requireCompleteCatalog: requireCompleteCatalog
        )
    }

    @discardableResult
    public func installLegacyOffloads(
        registrations: [LegacyOffloadRegistration],
        requireCompleteCatalog: Bool = true
    ) async throws -> SwiptermOffloadInstallReport {
        try await SwiptermOffloadBridgeInstaller(coordinator: self, bridge: offloadBridge).install(
            registrations: registrations,
            requireCompleteCatalog: requireCompleteCatalog
        )
    }

    @discardableResult
    public func installLegacyOffloadCatalog(requireCompleteCatalog: Bool = true) async throws -> SwiptermOffloadInstallReport {
        let bindings = try LegacyOffloadBindingFactory.captureCatalogBindings()
        return try await installLegacyOffloads(bindings: bindings, requireCompleteCatalog: requireCompleteCatalog)
    }

    public func prepareSession(_ sessionID: String) async throws {
        guard !sessionID.isEmpty else { throw ExecutionRequestError.emptySessionID }
        try configuration.layout.ensureHostDirectories(sessionID: sessionID)
        lastPreparedSessionID = sessionID
    }

    public func removeSession(_ sessionID: String) async {
        cancellationRegistry.removeSession(sessionID)
        if lastPreparedSessionID == sessionID {
            lastPreparedSessionID = nil
        }
    }

    public func run(
        _ request: ExecutionRequest,
        events: @escaping ExecutionEventSink
    ) async throws -> ExecutionResult {
        try request.validate()
        guard let runtime else { throw SwiptermExecutionError.runtimeNotBooted }
        try await prepareSession(request.context.sessionID)

        let handle = ExecutionHandle(
            id: UUID(),
            compatibilityProcessID: processIDs.make()
        )
        let environment = environment(for: request.context)
        let stdinIO: LinuxProcess.StandardIO = switch request.stdin {
        case .none:
            .null
        case .data, .stream:
            .pipe
        }
        let argv = request.command.argv
        let process = try await runtime.spawn(LinuxProcess.Configuration(
            executablePath: configuration.layout.helperGuestPath,
            arguments: [request.context.sessionID, request.context.workingDirectory, "--"] + argv,
            environment: environment,
            workingDirectory: "/",
            standardInput: stdinIO,
            standardOutput: .pipe,
            standardError: .pipe
        ))

        let state = ExecutionRunState(events: events, captureLimit: request.captureLimit)
        let escalationDelay = configuration.terminationEscalationDelay
        cancellationRegistry.add(ExecutionCancellationRegistry.Entry(
            id: handle.id,
            sessionID: request.context.sessionID,
            ownerID: request.context.ownerID,
            markStopRequested: {
                state.markStopRequested()
            },
            signalTermination: {
                Self.signalTermination(process, escalationDelay: escalationDelay)
            },
            abandonAfterGrace: {
                state.finishAbandonedAfterStop()
            }
        ))
        events(.started(handle))
        defer {
            cancellationRegistry.remove(handle.id)
        }

        return await supervise(
            process: process,
            stdin: request.stdin,
            timeout: request.timeout ?? configuration.defaultCommandTimeout,
            state: state
        )
    }

    /// Nonblocking cancellation surface. This method is safe to call without
    /// entering the coordinator actor. Signal delivery itself is queued on a
    /// serial queue because runtime/guest control-plane calls must never block
    /// a UI caller; the abandon timer is scheduled independently so a blocked
    /// signal cannot delay completion of the waiting run.
    @discardableResult
    nonisolated public func interruptNonisolated(sessionID: String? = nil, ownerID: String? = nil) -> Int {
        let entries = cancellationRegistry.matching(sessionID: sessionID, ownerID: ownerID)
        for observer in cancellationRegistry.observers() {
            observer(sessionID, ownerID)
        }
        for entry in entries {
            entry.markStopRequested()
            entry.signalTermination()
            let grace = configuration.stopAbandonGrace
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grace) {
                entry.abandonAfterGrace()
            }
        }
        return entries.count
    }

    @discardableResult
    nonisolated public func interrupt(sessionID: String?, ownerID: String?) -> Int {
        interruptNonisolated(sessionID: sessionID, ownerID: ownerID)
    }

    public func hostURL(for linuxPath: String, sessionID: String?) async -> URL? {
        configuration.layout.hostURL(
            forGuestPath: linuxPath,
            sessionID: sessionID ?? lastPreparedSessionID,
            externalMounts: externalMounts
        )
    }

    /// Store and reconcile the external mount snapshot. Bookmark resolution
    /// and startAccessingSecurityScopedResource lifetime are intentionally out
    /// of scope here. TODO(execution-integration): MountedFoldersManager must
    /// keep security-scope access alive for the entire mount lifetime before
    /// calling this method.
    public func applyExternalMounts(_ mounts: [ExternalMountSpec]) async throws {
        for mount in mounts {
            guard mount.linuxDir.hasPrefix(MinisExecutionLayout.externalMountsGuestBase + "/") else {
                throw SwiptermExecutionError.invalidExternalMount(mount.linuxDir)
            }
        }
        externalMounts = mounts
        // A snapshot arriving while boot is suspended in its prepare phase is
        // not lost: boot reconciles the latest value immediately after
        // waitReady. Direct runtime mutation resumes only after boot finishes.
        guard !bootInProgress else { return }
        if runtime != nil {
            try await reconcileExternalMounts()
        }
    }

    // MARK: - Runtime preparation

    private func prepareGuestRuntime(_ runtime: LinuxRuntime, layout: MinisExecutionLayout) async throws {
        for path in layout.requiredGuestDirectories {
            try await ensureGuestDirectory(path, on: runtime)
        }
        try await runtime.mount(
            layout.sessionsHostRoot,
            at: MinisExecutionLayout.hiddenSessionsGuestRoot,
            readOnly: false
        )
        for bucket in layout.globalBuckets {
            try await runtime.mount(bucket.hostURL, at: bucket.hiddenGuestPath, readOnly: false)
        }
    }

    private func ensureGuestDirectory(_ path: String, on runtime: LinuxRuntime) async throws {
        do {
            let type = try await runtime.fileSystem.stat(path)
            guard type == .directory else {
                throw SwiptermExecutionError.guestPathNotDirectory(path)
            }
        } catch let error as LinuxError where error == .ENOENT {
            try await runtime.fileSystem.createDirectory(path, permissions: 0o755, withIntermediateDirectories: true)
        }
    }

    private func reconcileExternalMounts() async throws {
        guard let runtime else { return }
        var desired: [String: ExternalMountSpec] = [:]
        for mount in externalMounts {
            desired[mount.linuxDir] = mount
        }

        var failures: [String] = []
        for stale in appliedExternalMounts.keys.sorted() where desired[stale] == nil {
            do {
                try await runtime.unmount(at: stale)
                appliedExternalMounts.removeValue(forKey: stale)
            } catch {
                failures.append(stale)
            }
        }

        for linuxDir in desired.keys.sorted() {
            guard let mount = desired[linuxDir] else { continue }
            if appliedExternalMounts[linuxDir] == mount { continue }
            if appliedExternalMounts[linuxDir] != nil {
                do {
                    try await runtime.unmount(at: linuxDir)
                    appliedExternalMounts.removeValue(forKey: linuxDir)
                } catch {
                    failures.append(linuxDir)
                    continue
                }
            }
            do {
                try await runtime.mount(URL(fileURLWithPath: mount.hostPath, isDirectory: true), at: linuxDir, readOnly: mount.readOnly)
                appliedExternalMounts[linuxDir] = mount
            } catch {
                failures.append(linuxDir)
            }
        }

        if !failures.isEmpty {
            throw SwiptermExecutionError.externalMountFailures(failures)
        }
    }

    // MARK: - Per-run supervision

    private func supervise(
        process: LinuxProcess,
        stdin: ExecutionStdin,
        timeout: TimeInterval,
        state: ExecutionRunState
    ) async -> ExecutionResult {
        let tasks = ExecutionTaskSet()
        let terminationObserver = Task {
            let termination = await process.termination
            state.processTerminated(termination)
        }

        let result = await withCheckedContinuation { continuation in
            state.installContinuation(continuation)
            startPumpTasks(process: process, stdin: stdin, timeout: timeout, state: state, tasks: tasks)
        }
        tasks.cancelAndRemoveAll()
        // Keep the termination observer alive until the process really exits.
        // Cancelling it would not cancel SwiptermKit's internal waiter, so it
        // only creates a misleading task hierarchy for abandoned processes.
        _ = terminationObserver
        return result
    }

    private func startPumpTasks(
        process: LinuxProcess,
        stdin: ExecutionStdin,
        timeout: TimeInterval,
        state: ExecutionRunState,
        tasks: ExecutionTaskSet
    ) {
        let escalationDelay = configuration.terminationEscalationDelay
        if let output = process.standardOutput {
            tasks.add(Task {
                defer { state.closeStdout() }
                while let chunk = try? await output.read() {
                    state.appendStdout(chunk)
                }
            })
        } else {
            state.closeStdout()
        }

        if let error = process.standardError {
            tasks.add(Task {
                defer { state.closeStderr() }
                while let chunk = try? await error.read() {
                    state.appendStderr(chunk)
                }
            })
        } else {
            state.closeStderr()
        }

        if let input = process.standardInput {
            tasks.add(Task {
                defer { input.close() }
                do {
                    switch stdin {
                    case .none:
                        break
                    case let .data(data):
                        if !data.isEmpty {
                            try await input.write(data)
                        }
                    case let .stream(stream):
                        for await chunk in stream {
                            if !chunk.isEmpty {
                                try await input.write(chunk)
                            }
                        }
                    }
                } catch {
                    // Broken stdin is equivalent to EOF for the guest. stdout,
                    // stderr, process termination, timeout, and Stop remain
                    // authoritative completion paths.
                }
            })
        }

        tasks.add(Task {
            let nanoseconds = Self.nanoseconds(for: timeout)
            if nanoseconds > 0 {
                try? await Task.sleep(nanoseconds: nanoseconds)
            }
            guard !Task.isCancelled else { return }
            if state.finishTimedOut() {
                Self.signalTermination(process, escalationDelay: escalationDelay)
            }
        })
    }

    /// Dispatch TERM then KILL escalation without blocking the caller. The
    /// process-group semantics are supplied by the SwiptermKit guest patch;
    /// on an unpatched runtime this still terminates the leader but cannot be
    /// represented here as a complete group kill. TODO(runtime-integration):
    /// link the merged pipe+process-group artifact before enabling this as the
    /// production backend.
    nonisolated private static func signalTermination(_ process: LinuxProcess, escalationDelay: TimeInterval) {
        let term = LinuxSignal(rawValue: 15)
        signalQueue.async {
            try? process.send(term)
        }
        signalQueue.asyncAfter(deadline: .now() + max(0, escalationDelay)) {
            try? process.send(.kill)
        }
    }

    private static func nanoseconds(for interval: TimeInterval) -> UInt64 {
        guard interval.isFinite, interval > 0 else { return 0 }
        let maxSeconds = Double(UInt64.max) / 1_000_000_000
        return UInt64(min(interval, maxSeconds) * 1_000_000_000)
    }

    // MARK: - Environment

    /// Build the exact guest environment. OpenMinis requires `/run/host-bin`
    /// explicitly because non-interactive spawn does not read shell profile
    /// hooks. User-supplied PATH entries are preserved after the host-command
    /// directory. MINIS_SESSION_ID/MINIS_OWNER_ID are compatibility inputs for
    /// the offload transition; the explicit ExecutionContext remains the
    /// authoritative facade contract.
    private func environment(for context: ExecutionContext) -> [String: String] {
        var environment: [String: String] = [
            "HOME": "/root",
            "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "TERM": "linux",
        ]
        for (name, value) in context.environment {
            environment[name] = value
        }

        let hostBin = "/run/host-bin"
        let existingPath = environment["PATH"] ?? ""
        let pathComponents = existingPath.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let withoutHostBin = pathComponents.filter { $0 != hostBin }
        environment["PATH"] = ([hostBin] + withoutHostBin).joined(separator: ":")

        environment["MINIS_SESSION_ID"] = context.sessionID
        if let ownerID = context.ownerID {
            environment["MINIS_OWNER_ID"] = ownerID
        } else {
            environment.removeValue(forKey: "MINIS_OWNER_ID")
        }
        return environment
    }
}
