/**
 * [INPUT]: depends on Foundation/Darwin file descriptors and the transport-neutral primitives in Execution/OffloadBridge
 * [OUTPUT]: exports legacy fd invocation types, C ABI adapter, cancellation strategy, and LegacyFDOffloadAdapter
 * [POS]: compatibility adapter that lets existing synchronous argc/argv/fd offload implementations run behind Execution/OffloadBridge without editing their business logic
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import os

/// ABI-compatible shape of the existing Objective-C/C offload handlers:
/// `int handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd)`.
/// Arguments passed to the handler include argv[0], as in the legacy kernel path.
public typealias CLegacyOffloadHandler = @Sendable @convention(c) (
    Int32,
    UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?,
    Int32,
    Int32,
    Int32
) -> Int32

public typealias CLegacyOffloadAbortHandler = @Sendable @convention(c) (Int32) -> Bool

/// Invocation passed to Swift fd-based migration shims. The fds are owned by
/// the adapter; handlers must not close them. Paths must be interpreted using
/// `context`, not process cwd or thread-local state.
public struct LegacyFDInvocation: Sendable {
    public var commandName: String
    public var arguments: [String]
    public var stdinFD: Int32
    public var stdoutFD: Int32
    public var stderrFD: Int32
    public var context: OffloadExecutionContext
    public var cancellation: OffloadCancellationToken

    public init(
        commandName: String,
        arguments: [String],
        stdinFD: Int32,
        stdoutFD: Int32,
        stderrFD: Int32,
        context: OffloadExecutionContext,
        cancellation: OffloadCancellationToken
    ) {
        self.commandName = commandName
        self.arguments = arguments
        self.stdinFD = stdinFD
        self.stdoutFD = stdoutFD
        self.stderrFD = stderrFD
        self.context = context
        self.cancellation = cancellation
    }
}

public typealias SwiftLegacyFDHandler = @Sendable (LegacyFDInvocation) throws -> Int32

public enum LegacyFDCancellationStrategy: Equatable, Sendable {
    /// Only flip the cooperative token. Use for handlers that poll it.
    case cooperativeOnly
    /// Call the command's legacy abort hook, if one exists.
    case abortHandler
    /// Close the host side of stdin so a reader observes EOF/EPIPE.
    case closeStandardInput
    /// Preferred transitional behavior for commands such as ffmpeg/minis-hangtest.
    case abortHandlerAndCloseStandardInput
}

private enum LegacyFDImplementation: Sendable {
    case c(CLegacyOffloadHandler)
    case swift(SwiftLegacyFDHandler)
}

private enum LegacyFDError: LocalizedError {
    case pipeCreationFailed(Int32)
    case argumentAllocationFailed
    case incompletePipeSet
    case operationFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case let .pipeCreationFailed(errnoValue):
            return "pipe creation failed with errno \(errnoValue)"
        case .argumentAllocationFailed:
            return "failed to allocate argv memory"
        case .incompletePipeSet:
            return "pipe setup did not produce all required file descriptors"
        case let .operationFailed(operation, errnoValue):
            return "\(operation) failed with errno \(errnoValue)"
        }
    }
}

private struct PipePair {
    var readFD: Int32
    var writeFD: Int32
}

private struct LegacyPipeSet {
    var stdin: PipePair
    var stdout: PipePair
    var stderr: PipePair

}

private func makePipe() throws -> PipePair {
    var fds: [Int32] = [0, 0]
    guard pipe(&fds) == 0 else {
        throw LegacyFDError.pipeCreationFailed(errno)
    }
    return PipePair(readFD: fds[0], writeFD: fds[1])
}

private func makePipeSet() throws -> LegacyPipeSet {
    var stdinPipe: PipePair?
    var stdoutPipe: PipePair?
    var stderrPipe: PipePair?
    do {
        stdinPipe = try makePipe()
        stdoutPipe = try makePipe()
        stderrPipe = try makePipe()
        guard let stdinPipe, let stdoutPipe, let stderrPipe else {
            throw LegacyFDError.incompletePipeSet
        }
        return LegacyPipeSet(stdin: stdinPipe, stdout: stdoutPipe, stderr: stderrPipe)
    } catch {
        if let stdinPipe {
            closeSilently(stdinPipe.readFD)
            closeSilently(stdinPipe.writeFD)
        }
        if let stdoutPipe {
            closeSilently(stdoutPipe.readFD)
            closeSilently(stdoutPipe.writeFD)
        }
        if let stderrPipe {
            closeSilently(stderrPipe.readFD)
            closeSilently(stderrPipe.writeFD)
        }
        throw error
    }
}

private func closeSilently(_ fd: Int32) {
    _ = close(fd)
}

private func setNonBlocking(_ fd: Int32) throws {
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0 else {
        throw LegacyFDError.operationFailed("fcntl(F_GETFL)", errno)
    }
    guard fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
        throw LegacyFDError.operationFailed("fcntl(F_SETFL)", errno)
    }
}

/// Non-blocking fd reader used by the compatibility pumps. `close()` first
/// requests closure; an in-progress poll observes the request within 50 ms and
/// performs the actual close on the owner queue, avoiding fd-number reuse races.
private final class NonBlockingFDInputStream: OffloadBinaryInputStream, @unchecked Sendable {
    private struct State {
        var closeRequested = false
        var fdIsOpen = true
        var operationInProgress = false
    }

    private let fd: Int32
    private let queue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(fd: Int32, label: String) throws {
        self.fd = fd
        queue = DispatchQueue(label: label)
        try setNonBlocking(fd)
    }

    func read() async throws -> Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
            queue.async {
                let shouldRun = self.state.withLock { state -> Bool in
                    if state.closeRequested || !state.fdIsOpen {
                        return false
                    }
                    state.operationInProgress = true
                    return true
                }
                guard shouldRun else {
                    continuation.resume(returning: nil)
                    return
                }
                defer {
                    self.finishOperation()
                }
                do {
                    continuation.resume(returning: try self.readOneChunk())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func close() {
        let shouldCloseNow = state.withLock { state -> Bool in
            state.closeRequested = true
            return !state.operationInProgress && state.fdIsOpen
        }
        if shouldCloseNow {
            closeSilently(fd)
            state.withLock { $0.fdIsOpen = false }
        }
    }

    private func finishOperation() {
        let shouldCloseNow = state.withLock { state -> Bool in
            state.operationInProgress = false
            return state.closeRequested && state.fdIsOpen
        }
        if shouldCloseNow {
            closeSilently(fd)
            state.withLock { $0.fdIsOpen = false }
        }
    }

    private func readOneChunk() throws -> Data? {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            if state.withLock({ $0.closeRequested }) {
                return nil
            }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let result = poll(&descriptor, 1, 50)
            if result == 0 {
                continue
            }
            if result < 0 {
                if errno == EINTR { continue }
                throw LegacyFDError.operationFailed("poll(read)", errno)
            }
            if descriptor.revents & Int16(POLLIN) != 0 {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    return Data(bytes: buffer, count: count)
                }
                if count == 0 {
                    return nil
                }
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    continue
                }
                throw LegacyFDError.operationFailed("read", errno)
            }
            if descriptor.revents & Int16(POLLHUP | POLLERR) != 0 {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count > 0 {
                    return Data(bytes: buffer, count: count)
                }
                return nil
            }
        }
    }
}

/// Non-blocking fd writer used by the stdin compatibility pump.
private final class NonBlockingFDOutputStream: OffloadBinaryOutputStream, @unchecked Sendable {
    private struct State {
        var closeRequested = false
        var fdIsOpen = true
        var operationInProgress = false
    }

    private let fd: Int32
    private let queue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(fd: Int32, label: String) throws {
        self.fd = fd
        queue = DispatchQueue(label: label)
        try setNonBlocking(fd)
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async {
                let shouldRun = self.state.withLock { state -> Bool in
                    if state.closeRequested || !state.fdIsOpen {
                        return false
                    }
                    state.operationInProgress = true
                    return true
                }
                guard shouldRun else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                defer {
                    self.finishOperation()
                }
                do {
                    try self.writeAll(data)
                    continuation.resume(returning: ())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func close() {
        let shouldCloseNow = state.withLock { state -> Bool in
            state.closeRequested = true
            return !state.operationInProgress && state.fdIsOpen
        }
        if shouldCloseNow {
            closeSilently(fd)
            state.withLock { $0.fdIsOpen = false }
        }
    }

    private func finishOperation() {
        let shouldCloseNow = state.withLock { state -> Bool in
            state.operationInProgress = false
            return state.closeRequested && state.fdIsOpen
        }
        if shouldCloseNow {
            closeSilently(fd)
            state.withLock { $0.fdIsOpen = false }
        }
    }

    private func writeAll(_ data: Data) throws {
        if data.isEmpty { return }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < data.count {
                if state.withLock({ $0.closeRequested }) {
                    throw CancellationError()
                }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT | POLLHUP | POLLERR), revents: 0)
                let result = poll(&descriptor, 1, 50)
                if result == 0 {
                    continue
                }
                if result < 0 {
                    if errno == EINTR { continue }
                    throw LegacyFDError.operationFailed("poll(write)", errno)
                }
                if descriptor.revents & Int16(POLLHUP | POLLERR) != 0 {
                    throw CancellationError()
                }
                if descriptor.revents & Int16(POLLOUT) == 0 {
                    continue
                }
                guard let baseAddress = bytes.baseAddress else {
                    throw LegacyFDError.operationFailed("write", EFAULT)
                }
                let written = Darwin.write(fd, baseAddress.advanced(by: offset), data.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR {
                    continue
                }
                if errno == EPIPE {
                    throw CancellationError()
                }
                throw LegacyFDError.operationFailed("write", errno)
            }
        }
    }
}

/// Adapter for the 29 legacy synchronous fd handlers. It creates three pipe
/// pairs, pumps bytes without text transcoding, invokes the handler off the
/// caller's executor, then closes handler-owned ends so stdout/stderr drain to
/// EOF before the status is returned.
public final class LegacyFDOffloadAdapter: OffloadCommandHandler, @unchecked Sendable {
    private let implementation: LegacyFDImplementation
    private let abortHandler: CLegacyOffloadAbortHandler?
    private let cancellationStrategy: LegacyFDCancellationStrategy

    public init(
        cHandler: CLegacyOffloadHandler,
        abortHandler: CLegacyOffloadAbortHandler? = nil,
        cancellationStrategy: LegacyFDCancellationStrategy = .abortHandlerAndCloseStandardInput
    ) {
        implementation = .c(cHandler)
        self.abortHandler = abortHandler
        self.cancellationStrategy = cancellationStrategy
    }

    public init(
        swiftHandler: @escaping SwiftLegacyFDHandler,
        abortHandler: CLegacyOffloadAbortHandler? = nil,
        cancellationStrategy: LegacyFDCancellationStrategy = .closeStandardInput
    ) {
        implementation = .swift(swiftHandler)
        self.abortHandler = abortHandler
        self.cancellationStrategy = cancellationStrategy
    }

    public func handle(_ invocation: OffloadInvocation) async throws -> Int32 {
        let pipes = try makePipeSet()

        var handlerFDsOpen = true
        func closeHandlerFDs() {
            guard handlerFDsOpen else { return }
            handlerFDsOpen = false
            closeSilently(pipes.stdin.readFD)
            closeSilently(pipes.stdout.writeFD)
            closeSilently(pipes.stderr.writeFD)
        }

        var stdinWriterStorage: NonBlockingFDOutputStream?
        var stdoutReaderStorage: NonBlockingFDInputStream?
        var stderrReaderStorage: NonBlockingFDInputStream?
        do {
            stdinWriterStorage = try NonBlockingFDOutputStream(
                fd: pipes.stdin.writeFD,
                label: "OpenMinis.OffloadBridge.LegacyStdin.\(invocation.context.invocationID.uuidString)"
            )
            stdoutReaderStorage = try NonBlockingFDInputStream(
                fd: pipes.stdout.readFD,
                label: "OpenMinis.OffloadBridge.LegacyStdout.\(invocation.context.invocationID.uuidString)"
            )
            stderrReaderStorage = try NonBlockingFDInputStream(
                fd: pipes.stderr.readFD,
                label: "OpenMinis.OffloadBridge.LegacyStderr.\(invocation.context.invocationID.uuidString)"
            )
        } catch {
            if let stdinWriterStorage {
                stdinWriterStorage.close()
            } else {
                closeSilently(pipes.stdin.writeFD)
            }
            if let stdoutReaderStorage {
                stdoutReaderStorage.close()
            } else {
                closeSilently(pipes.stdout.readFD)
            }
            if let stderrReaderStorage {
                stderrReaderStorage.close()
            } else {
                closeSilently(pipes.stderr.readFD)
            }
            closeHandlerFDs()
            throw error
        }
        guard let stdinWriter = stdinWriterStorage,
              let stdoutReader = stdoutReaderStorage,
              let stderrReader = stderrReaderStorage
        else {
            closeHandlerFDs()
            throw OffloadBridgeError.transport("failed to initialize legacy fd streams")
        }

        var stdinPumpStorage: Task<Void, Never>?
        do {

            let stdinPump = Task {
                defer { stdinWriter.close() }
                _ = try? await OffloadStreamCopy.copy(
                    from: invocation.standardInput,
                    to: stdinWriter,
                    closeInput: false
                )
            }
            stdinPumpStorage = stdinPump
            let stdoutPump = Task {
                defer { stdoutReader.close() }
                try await OffloadStreamCopy.copy(
                    from: stdoutReader,
                    to: invocation.standardOutput,
                    closeInput: false
                )
            }
            let stderrPump = Task {
                defer { stderrReader.close() }
                try await OffloadStreamCopy.copy(
                    from: stderrReader,
                    to: invocation.standardError,
                    closeInput: false
                )
            }

            let cancellationObserver = invocation.cancellation.onCancel { _ in
                if self.cancellationStrategy == .abortHandler || self.cancellationStrategy == .abortHandlerAndCloseStandardInput {
                    if let abortHandler = self.abortHandler {
                        DispatchQueue.global(qos: .userInitiated).async {
                            // SwiptermKit's public abort callback intentionally drops the
                            // guest signal number. Use SIGTERM as an honest cooperative
                            // compatibility value rather than fabricating the original signal.
                            _ = abortHandler(SIGTERM)
                        }
                    }
                }
                if self.cancellationStrategy == .closeStandardInput || self.cancellationStrategy == .abortHandlerAndCloseStandardInput {
                    stdinWriter.close()
                }
            }
            defer {
                invocation.cancellation.removeObserver(cancellationObserver)
            }

            let status = try await invokeHandler(invocation: invocation, pipeFDs: (pipes.stdin, pipes.stdout, pipes.stderr))
            closeHandlerFDs()
            stdinWriter.close()
            stdinPump.cancel()

            try await stdoutPump.value
            try await stderrPump.value
            return status
        } catch {
            closeHandlerFDs()
            stdinWriter.close()
            stdinPumpStorage?.cancel()
            throw error
        }
    }

    private func invokeHandler(
        invocation: OffloadInvocation,
        pipeFDs: (stdin: PipePair, stdout: PipePair, stderr: PipePair)
    ) async throws -> Int32 {
        switch implementation {
        case let .c(handler):
            let arguments = [invocation.commandName] + invocation.arguments
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let status = try withCArgVector(arguments) { argc, argv in
                            handler(
                                argc,
                                argv,
                                pipeFDs.stdin.readFD,
                                pipeFDs.stdout.writeFD,
                                pipeFDs.stderr.writeFD
                            )
                        }
                        continuation.resume(returning: status)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        case let .swift(handler):
            let fdInvocation = LegacyFDInvocation(
                commandName: invocation.commandName,
                arguments: invocation.arguments,
                stdinFD: pipeFDs.stdin.readFD,
                stdoutFD: pipeFDs.stdout.writeFD,
                stderrFD: pipeFDs.stderr.writeFD,
                context: invocation.context,
                cancellation: invocation.cancellation
            )
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try handler(fdInvocation)
                    })
                }
            }
        }
    }
}

private func withCArgVector<Result>(
    _ arguments: [String],
    _ body: (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) throws -> Result
) throws -> Result {
    var allocated: [UnsafeMutablePointer<CChar>] = []
    allocated.reserveCapacity(arguments.count)
    defer {
        for pointer in allocated {
            free(pointer)
        }
    }
    for argument in arguments {
        guard let pointer = strdup(argument) else {
            throw LegacyFDError.argumentAllocationFailed
        }
        allocated.append(pointer)
    }
    var pointers: [UnsafeMutablePointer<CChar>?] = allocated.map { Optional($0) } + [nil]
    return try pointers.withUnsafeMutableBufferPointer { buffer in
        try body(Int32(arguments.count), buffer.baseAddress)
    }
}
