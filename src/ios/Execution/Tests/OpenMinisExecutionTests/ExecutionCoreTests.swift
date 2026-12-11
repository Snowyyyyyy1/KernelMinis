/**
 * [INPUT]: depends on XCTest and OpenMinisExecution internals
 * [OUTPUT]: unit tests for execution model validation, layout resolution, capture, line splitting, and cancellation filtering
 * [POS]: test target for OpenMinis/Execution
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import XCTest
@testable import OpenMinisExecution

final class ExecutionCoreTests: XCTestCase {
    func testContextValidationAcceptsExplicitShape() throws {
        let context = ExecutionContext(
            sessionID: "session.with_punctuation-and space",
            ownerID: "owner",
            workingDirectory: "/var/minis/workspace",
            environment: ["A": "1", "EMPTY": ""]
        )
        XCTAssertNoThrow(try context.validate())
    }

    func testContextValidationRejectsUnsafeSessionAndRelativeCwd() {
        for sessionID in ["", ".", "..", "a/b", "bad\0sid"] {
            XCTAssertThrowsError(try ExecutionContext(sessionID: sessionID).validate(), sessionID)
        }
        XCTAssertThrowsError(try ExecutionContext(sessionID: "s", workingDirectory: "relative").validate())
    }

    func testCommandArgvShape() {
        XCTAssertEqual(ExecutionCommand.shell("echo hi").argv, ["/bin/sh", "-lc", "echo hi"])
        XCTAssertEqual(
            ExecutionCommand.argv(executablePath: "/bin/cat", arguments: ["a", "b c"]).argv,
            ["/bin/cat", "a", "b c"]
        )
    }

    func testLayoutResolvesGlobalSessionAndExternalPaths() throws {
        let root = URL(fileURLWithPath: "/tmp/minis-layout", isDirectory: true)
        let layout = MinisExecutionLayout(
            sessionsHostRoot: root.appendingPathComponent("sessions", isDirectory: true),
            memoryHostRoot: root.appendingPathComponent("memory", isDirectory: true),
            skillsHostRoot: root.appendingPathComponent("skills", isDirectory: true),
            sharedHostRoot: root.appendingPathComponent("shared", isDirectory: true),
            mcpServersHostRoot: root.appendingPathComponent("mcp", isDirectory: true)
        )
        let workspace = layout.hostURL(
            forGuestPath: "/var/minis/workspace/sub/file.txt",
            sessionID: "sid"
        )
        XCTAssertEqual(workspace?.path, "/tmp/minis-layout/sessions/sid/workspace/sub/file.txt")
        XCTAssertNil(layout.hostURL(forGuestPath: "/var/minis/workspace/file", sessionID: nil))
        XCTAssertEqual(
            layout.hostURL(forGuestPath: "/var/minis/memory/x", sessionID: nil)?.path,
            "/tmp/minis-layout/memory/x"
        )
        XCTAssertNil(layout.hostURL(forGuestPath: "/var/minis/workspaceevil/x", sessionID: "sid"))
        let external = ExternalMountSpec(linuxDir: "/var/minis/mounts/docs", hostPath: "/tmp/docs", readOnly: true)
        XCTAssertEqual(
            layout.hostURL(forGuestPath: "/var/minis/mounts/docs/a.txt", sessionID: nil, externalMounts: [external])?.path,
            "/tmp/docs/a.txt"
        )
    }

    func testCappedDataKeepsTailAndCountsDroppedBytes() {
        var capture = CappedData()
        capture.append(Data("abcdef".utf8), limit: 4)
        capture.append(Data("gh".utf8), limit: 4)
        XCTAssertEqual(capture.data, Data("efgh".utf8))
        XCTAssertEqual(capture.droppedBytes, 4)
    }

    func testLineSplitterHandlesUTF8AcrossChunksAndCRLF() {
        var splitter = UTF8LineSplitter()
        XCTAssertEqual(splitter.append(Data("hello\r\n雪".utf8)), ["hello"])
        XCTAssertEqual(splitter.append(Data("片\nrest".utf8)), ["雪片"])
        XCTAssertEqual(splitter.finish(), ["rest"])
    }

    func testCancellationRegistryOwnerSelection() {
        let registry = ExecutionCancellationRegistry()
        let idA = UUID()
        let idB = UUID()
        registry.add(ExecutionCancellationRegistry.Entry(
            id: idA,
            sessionID: "workspace",
            ownerID: "owner-a",
            markStopRequested: {},
            signalTermination: {},
            abandonAfterGrace: {}
        ))
        registry.add(ExecutionCancellationRegistry.Entry(
            id: idB,
            sessionID: "workspace",
            ownerID: "owner-b",
            markStopRequested: {},
            signalTermination: {},
            abandonAfterGrace: {}
        ))
        XCTAssertEqual(registry.matching(sessionID: "workspace", ownerID: "owner-a").map(\.id), [idA])
        XCTAssertEqual(registry.matching(sessionID: "workspace", ownerID: nil).count, 2)
        XCTAssertEqual(registry.matching(sessionID: nil, ownerID: "owner-b").map(\.id), [idB])
    }
}
