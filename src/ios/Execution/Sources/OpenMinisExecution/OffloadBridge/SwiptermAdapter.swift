/**
 * [INPUT]: depends on public SwiptermKit LinuxRuntime/HostCommandInvocation APIs when SwiptermKit is available, plus Execution/OffloadBridge core types
 * [OUTPUT]: exports SwiptermOffloadRegistrar when canImport(SwiptermKit); provides pipe and terminal adaptation to registerCommand invocations
 * [POS]: transport adapter at the boundary of Execution/OffloadBridge; it is the only bridge file that should import SwiptermKit
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

#if canImport(SwiptermKit)
import SwiptermKit

private struct SwiptermPipeInputStream: OffloadBinaryInputStream, @unchecked Sendable {
    let reader: LinuxPipeReader

    func read() async throws -> Data? {
        try await reader.read()
    }

    func close() {
        reader.close()
    }
}

private struct SwiptermPipeOutputStream: OffloadBinaryOutputStream, @unchecked Sendable {
    let writer: LinuxPipeWriter

    func write(_ data: Data) async throws {
        try await writer.write(data)
    }

    func close() {
        writer.close()
    }
}

private final class SwiptermTerminalControl: OffloadTerminalControl, @unchecked Sendable {
    private let invocation: HostCommandInvocation
    let resizes: AsyncStream<OffloadTerminalSize>

    init(invocation: HostCommandInvocation) {
        self.invocation = invocation
        let (stream, continuation) = AsyncStream.makeStream(of: OffloadTerminalSize.self, bufferingPolicy: .bufferingNewest(1))
        resizes = stream
        Task {
            for await size in invocation.terminalResizes {
                continuation.yield(OffloadTerminalSize(columns: size.columns, rows: size.rows))
            }
            continuation.finish()
        }
    }

    func enableRawMode() async throws -> OffloadTerminalSize? {
        try await invocation.enableRawTerminal().map {
            OffloadTerminalSize(columns: $0.columns, rows: $0.rows)
        }
    }
}

/// Registers every handler already present in OffloadCommandBridge with
/// SwiptermKit's public `LinuxRuntime.registerCommand` API. This type depends
/// only on SwiptermKit public invocation fields and on the explicit context
/// provider seam; it does not depend on facade-core implementation internals.
public struct SwiptermOffloadRegistrar: Sendable {
    public var bridge: OffloadCommandBridge
    public var contextProvider: any OffloadExecutionContextProviding

    public init(
        bridge: OffloadCommandBridge,
        contextProvider: any OffloadExecutionContextProviding
    ) {
        self.bridge = bridge
        self.contextProvider = contextProvider
    }

    /// Build one public-API Swipterm host-command handler. Facade-core can pass
    /// this handler to its public `registerHostCommand(named:handler:)` hook,
    /// while standalone/runtime owners can use `registerCommands(on:)` below.
    public func makeHandler(
        commandName: String
    ) -> @Sendable (HostCommandInvocation) async throws -> Int32 {
        { invocation in
            let metadata = OffloadInvocationMetadata(
                commandName: commandName,
                arguments: invocation.arguments,
                environment: invocation.environment,
                workingDirectory: invocation.workingDirectory
            )
            do {
                let context = try await contextProvider.makeContext(for: metadata)
                let adapted = OffloadInvocation(
                    commandName: commandName,
                    arguments: invocation.arguments,
                    context: context,
                    standardInput: SwiptermPipeInputStream(reader: invocation.standardInput),
                    standardOutput: SwiptermPipeOutputStream(writer: invocation.standardOutput),
                    standardError: SwiptermPipeOutputStream(writer: invocation.standardError),
                    cancellation: OffloadCancellationToken(),
                    terminal: SwiptermTerminalControl(invocation: invocation)
                )
                let result = await bridge.handle(adapted)
                return result.exitStatus
            } catch {
                let mapped = OffloadErrorMapper.map(error, commandName: commandName)
                try? await invocation.standardError.write(Data(mapped.stderrLine.utf8))
                return mapped.status
            }
        }
    }

    /// Register all bridge commands directly with a runtime. When facade-core
    /// owns boot, prefer `makeHandler(commandName:)` plus its public
    /// `registerHostCommand` hook so registration still occurs in the boot
    /// prepare phase. If direct registration fails, already-registered commands
    /// are not rolled back because SwiptermKit exposes no unregister API.
    @discardableResult
    public func registerCommands(on runtime: LinuxRuntime) async throws -> Int {
        let descriptors = await bridge.registeredDescriptors
        for descriptor in descriptors {
            try await runtime.registerCommand(named: descriptor.name, handler: makeHandler(commandName: descriptor.name))
        }
        return descriptors.count
    }
}
#endif
