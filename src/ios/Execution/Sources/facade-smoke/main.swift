/**
 * [INPUT]: depends on Foundation, OpenMinisExecution, and SwiptermKit host-command pipes
 * [OUTPUT]: executable smoke probe for the Swipterm execution facade
 * [POS]: validation binary under OpenMinis/Execution; exercises pipe stdio, explicit context, host-command registration, session isolation, timeout, and stop dispatch
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import OpenMinisExecution
import SwiptermKit

private enum SmokeError: Error, LocalizedError {
    case missingValue(String)
    case unknownOption(String)
    case rootNotInstalled(String)
    case checkFailed(String)

    var errorDescription: String? {
        switch self {
        case let .missingValue(option): return "Missing value for \(option)."
        case let .unknownOption(option): return "Unknown option: \(option)."
        case let .rootNotInstalled(path): return "No installed root image at \(path)."
        case let .checkFailed(message): return message
        }
    }
}

@main
struct FacadeSmoke {
    static let defaultRoot = ProcessInfo.processInfo.environment["FACADE_SMOKE_ROOT"] ?? "alpine-poc-root"

    static func main() async throws {
        var rootPath = defaultRoot
        var workPath: String?
        var arguments = CommandLine.arguments.dropFirst()
        while let option = arguments.popFirst() {
            switch option {
            case "--root":
                guard let value = arguments.popFirst() else { throw SmokeError.missingValue(option) }
                rootPath = value
            case "--work":
                guard let value = arguments.popFirst() else { throw SmokeError.missingValue(option) }
                workPath = value
            default:
                throw SmokeError.unknownOption(option)
            }
        }

        let sourceRoot = URL(fileURLWithPath: rootPath, isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceRoot.appendingPathComponent("swipterm.json").path) else {
            throw SmokeError.rootNotInstalled(sourceRoot.path)
        }
        let work = workPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent(".build/facade-smoke/\(UUID().uuidString)", isDirectory: true)
        let rootClone = work.appendingPathComponent("root", isDirectory: true)
        try cloneRootImage(source: sourceRoot, destination: rootClone)

        let host = work.appendingPathComponent("host", isDirectory: true)
        let global = host.appendingPathComponent("global", isDirectory: true)
        let layout = MinisExecutionLayout(
            sessionsHostRoot: host.appendingPathComponent("sessions", isDirectory: true),
            memoryHostRoot: global.appendingPathComponent("memory", isDirectory: true),
            skillsHostRoot: global.appendingPathComponent("skills", isDirectory: true),
            sharedHostRoot: global.appendingPathComponent("shared", isDirectory: true),
            mcpServersHostRoot: global.appendingPathComponent("mcp-servers", isDirectory: true)
        )
        let configuration = SwiptermExecutionCoordinator.Configuration(
            rootImage: rootClone,
            layout: layout,
            hostname: "facade-smoke",
            readyTimeout: 30,
            defaultCommandTimeout: 300,
            stopAbandonGrace: 3,
            terminationEscalationDelay: 1
        )
        let coordinator = SwiptermExecutionCoordinator(configuration: configuration)

        try await coordinator.registerHostCommand(named: "minis-facade-echo") { invocation in
            try await invocation.standardOutput.write(Data((invocation.arguments.joined(separator: "|") + "\n").utf8))
            return 0
        }
        let externalDocs = host.appendingPathComponent("external-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDocs, withIntermediateDirectories: true)
        try Data("external-doc\n".utf8).write(to: externalDocs.appendingPathComponent("preboot.txt"))
        try await coordinator.applyExternalMounts([
            ExternalMountSpec(linuxDir: "/var/minis/mounts/docs", hostPath: externalDocs.path, readOnly: true)
        ])
        try await coordinator.boot()
        print("PASS boot: managed runtime ready")

        let alphaContext = ExecutionContext(sessionID: "alpha", workingDirectory: "/var/minis/workspace")
        let split = try await coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .shell("printf out; printf err >&2"),
            timeout: 10
        )) { _ in }
        try expect(split.stdout == Data("out".utf8), "stdout capture mismatch: \(split.stdout as NSData)")
        try expect(split.stderr == Data("err".utf8), "stderr capture mismatch: \(split.stderr as NSData)")
        try expect(split.exitCode == 0, "split stream exit was \(split.exitCode)")
        print("PASS stdio: stdout/stderr are independent pipes")

        let binaryInput = Data([0, 1, 2, 0xFF, 0xFE, 0x00, 0x7F])
        let binary = try await coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .argv(executablePath: "/bin/cat", arguments: []),
            stdin: .data(binaryInput),
            timeout: 10
        )) { _ in }
        try expect(binary.stdout == binaryInput, "binary stdin/stdout roundtrip mismatch")
        print("PASS stdio: binary stdin pipe roundtrip")

        let large = try await coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .shell("yes x | head -c 81920"),
            timeout: 15
        )) { _ in }
        try expect(large.stdout.count == 81_920, "large pipe output count was \(large.stdout.count), expected 81920")
        print("PASS stdio: pipe output larger than 64 KiB")

        async let alphaWrite = coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .shell("printf alpha > /var/minis/workspace/owner.txt"),
            timeout: 10
        )) { _ in }
        async let betaWrite = coordinator.run(ExecutionRequest(
            context: ExecutionContext(sessionID: "beta", workingDirectory: "/var/minis/workspace"),
            command: .shell("printf beta > /var/minis/workspace/owner.txt"),
            timeout: 10
        )) { _ in }
        _ = try await (alphaWrite, betaWrite)
        let alphaOwner = try String(contentsOf: layout.sessionBucketHostURL(sessionID: "alpha", bucket: "workspace").appendingPathComponent("owner.txt"), encoding: .utf8)
        let betaOwner = try String(contentsOf: layout.sessionBucketHostURL(sessionID: "beta", bucket: "workspace").appendingPathComponent("owner.txt"), encoding: .utf8)
        try expect(alphaOwner == "alpha" && betaOwner == "beta", "session owner mismatch alpha=\(alphaOwner) beta=\(betaOwner)")
        print("PASS session: per-session /var/minis/workspace routes to distinct host buckets")

        let hostCommand = try await coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .shell("minis-facade-echo one two"),
            timeout: 10
        )) { _ in }
        try expect(hostCommand.stdout == Data("one|two\n".utf8), "host command stdout mismatch: \(String(decoding: hostCommand.stdout, as: UTF8.self))")
        print("PASS host-command: registration hook invoked through /run/host-bin")

        let external = try await coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .shell("cat /var/minis/mounts/docs/preboot.txt"),
            timeout: 10
        )) { _ in }
        try expect(external.stdout == Data("external-doc\n".utf8), "external mount stdout mismatch: \(String(decoding: external.stdout, as: UTF8.self))")
        print("PASS mounts: pre-boot external mount snapshot applied read-only")

        let timeout = try await coordinator.run(ExecutionRequest(
            context: alphaContext,
            command: .shell("printf before; sleep 30"),
            timeout: 1
        )) { _ in }
        try expect(timeout.termination == .timedOut, "timeout termination was \(timeout.termination)")
        try expect(String(decoding: timeout.stdout, as: UTF8.self) == "before", "timeout partial stdout mismatch")
        print("PASS cancellation: timeout completes with partial output and dispatches termination")

        let stopTask = Task {
            try await coordinator.run(ExecutionRequest(
                context: ExecutionContext(sessionID: "alpha", ownerID: "alpha-owner", workingDirectory: "/var/minis/workspace"),
                command: .shell("sleep 30 & wait"),
                timeout: 30
            )) { _ in }
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let selected = coordinator.interrupt(sessionID: "alpha", ownerID: "alpha-owner")
        let stopped = try await stopTask.value
        try expect(selected == 1, "stop selected \(selected), expected 1")
        try expect(stopped.termination == .stopped || stopped.termination == .abandonedAfterStop, "stop termination was \(stopped.termination)")
        print("PASS cancellation: owner-scoped stop dispatch completed as \(stopped.termination) (sleep-plus-child probe)")

        await coordinator.shutdown()
        print("PASS shutdown: runtime shutdown returned")
        print("FACADE_SMOKE_PASS work=\(work.path)")
    }

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SmokeError.checkFailed(message) }
    }

    static func cloneRootImage(source: URL, destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in ["swipterm.json", "root.ext4"] {
            let src = source.appendingPathComponent(name)
            let dst = destination.appendingPathComponent(name)
            #if os(macOS)
            if clonefile(src.path, dst.path, 0) == 0 {
                continue
            }
            #endif
            try fileManager.copyItem(at: src, to: dst)
        }
    }
}
