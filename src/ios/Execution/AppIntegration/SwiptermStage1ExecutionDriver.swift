/**
 * [INPUT]: depends on RootImageManager, RootImageSeedGenerator, AIChatViewModel path constants, SwiptermExecutionCoordinator, SpecializedOffloadBindingFactory, SwiptermKit terminal/process APIs, and the stage-1 caller locator protocol
 * [OUTPUT]: exports SwiptermStage1ExecutionDriver and MinisExecutionIntegration
 * [POS]: concrete app integration driver in src/ios/Execution; owns root-image generator registration, facade boot, offload registration, and session-scoped terminal construction without exposing SwiptermKit to callers
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import SwiptermKit

private actor Stage1DriverInstallGate {
    private var inFlight: Task<Void, Error>?

    func ensure(_ operation: @escaping @Sendable () async throws -> Void) async throws {
        if let inFlight {
            return try await inFlight.value
        }
        let task = Task { try await operation() }
        inFlight = task
        do {
            try await task.value
            inFlight = nil
        } catch {
            inFlight = nil
            throw error
        }
    }
}

final class SwiptermStage1ExecutionDriver: Stage1ExecutionRuntimeDriver, @unchecked Sendable {
    private let coordinator: SwiptermExecutionCoordinator
    private let installGate = Stage1DriverInstallGate()
    private let offloadsLock = NSLock()
    private var offloadsInstalled = false

    init(consoleOutput: (@Sendable (Data) -> Void)? = nil) {
        let layout = MinisExecutionLayout(
            sessionsHostRoot: AIChatViewModel.minisPersistentBase,
            memoryHostRoot: AIChatViewModel.minisMemoryPersistentDir,
            skillsHostRoot: AIChatViewModel.minisSkillsPersistentDir,
            sharedHostRoot: AIChatViewModel.minisSharedPersistentDir,
            mcpServersHostRoot: AIChatViewModel.minisMcpServersPersistentDir
        )
        coordinator = SwiptermExecutionCoordinator(configuration: .init(
            rootImage: RootImageManager.shared.rootImagePath,
            layout: layout,
            consoleOutput: consoleOutput
        ))
    }

    var backend: any MinisExecutionBackend {
        coordinator
    }

    func ensureRuntime() async throws {
        try await installGate.ensure {
            try await RootImageManager.shared.installIfNeeded()
            if !self.hasInstalledOffloads() {
                // In Release minis-hangtest is compiled out, so completeness is
                // enforced by the factory/catalog report rather than by forcing
                // an impossible 29th binding here. Missing names remain explicit
                // in the returned report and validation logs. Production uses
                // the specialized registrations constructed from the raw ABI
                // capture; ffmpeg/model/browser and the path/session-aware
                // commands must not use the generic raw migration path.
                let registrations = try SpecializedOffloadBindingFactory.captureCatalogRegistrations()
                _ = try await self.coordinator.installLegacyOffloads(
                    registrations: registrations,
                    requireCompleteCatalog: false
                )
                self.markOffloadsInstalled()
            }
            try await self.coordinator.boot()
        }
    }

    func shutdownRuntime() async {
        await coordinator.shutdown()
    }

    private func hasInstalledOffloads() -> Bool {
        offloadsLock.lock()
        defer { offloadsLock.unlock() }
        return offloadsInstalled
    }

    private func markOffloadsInstalled() {
        offloadsLock.lock()
        offloadsInstalled = true
        offloadsLock.unlock()
    }

    func openTerminal(
        context: ExecutionContext,
        columns: Int,
        rows: Int
    ) async throws -> Stage1ExecutionTerminalIO {
        try context.validate()
        try await ensureRuntime()
        let runtime = try await coordinator.runtimeForIntegration()
        let terminal = try runtime.makeTerminal(size: terminalSize(columns: columns, rows: rows))
        let process = try await runtime.spawn(LinuxProcess.Configuration(
            executablePath: "/usr/local/sbin/minis-session-exec",
            arguments: [context.sessionID, context.workingDirectory, "--", "/bin/sh", "-l"],
            environment: guestEnvironment(for: context),
            workingDirectory: "/",
            standardInput: .terminal(terminal),
            standardOutput: .terminal(terminal),
            standardError: .terminal(terminal)
        ))
        return makeTerminalIO(terminal: terminal, process: process)
    }

    func openSystemTerminal(
        workingDirectory: String,
        environment: [String: String],
        columns: Int,
        rows: Int
    ) async throws -> Stage1ExecutionTerminalIO {
        try await ensureRuntime()
        let runtime = try await coordinator.runtimeForIntegration()
        let terminal = try runtime.makeTerminal(size: terminalSize(columns: columns, rows: rows))
        var env: [String: String] = [
            "HOME": "/root",
            "PATH": SwiptermOffloadIntegration.requiredPATHPrefix,
            "TERM": "linux",
        ]
        for (name, value) in environment { env[name] = value }
        let process = try await runtime.spawn(LinuxProcess.Configuration(
            executablePath: "/bin/sh",
            arguments: ["-l"],
            environment: env,
            workingDirectory: workingDirectory,
            standardInput: .terminal(terminal),
            standardOutput: .terminal(terminal),
            standardError: .terminal(terminal)
        ))
        return makeTerminalIO(terminal: terminal, process: process)
    }

    private func terminalSize(columns: Int, rows: Int) -> LinuxTerminal.Size {
        LinuxTerminal.Size(
            columns: UInt16(clamping: max(1, columns)),
            rows: UInt16(clamping: max(1, rows))
        )
    }

    private func makeTerminalIO(
        terminal: LinuxTerminal,
        process: LinuxProcess
    ) -> Stage1ExecutionTerminalIO {
        let (output, continuation) = AsyncStream.makeStream(of: Data.self)
        let pump = Task {
            for await chunk in terminal.output {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        return Stage1ExecutionTerminalIO(
            output: output,
            write: { data in
                await terminal.write(data)
            },
            resize: { columns, rows in
                terminal.resize(LinuxTerminal.Size(
                    columns: UInt16(clamping: max(1, columns)),
                    rows: UInt16(clamping: max(1, rows))
                ))
            },
            close: {
                pump.cancel()
                terminal.close()
                _ = process
            }
        )
    }

    private func guestEnvironment(for context: ExecutionContext) -> [String: String] {
        var environment: [String: String] = [
            "HOME": "/root",
            "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "TERM": "linux",
        ]
        for (name, value) in context.environment {
            environment[name] = value
        }
        let hostBin = "/run/host-bin"
        let components = (environment["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        environment["PATH"] = ([hostBin] + components.filter { $0 != hostBin }).joined(separator: ":")
        environment["MINIS_SESSION_ID"] = context.sessionID
        if let ownerID = context.ownerID {
            environment["MINIS_OWNER_ID"] = ownerID
        } else {
            environment.removeValue(forKey: "MINIS_OWNER_ID")
        }
        return environment
    }
}

@objc(MinisExecutionIntegration)
public final class MinisExecutionIntegration: NSObject {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sharedDriver: SwiptermStage1ExecutionDriver?

    /// Installs one process-wide driver in the stage-1 caller locator. This is
    /// deliberately cheap: no VM boot, root-image copy, or host-command
    /// registration happens here; those are owned by ensureRuntime().
    @objc public class func installSharedDriver() {
        lock.lock()
        if sharedDriver == nil {
            sharedDriver = SwiptermStage1ExecutionDriver()
        }
        let driver = sharedDriver
        lock.unlock()
        guard let driver else { return }
        Stage1ExecutionRuntimeLocator.install(driver)
        RootImageManager.shared.setRuntimeShutdownHandler {
            await driver.shutdownRuntime()
        }
        RootImageManager.shared.setSeedImageGenerator { staging, progress in
            try await RootImageSeedGenerator.generate(into: staging, progress: progress)
        }
        RootImageManager.shared.setLegacyMigrationHandler { legacyRoot, completionMarker in
            try await FakefsMigration.migrate(legacyFakefsRoot: legacyRoot, completionMarker: completionMarker)
        }
        let userDataLifecycle = RootImageUserDataLifecycle(backend: driver.backend)
        RootImageManager.shared.setUserDataHandlers(
            export: { imageRoot, destination in
                try await driver.ensureRuntime()
                return try await userDataLifecycle.exportUserData(imageRoot: imageRoot, destination: destination)
            },
            restore: { backup, _ in
                try await driver.ensureRuntime()
                try await userDataLifecycle.restoreUserData(from: backup)
            }
        )
    }
}
