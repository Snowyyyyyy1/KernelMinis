/**
 * [INPUT]: depends on OpenMinisOffloadBridge, SwiptermKit availability, Foundation, and Darwin file descriptors
 * [OUTPUT]: executable validation checks for catalog integrity, path translation, routing, binary streams, legacy fd adaptation, stdin detachment, cancellation, timeout, and ABI compile shape
 * [POS]: standalone validation entry point for Execution/OffloadBridge; it is not part of production app integration
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import os
import OffloadBridge
import SwiptermKit

struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(message)
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) throws {
    if actual != expected {
        throw TestFailure("\(message): expected \(expected), got \(actual)")
    }
}

func makeContext(
    timeout: TimeInterval? = nil,
    grace: TimeInterval = 0.02
) -> OffloadExecutionContext {
    let mounts = GuestMountTable(mounts: [
        GuestMount(guestPrefix: "/var/minis/workspace", backing: .hostDirectory(path: "/host/sessions/s1/workspace", readOnly: false)),
        GuestMount(guestPrefix: "/", backing: .guestImage),
    ])
    return OffloadExecutionContext(
        sessionID: "s1",
        ownerID: "owner1",
        workingDirectory: "/var/minis/workspace",
        environment: ["MINIS_SESSION_ID": "s1"],
        mountTable: mounts,
        timeout: timeout,
        cancellationGrace: grace
    )
}

func makeInvocation(
    command: String,
    input: Data = Data(),
    stdout: MemoryOffloadOutputStream,
    stderr: MemoryOffloadOutputStream,
    timeout: TimeInterval? = nil,
    grace: TimeInterval = 0.02
) -> OffloadInvocation {
    OffloadInvocation(
        commandName: command,
        arguments: [],
        context: makeContext(timeout: timeout, grace: grace),
        standardInput: MemoryOffloadInputStream(input),
        standardOutput: stdout,
        standardError: stderr,
        cancellation: OffloadCancellationToken()
    )
}

func validationAbortHandler(_ sig: Int32) -> Bool {
    true
}

func writeAllFD(_ fd: Int32, _ data: Data) throws {
    try data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < data.count {
            let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), data.count - offset)
            if written > 0 {
                offset += written
            } else if written < 0, errno == EINTR {
                continue
            } else {
                throw TestFailure("write fd \(fd) failed with errno \(errno)")
            }
        }
    }
}

final class HangingInputStream: OffloadBinaryInputStream, @unchecked Sendable {
    private struct State {
        var cancelled = false
        var continuation: CheckedContinuation<Data?, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func read() async throws -> Data? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let alreadyCancelled = state.withLock { state in
                    if state.cancelled {
                        return true
                    }
                    state.continuation = continuation
                    return false
                }
                if alreadyCancelled {
                    continuation.resume(returning: nil)
                }
            }
        } onCancel: {
            let continuation = state.withLock { state in
                state.cancelled = true
                let continuation = state.continuation
                state.continuation = nil
                return continuation
            }
            continuation?.resume(returning: nil)
        }
    }

    func close() {}
}

var checks: [String] = []

// Catalog and path translation.
try expect(OffloadCommandCatalog.validate(), "catalog must contain 29 unique command descriptors")
try expectEqual(OffloadCommandCatalog.all.count, 29, "catalog command count")
try expectEqual(Set(OffloadCommandCatalog.all.map(\.name)).count, 29, "catalog unique names")
let resolved = try makeContext().resolveGuestPath("sub/../binary.bin")
guard case let .hostPath(path: hostPath, readOnly: isReadOnly) = resolved else {
    throw TestFailure("workspace path did not resolve to host backing")
}
try expectEqual(hostPath, "/host/sessions/s1/workspace/binary.bin", "host path translation")
try expectEqual(isReadOnly, false, "host backing readOnly flag")
guard case .guestImagePath = try makeContext().resolveGuestPath("/etc/passwd") else {
    throw TestFailure("guest image path did not resolve to guest backing")
}
checks.append("catalog/path")

// Direct binary-safe handler routing and error/status propagation.
do {
    let bridge = OffloadCommandBridge()
    let payload = Data([0, 1, 2, 127, 128, 255, 10, 0])
    let stderrPayload = Data([83, 84, 68, 69, 82, 82, 0, 255])
    let descriptor = OffloadCommandCatalog.byName["apple-device"]!
    try await bridge.register(descriptor: descriptor, handler: ClosureOffloadHandler { invocation in
        var collected = Data()
        while let chunk = try await invocation.standardInput.read() {
            collected.append(chunk)
        }
        try await invocation.standardOutput.write(collected)
        try await invocation.standardError.write(stderrPayload)
        return 73
    })
    let stdout = MemoryOffloadOutputStream()
    let stderr = MemoryOffloadOutputStream()
    let result = await bridge.handle(makeInvocation(
        command: "apple-device",
        input: payload,
        stdout: stdout,
        stderr: stderr
    ))
    try expectEqual(result.exitStatus, 73, "direct handler status")
    try expectEqual(result.termination, .completed, "direct handler termination")
    try expectEqual(stdout.data, payload, "binary stdout roundtrip")
    try expectEqual(stderr.data, stderrPayload, "binary stderr independence")
    do {
        try await bridge.register(descriptor: descriptor, handler: ClosureOffloadHandler { _ in 0 })
        throw TestFailure("duplicate registration was not rejected")
    } catch OffloadBridgeError.duplicateCommand {
        // expected
    }
    let missingOut = MemoryOffloadOutputStream()
    let missingErr = MemoryOffloadOutputStream()
    let missing = await bridge.handle(makeInvocation(command: "not-a-command", stdout: missingOut, stderr: missingErr))
    try expectEqual(missing.exitStatus, 127, "unknown command status")
    try expect(String(data: missingErr.data, encoding: .utf8)?.contains("command not registered") == true, "unknown command stderr")
    checks.append("routing/binary/error")
}

// Legacy fd adapter binary roundtrip.
do {
    let bridge = OffloadCommandBridge()
    let adapter = LegacyFDOffloadAdapter(swiftHandler: { fdInvocation in
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(fdInvocation.stdinFD, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw TestFailure("legacy stdin read failed with errno \(errno)")
            }
            try writeAllFD(fdInvocation.stdoutFD, Data(bytes: buffer, count: count))
        }
        try writeAllFD(fdInvocation.stderrFD, Data([0, 255, 10]))
        return 74
    })
    try await bridge.register(descriptor: OffloadCommandCatalog.byName["apple-clipboard"]!, handler: adapter)
    let input = Data((0..<1_048_589).map { UInt8(truncatingIfNeeded: ($0 * 31 + 17) % 251) } + [0, 255, 128])
    let stdout = MemoryOffloadOutputStream()
    let stderr = MemoryOffloadOutputStream()
    let result = await bridge.handle(makeInvocation(command: "apple-clipboard", input: input, stdout: stdout, stderr: stderr))
    try expectEqual(result.exitStatus, 74, "legacy fd status")
    try expectEqual(stdout.data, input, "legacy fd binary stdout roundtrip")
    try expectEqual(stderr.data, Data([0, 255, 10]), "legacy fd stderr bytes")
    checks.append("legacy-fd")
}


// A legacy handler that exits without consuming stdin must not wait forever
// for an upstream producer that never reaches EOF.
do {
    let bridge = OffloadCommandBridge()
    let adapter = LegacyFDOffloadAdapter(swiftHandler: { fdInvocation in
        try writeAllFD(fdInvocation.stdoutFD, Data([65]))
        return 31
    })
    try await bridge.register(descriptor: OffloadCommandCatalog.byName["apple-device"]!, handler: adapter)
    let stdout = MemoryOffloadOutputStream()
    let stderr = MemoryOffloadOutputStream()
    let invocation = OffloadInvocation(
        commandName: "apple-device",
        arguments: [],
        context: makeContext(grace: 0.02),
        standardInput: HangingInputStream(),
        standardOutput: stdout,
        standardError: stderr,
        cancellation: OffloadCancellationToken()
    )
    let result = await bridge.handle(invocation)
    try expectEqual(result.exitStatus, 31, "early-exit legacy status")
    try expectEqual(stdout.data, Data([65]), "early-exit legacy stdout")
    checks.append("legacy-stdin-detach")
}

// Cancellation through the explicit facade-facing control.
do {
    let bridge = OffloadCommandBridge()
    try await bridge.register(descriptor: OffloadCommandCatalog.byName["apple-device"]!, handler: ClosureOffloadHandler { invocation in
        _ = await invocation.cancellation.wait()
        return 0
    })
    let stdout = MemoryOffloadOutputStream()
    let stderr = MemoryOffloadOutputStream()
    let invocation = makeInvocation(command: "apple-device", stdout: stdout, stderr: stderr, grace: 0.05)
    async let resultTask = bridge.handle(invocation)
    try await Task.sleep(nanoseconds: 20_000_000)
    let matched = await bridge.cancelInvocation(invocation.context.invocationID, reason: .facadeStop)
    try expect(matched, "cancelInvocation did not match inflight invocation")
    let result = await resultTask
    try expectEqual(result.exitStatus, 130, "cancellation status")
    guard case .cancelled(.facadeStop) = result.termination else {
        throw TestFailure("expected cancellation termination, got \(result.termination)")
    }

    let scopedOut = MemoryOffloadOutputStream()
    let scopedErr = MemoryOffloadOutputStream()
    let scopedInvocation = makeInvocation(command: "apple-device", stdout: scopedOut, stderr: scopedErr, grace: 0.05)
    async let scopedResultTask = bridge.handle(scopedInvocation)
    try await Task.sleep(nanoseconds: 20_000_000)
    let scopedMatches = await bridge.cancelMatching(sessionID: "s1", ownerID: "owner1", reason: .sessionEnded)
    try expectEqual(scopedMatches, 1, "scoped cancellation match count")
    let scopedResult = await scopedResultTask
    try expectEqual(scopedResult.exitStatus, 130, "scoped cancellation status")
    guard case .cancelled(.sessionEnded) = scopedResult.termination else {
        throw TestFailure("expected scoped cancellation termination, got \(scopedResult.termination)")
    }
    checks.append("cancellation")
}

// Timeout abandonment returns without waiting for an uncooperative handler.
do {
    let bridge = OffloadCommandBridge()
    try await bridge.register(descriptor: OffloadCommandCatalog.byName["minis-hangtest"]!, handler: ClosureOffloadHandler { _ in
        let end = Date().addingTimeInterval(1.0)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return 0
    })
    let stdout = MemoryOffloadOutputStream()
    let stderr = MemoryOffloadOutputStream()
    let start = Date()
    let result = await bridge.handle(makeInvocation(
        command: "minis-hangtest",
        stdout: stdout,
        stderr: stderr,
        timeout: 0.03,
        grace: 0.02
    ))
    let elapsed = Date().timeIntervalSince(start)
    try expectEqual(result.exitStatus, 124, "timeout status")
    guard case .abandoned(.timeout) = result.termination else {
        throw TestFailure("expected abandoned timeout termination, got \(result.termination)")
    }
    try expect(elapsed < 0.5, "timeout abandonment waited too long: \(elapsed)")
    checks.append("timeout")
}

// The Swipterm adapter must type-check when SwiptermKit is present.
_ = SwiptermOffloadRegistrar.self
let typedAbortHook: CLegacyOffloadAbortHandler = validationAbortHandler
_ = typedAbortHook
try expectEqual(SwiptermOffloadIntegration.requiredPATHPrefix.hasPrefix("/run/host-bin:"), true, "host command PATH prefix")
checks.append("swipterm-adapter-compile")

print("PASS: \(checks.joined(separator: ", "))")
