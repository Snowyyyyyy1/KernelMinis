/**
 * [INPUT]: depends on Foundation value types
 * [OUTPUT]: exports execution request/result/context/event vocabulary and validation errors
 * [POS]: backend-independent execution model for OpenMinis/Execution; coordinator and legacy adapter consume it
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Errors produced before a request reaches the runtime. These are deliberate
/// programmer/input errors, not guest process failures; guest failures are
/// represented in `ExecutionResult`.
public enum ExecutionRequestError: Error, Equatable, Sendable, LocalizedError {
    case emptySessionID
    case sessionIDTooLong
    case invalidSessionIDComponent(String)
    case emptyWorkingDirectory
    case relativeWorkingDirectory(String)
    case nulInWorkingDirectory
    case emptyExecutablePath
    case emptyCommand
    case invalidEnvironmentName(String)
    case nulInEnvironment(String)

    public var errorDescription: String? {
        switch self {
        case .emptySessionID:
            return "Execution session ID must not be empty."
        case .sessionIDTooLong:
            return "Execution session ID must be at most 255 UTF-8 bytes."
        case let .invalidSessionIDComponent(id):
            return "Execution session ID '\(id)' is not a safe single path component."
        case .emptyWorkingDirectory:
            return "Execution working directory must not be empty."
        case let .relativeWorkingDirectory(path):
            return "Execution working directory '\(path)' must be an absolute guest path."
        case .nulInWorkingDirectory:
            return "Execution working directory must not contain NUL."
        case .emptyExecutablePath:
            return "Execution executable path must not be empty."
        case .emptyCommand:
            return "Execution shell command must not be empty."
        case let .invalidEnvironmentName(name):
            return "Environment variable name '\(name)' is empty or contains '='."
        case let .nulInEnvironment(name):
            return "Environment variable '\(name)' must not contain NUL."
        }
    }
}

/// Explicit identity and process context for one guest execution. Unlike the
/// iSH implementation, this value is carried through the facade instead of
/// being recovered from a thread-local fs_context in host-command handlers.
public struct ExecutionContext: Hashable, Sendable {
    public var sessionID: String
    public var ownerID: String?
    public var workingDirectory: String
    public var environment: [String: String]

    public init(
        sessionID: String,
        ownerID: String? = nil,
        workingDirectory: String = "/root",
        environment: [String: String] = [:]
    ) {
        self.sessionID = sessionID
        self.ownerID = ownerID
        self.workingDirectory = workingDirectory
        self.environment = environment
    }

    public func validate() throws {
        guard !sessionID.isEmpty else { throw ExecutionRequestError.emptySessionID }
        guard sessionID.utf8.count <= 255 else { throw ExecutionRequestError.sessionIDTooLong }
        guard sessionID != ".", sessionID != "..", !sessionID.contains("/"), !sessionID.contains("\0") else {
            throw ExecutionRequestError.invalidSessionIDComponent(sessionID)
        }
        guard !workingDirectory.isEmpty else { throw ExecutionRequestError.emptyWorkingDirectory }
        guard workingDirectory.hasPrefix("/") else {
            throw ExecutionRequestError.relativeWorkingDirectory(workingDirectory)
        }
        guard !workingDirectory.contains("\0") else { throw ExecutionRequestError.nulInWorkingDirectory }
        for (name, value) in environment {
            guard !name.isEmpty, !name.contains("=") else {
                throw ExecutionRequestError.invalidEnvironmentName(name)
            }
            guard !name.contains("\0"), !value.contains("\0") else {
                throw ExecutionRequestError.nulInEnvironment(name)
            }
        }
    }
}

/// The argv contract accepted by the facade. `.shell` preserves the existing
/// shell_execute shape; `.argv` is the explicit form needed by host-command
/// and future programmatic callers. The coordinator passes argv as separate
/// array elements, so no shell quoting is invented at this layer.
public enum ExecutionCommand: Equatable, Sendable {
    case shell(String)
    case argv(executablePath: String, arguments: [String])

    public var argv: [String] {
        switch self {
        case let .shell(command):
            return ["/bin/sh", "-lc", command]
        case let .argv(executablePath, arguments):
            return [executablePath] + arguments
        }
    }

    public func validate() throws {
        switch self {
        case let .shell(command):
            guard !command.isEmpty else { throw ExecutionRequestError.emptyCommand }
        case let .argv(executablePath, _):
            guard !executablePath.isEmpty else { throw ExecutionRequestError.emptyExecutablePath }
        }
    }
}

/// Binary stdin for a programmatic execution. `.none` maps to the guest null
/// device; `.data` and `.stream` use the pipe stdio API and are never
/// transcoded through String.
public enum ExecutionStdin: Sendable {
    case none
    case data(Data)
    case stream(AsyncStream<Data>)
}

/// Opaque handle for a live execution. `compatibilityProcessID` is positive
/// while running and zero-like semantics are preserved by the legacy adapter,
/// but it is not a guest PID; SwiptermKit does not expose one through its
/// public process API. Cancellation must use session/owner filtering rather
/// than treating this number as a Linux pid.
public struct ExecutionHandle: Hashable, Sendable {
    public var id: UUID
    public var compatibilityProcessID: Int32

    public init(id: UUID, compatibilityProcessID: Int32) {
        self.id = id
        self.compatibilityProcessID = compatibilityProcessID
    }
}

/// Ordered execution events. stdout and stderr remain binary and separate.
/// Compatibility merged-line callbacks are generated by the legacy adapter,
/// not by this backend event vocabulary.
public enum ExecutionEvent: Sendable {
    case started(ExecutionHandle)
    case stdout(Data)
    case stderr(Data)
}

public typealias ExecutionEventSink = @Sendable (ExecutionEvent) -> Void

/// Why a run finished. `.stopped` means a stop request was observed before
/// process termination. `.abandonedAfterStop` means the facade stopped waiting
/// after the cancellation grace period; the guest process may still exist.
public enum ExecutionTermination: Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)
    case timedOut
    case stopped
    case abandonedAfterStop
}

/// Binary result of one run. `mergedOutput` is the byte stream in the order
/// the facade observed stdout/stderr chunks; it is a compatibility convenience
/// and is not a claim about guest temporal ordering across independent pipes.
public struct ExecutionResult: Sendable {
    public var termination: ExecutionTermination
    public var stdout: Data
    public var stderr: Data
    public var mergedOutput: Data
    public var stdoutBytesDropped: Int
    public var stderrBytesDropped: Int

    public init(
        termination: ExecutionTermination,
        stdout: Data,
        stderr: Data,
        mergedOutput: Data,
        stdoutBytesDropped: Int = 0,
        stderrBytesDropped: Int = 0
    ) {
        self.termination = termination
        self.stdout = stdout
        self.stderr = stderr
        self.mergedOutput = mergedOutput
        self.stdoutBytesDropped = stdoutBytesDropped
        self.stderrBytesDropped = stderrBytesDropped
    }

    public var exitCode: Int {
        switch termination {
        case let .exited(status):
            return Int(status)
        case let .signaled(signal):
            return 128 + Int(signal)
        case .timedOut, .stopped, .abandonedAfterStop:
            return -1
        }
    }

    public var mergedText: String {
        String(decoding: mergedOutput, as: UTF8.self)
    }
}

/// One execution request. `captureLimit` bounds each captured output buffer
/// independently and keeps the newest bytes; events always receive the full
/// chunk even when the retained result is capped. Leave it nil for unbounded
/// compatibility captures.
public struct ExecutionRequest: Sendable {
    public var context: ExecutionContext
    public var command: ExecutionCommand
    public var stdin: ExecutionStdin
    public var timeout: TimeInterval?
    public var captureLimit: Int?

    public init(
        context: ExecutionContext,
        command: ExecutionCommand,
        stdin: ExecutionStdin = .none,
        timeout: TimeInterval? = nil,
        captureLimit: Int? = nil
    ) {
        self.context = context
        self.command = command
        self.stdin = stdin
        self.timeout = timeout
        self.captureLimit = captureLimit
    }

    public func validate() throws {
        try context.validate()
        try command.validate()
    }
}

/// User-authored external folder mount. This mirrors the existing OpenMinis
/// value shape so MountedFoldersManager can be adapted without redesigning its
/// bookmark model in this package.
public struct ExternalMountSpec: Equatable, Sendable {
    public var linuxDir: String
    public var hostPath: String
    public var readOnly: Bool

    public init(linuxDir: String, hostPath: String, readOnly: Bool) {
        self.linuxDir = linuxDir
        self.hostPath = hostPath
        self.readOnly = readOnly
    }
}
