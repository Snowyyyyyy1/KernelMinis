/**
 * [INPUT]: depends on XCTest and OpenMinisExecution offload registration, mount-resolution, and installer types
 * [OUTPUT]: unit tests for specialized adapter policy, fail-closed host path resolution, and installer dispatch
 * [POS]: test target for src/ios/Execution
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import XCTest
@testable import OpenMinisExecution

final class SpecializedOffloadBindingTests: XCTestCase {
    func testSpecializedPolicyCoversRequiredCommandsAndLeavesDirectCommandsRaw() {
        for name in ["apple-clipboard", "apple-vision", "apple-player"] {
            XCTAssertEqual(
                SpecializedOffloadBindingPolicy.requiredAdapterKind(forCommandName: name),
                .lowMediumPathMigration,
                name
            )
        }
        for name in ["apple-photos", "apple-speech", "minis-sessions-cli", "minis-scheduled", "minis-config"] {
            XCTAssertEqual(
                SpecializedOffloadBindingPolicy.requiredAdapterKind(forCommandName: name),
                .highRiskMigration,
                name
            )
        }
        for name in ["ffmpeg", "minis-model-use", "minis-browser-use"] {
            XCTAssertEqual(
                SpecializedOffloadBindingPolicy.requiredAdapterKind(forCommandName: name),
                .criticalMigration,
                name
            )
        }
        for name in ["apple-bluetooth", "minis-debug", "minis-hangtest", "apple-calendar", "apple-healthkit", "apple-nfc"] {
            XCTAssertEqual(
                SpecializedOffloadBindingPolicy.requiredAdapterKind(forCommandName: name),
                .rawLegacy,
                name
            )
        }

        let specializedNames = SpecializedOffloadBindingPolicy.lowMediumPathCommandNames
            .union(SpecializedOffloadBindingPolicy.highRiskCommandNames)
            .union(SpecializedOffloadBindingPolicy.criticalCommandNames)
        XCTAssertEqual(specializedNames.count, 11)
        for name in specializedNames {
            XCTAssertNotNil(OffloadCommandCatalog.byName[name], name)
        }
    }

    func testMisboundAuditRejectsRawCriticalRegistration() throws {
        let descriptor = try XCTUnwrap(OffloadCommandCatalog.byName["ffmpeg"])
        let rawRegistration = LegacyOffloadRegistration(
            descriptor: descriptor,
            handler: ClosureOffloadHandler { _ in 0 },
            adapterKind: .rawLegacy
        )
        XCTAssertEqual(
            SpecializedOffloadBindingPolicy.misboundCommandNames(registrations: [rawRegistration]),
            ["ffmpeg"]
        )

        let specializedRegistration = LegacyOffloadRegistration(
            descriptor: descriptor,
            handler: ClosureOffloadHandler { _ in 0 },
            adapterKind: .criticalMigration
        )
        XCTAssertEqual(
            SpecializedOffloadBindingPolicy.misboundCommandNames(registrations: [specializedRegistration]),
            []
        )
    }

    func testHostPathResolverPreservesInputRejectsReadOnlyOutputAndFailsGuestImageClosed() {
        let table = GuestMountTable(mounts: [
            GuestMount(guestPrefix: "/", backing: .guestImage),
            GuestMount(guestPrefix: "/var/minis/workspace", backing: .hostDirectory(path: "/tmp/work24-host/workspace", readOnly: false)),
            GuestMount(guestPrefix: "/var/minis/mounts/docs", backing: .hostDirectory(path: "/tmp/work24-docs", readOnly: true)),
        ])
        let context = OffloadExecutionContext(
            sessionID: nil,
            workingDirectory: "/var/minis/workspace",
            mountTable: table
        )
        let resolver = SpecializedOffloadHostPathResolver.resolver(for: context)

        XCTAssertEqual(resolver("/var/minis/workspace/input.txt", false), "/tmp/work24-host/workspace/input.txt")
        XCTAssertEqual(resolver("/var/minis/workspace/output.txt", true), "/tmp/work24-host/workspace/output.txt")
        XCTAssertEqual(resolver("/var/minis/mounts/docs/input.txt", false), "/tmp/work24-docs/input.txt")
        XCTAssertNil(resolver("/var/minis/mounts/docs/output.txt", true))
        XCTAssertNil(resolver("/etc/passwd", false))
        XCTAssertNil(resolver("/etc/passwd", true))
        XCTAssertNil(resolver("relative.txt", false))
    }

    func testInstallerUsesSuppliedSpecializedHandlerAndReportsAdapterKind() async throws {
        let layout = MinisExecutionLayout(
            sessionsHostRoot: URL(fileURLWithPath: "/tmp/work24-sessions", isDirectory: true),
            memoryHostRoot: URL(fileURLWithPath: "/tmp/work24-memory", isDirectory: true),
            skillsHostRoot: URL(fileURLWithPath: "/tmp/work24-skills", isDirectory: true),
            sharedHostRoot: URL(fileURLWithPath: "/tmp/work24-shared", isDirectory: true),
            mcpServersHostRoot: URL(fileURLWithPath: "/tmp/work24-mcp", isDirectory: true)
        )
        let coordinator = SwiptermExecutionCoordinator(configuration: .init(
            rootImage: URL(fileURLWithPath: "/tmp/work24-root.img"),
            layout: layout
        ))
        let descriptor = try XCTUnwrap(OffloadCommandCatalog.byName["ffmpeg"])
        let specializedHandler = ClosureOffloadHandler { invocation in
            try await invocation.standardOutput.writeUTF8("specialized-handler")
            return 42
        }
        let registration = LegacyOffloadRegistration(
            descriptor: descriptor,
            handler: specializedHandler,
            adapterKind: .criticalMigration
        )

        let report = try await coordinator.installLegacyOffloads(
            registrations: [registration],
            requireCompleteCatalog: false
        )
        XCTAssertEqual(report.registeredCommandNames, ["ffmpeg"])
        XCTAssertEqual(report.adapterKindsByCommand["ffmpeg"], .criticalMigration)

        let stdout = MemoryOffloadOutputStream()
        let stderr = MemoryOffloadOutputStream()
        let result = await coordinator.offloadBridge.handle(OffloadInvocation(
            commandName: "ffmpeg",
            arguments: [],
            context: OffloadExecutionContext(
                sessionID: "session-24",
                workingDirectory: "/var/minis/workspace",
                mountTable: .empty
            ),
            standardInput: EmptyOffloadInputStream(),
            standardOutput: stdout,
            standardError: stderr,
            cancellation: OffloadCancellationToken()
        ))
        XCTAssertEqual(result.exitStatus, 42)
        XCTAssertEqual(String(data: stdout.data, encoding: .utf8), "specialized-handler")
    }
}
