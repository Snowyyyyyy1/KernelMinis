/**
 * [INPUT]: depends on ExecutionContext, BinaryIO, and Cancellation primitives in Execution/OffloadBridge
 * [OUTPUT]: exports terminal metadata/control, OffloadInvocation, OffloadTermination, OffloadResult, and OffloadCommandHandler
 * [POS]: transport-neutral invocation vocabulary for Execution/OffloadBridge; Swipterm and legacy adapters convert to and from this model
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

public struct OffloadTerminalSize: Equatable, Sendable {
    public var columns: UInt16
    public var rows: UInt16

    public init(columns: UInt16, rows: UInt16) {
        self.columns = columns
        self.rows = rows
    }
}

/// Optional terminal surface exposed by Swipterm host-command invocations.
/// Most OpenMinis offloads are non-interactive, but preserving this seam keeps
/// raw tty and resize support available to future interactive commands.
public protocol OffloadTerminalControl: Sendable {
    func enableRawMode() async throws -> OffloadTerminalSize?
    var resizes: AsyncStream<OffloadTerminalSize> { get }
}

/// One transport-neutral command invocation. `arguments` excludes argv[0],
/// matching SwiptermKit's `HostCommandInvocation.arguments`; legacy adapters
/// prepend the command name when constructing a C argv array.
public struct OffloadInvocation: Sendable {
    public var commandName: String
    public var arguments: [String]
    public var context: OffloadExecutionContext
    public var standardInput: any OffloadBinaryInputStream
    public var standardOutput: any OffloadBinaryOutputStream
    public var standardError: any OffloadBinaryOutputStream
    public var cancellation: OffloadCancellationToken
    public var terminal: (any OffloadTerminalControl)?

    public init(
        commandName: String,
        arguments: [String],
        context: OffloadExecutionContext,
        standardInput: any OffloadBinaryInputStream,
        standardOutput: any OffloadBinaryOutputStream,
        standardError: any OffloadBinaryOutputStream,
        cancellation: OffloadCancellationToken,
        terminal: (any OffloadTerminalControl)? = nil
    ) {
        self.commandName = commandName
        self.arguments = arguments
        self.context = context
        self.standardInput = standardInput
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.cancellation = cancellation
        self.terminal = terminal
    }
}

public enum OffloadTermination: Equatable, Sendable {
    case completed
    case timedOut
    case cancelled(OffloadCancellationReason)
    case abandoned(OffloadCancellationReason)
}

/// Infrastructure result around the command exit status. Stdout/stderr bytes
/// are intentionally not collected here; they flow through the binary streams.
public struct OffloadResult: Equatable, Sendable {
    public var exitStatus: Int32
    public var termination: OffloadTermination
    public var duration: TimeInterval
    public var diagnostic: String?

    public init(
        exitStatus: Int32,
        termination: OffloadTermination,
        duration: TimeInterval,
        diagnostic: String? = nil
    ) {
        self.exitStatus = exitStatus
        self.termination = termination
        self.duration = duration
        self.diagnostic = diagnostic
    }
}

public protocol OffloadCommandHandler: Sendable {
    func handle(_ invocation: OffloadInvocation) async throws -> Int32
}

/// Convenience closure-backed handler for migrated Swift-native commands and tests.
public struct ClosureOffloadHandler: OffloadCommandHandler {
    private let closure: @Sendable (OffloadInvocation) async throws -> Int32

    public init(_ closure: @escaping @Sendable (OffloadInvocation) async throws -> Int32) {
        self.closure = closure
    }

    public func handle(_ invocation: OffloadInvocation) async throws -> Int32 {
        try await closure(invocation)
    }
}
