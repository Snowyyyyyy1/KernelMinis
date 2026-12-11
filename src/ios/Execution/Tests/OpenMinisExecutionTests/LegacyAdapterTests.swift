/**
 * [INPUT]: depends on XCTest and OpenMinisExecution public facade types
 * [OUTPUT]: unit tests for ISH compatibility output and callbacks
 * [POS]: test target for OpenMinis/Execution
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import XCTest
@testable import OpenMinisExecution


private final class ValueRecorder<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []

    func append(_ value: Value) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private actor FakeExecutionBackend: MinisExecutionBackend {
    var result: ExecutionResult
    var interruptCount = 0

    init(result: ExecutionResult) {
        self.result = result
    }

    func prepareSession(_ sessionID: String) async throws {}
    func removeSession(_ sessionID: String) async {}

    func run(_ request: ExecutionRequest, events: @escaping ExecutionEventSink) async throws -> ExecutionResult {
        events(.started(ExecutionHandle(id: UUID(), compatibilityProcessID: 1234)))
        if !result.stdout.isEmpty {
            events(.stdout(result.stdout))
        }
        if !result.stderr.isEmpty {
            events(.stderr(result.stderr))
        }
        return result
    }

    nonisolated func interrupt(sessionID: String?, ownerID: String?) -> Int {
        return 1
    }

    func hostURL(for linuxPath: String, sessionID: String?) async -> URL? { nil }
    func applyExternalMounts(_ mounts: [ExternalMountSpec]) async throws {}
}

final class LegacyAdapterTests: XCTestCase {
    func testMergedOutputAndNonzeroExitCompatibility() async throws {
        let result = ExecutionResult(
            termination: .exited(2),
            stdout: Data("out\n".utf8),
            stderr: Data("err\n".utf8),
            mergedOutput: Data("out\nerr\n".utf8)
        )
        let adapter = LegacyISHExecutionAdapter(backend: FakeExecutionBackend(result: result))
        let lines = ValueRecorder<String>()
        let pids = ValueRecorder<Int32>()
        let legacy = try await adapter.execute(
            sessionId: "sid",
            command: "false",
            timeout: 5,
            lineCallback: { lines.append($0) },
            pidCallback: { pids.append($0) }
        )
        XCTAssertEqual(lines.values, ["out", "err"])
        XCTAssertEqual(pids.values, [1234])
        XCTAssertEqual(legacy.exitCode, 2)
        XCTAssertEqual(legacy.output, "out\nerr\n\n(exit code: 2)")
    }

    func testEmptyOutputCompatibility() async throws {
        let result = ExecutionResult(termination: .exited(0), stdout: Data(), stderr: Data(), mergedOutput: Data())
        let adapter = LegacyISHExecutionAdapter(backend: FakeExecutionBackend(result: result))
        let legacy = try await adapter.execute(
            sessionId: "sid",
            command: "true",
            timeout: 5,
            lineCallback: { _ in },
            pidCallback: { _ in }
        )
        XCTAssertEqual(legacy.output, "(command completed with no output)")
        XCTAssertEqual(legacy.exitCode, 0)
    }

    func testTimeoutPreservesPartialOutputAndClearsPID() async throws {
        let result = ExecutionResult(
            termination: .timedOut,
            stdout: Data("partial\n".utf8),
            stderr: Data(),
            mergedOutput: Data("partial\n".utf8)
        )
        let adapter = LegacyISHExecutionAdapter(backend: FakeExecutionBackend(result: result), defaultTimeout: 7)
        let pids = ValueRecorder<Int32>()
        let legacy = try await adapter.execute(
            sessionId: "sid",
            command: "sleep 99",
            timeout: nil,
            lineCallback: { _ in },
            pidCallback: { pids.append($0) }
        )
        XCTAssertEqual(pids.values, [1234, 0])
        XCTAssertEqual(legacy.exitCode, -1)
        XCTAssertTrue(legacy.output.hasPrefix("partial\n"))
        XCTAssertTrue(legacy.output.contains("[Command timed out after 7s"))
        XCTAssertTrue(legacy.output.contains("partial output captured before the timeout"))
    }
}
