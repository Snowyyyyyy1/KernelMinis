/**
 * [INPUT]: depends on captured LegacyOffloadBinding values, high-risk Swift migration factories in NativeOffloads, and the low/medium/critical Objective-C migration adapters exposed through the target bridging header
 * [OUTPUT]: provides SpecializedOffloadBindingFactory for production catalog registration construction
 * [POS]: app-target-only specialized binding layer in src/ios/Execution/AppIntegration; transforms raw ABI captures into adapter-backed registrations while leaving legacy rollback registration untouched
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

enum SpecializedOffloadBindingError: Error, Equatable, Sendable, LocalizedError {
    case missingAdapter(String)
    case misboundCommands([String])

    var errorDescription: String? {
        switch self {
        case let .missingAdapter(commandName):
            return "No specialized migration adapter is available for '\(commandName)'."
        case let .misboundCommands(names):
            return "Specialized offload registrations used the wrong adapter kind for: \(names.joined(separator: ", "))."
        }
    }
}

/// Production catalog binding factory. The raw capture remains the source of
/// the underlying legacy ABI pointers, but commands owned by workers 19-21 are
/// never registered through that raw path directly.
enum SpecializedOffloadBindingFactory {
    static func captureCatalogRegistrations() throws -> [LegacyOffloadRegistration] {
        let bindings = try LegacyOffloadBindingFactory.captureCatalogBindings()
        let registrations = try bindings.map(makeRegistration(from:))
        let misbound = SpecializedOffloadBindingPolicy.misboundCommandNames(registrations: registrations)
        guard misbound.isEmpty else {
            throw SpecializedOffloadBindingError.misboundCommands(misbound)
        }
        return registrations
    }

    static func makeRegistration(from binding: LegacyOffloadBinding) throws -> LegacyOffloadRegistration {
        let commandName = binding.descriptor.name
        let adapterKind = SpecializedOffloadBindingPolicy.requiredAdapterKind(forCommandName: commandName)
        switch adapterKind {
        case .rawLegacy:
            return binding.makeRegistration()
        case .lowMediumPathMigration:
            return LegacyOffloadRegistration(
                descriptor: binding.descriptor,
                handler: makeLowMediumPathHandler(commandName: commandName),
                adapterKind: adapterKind
            )
        case .highRiskMigration:
            return LegacyOffloadRegistration(
                descriptor: binding.descriptor,
                handler: try makeHighRiskHandler(from: binding),
                adapterKind: adapterKind
            )
        case .criticalMigration:
            return LegacyOffloadRegistration(
                descriptor: binding.descriptor,
                handler: makeCriticalHandler(commandName: commandName),
                adapterKind: adapterKind
            )
        }
    }

    private static func makeLowMediumPathHandler(commandName: String) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let resolver = SpecializedOffloadHostPathResolver.resolver(for: invocation.context)
            switch commandName {
            case "apple-clipboard":
                return NOFFLowMediumOffloadMigrationAdapter.handleClipboardCommandNamed(
                    invocation.commandName,
                    arguments: invocation.arguments,
                    stdinFD: invocation.stdinFD,
                    stdoutFD: invocation.stdoutFD,
                    stderrFD: invocation.stderrFD,
                    workingDirectory: invocation.context.workingDirectory,
                    resolver: resolver
                )
            case "apple-vision":
                return NOFFLowMediumOffloadMigrationAdapter.handleVisionCommandNamed(
                    invocation.commandName,
                    arguments: invocation.arguments,
                    stdinFD: invocation.stdinFD,
                    stdoutFD: invocation.stdoutFD,
                    stderrFD: invocation.stderrFD,
                    workingDirectory: invocation.context.workingDirectory,
                    resolver: resolver
                )
            case "apple-player":
                return NOFFLowMediumOffloadMigrationAdapter.handlePlayerCommandNamed(
                    invocation.commandName,
                    arguments: invocation.arguments,
                    stdinFD: invocation.stdinFD,
                    stdoutFD: invocation.stdoutFD,
                    stderrFD: invocation.stderrFD,
                    workingDirectory: invocation.context.workingDirectory,
                    resolver: resolver
                )
            default:
                throw SpecializedOffloadBindingError.missingAdapter(commandName)
            }
        }, cancellationStrategy: .closeStandardInput)
    }

    private static func makeHighRiskHandler(from binding: LegacyOffloadBinding) throws -> LegacyFDOffloadAdapter {
        switch binding.descriptor.name {
        case "apple-photos":
            return PhotosOffloadMigrationAdapter.makeHandler(cHandler: binding.cHandler)
        case "apple-speech":
            return SpeechOffloadMigrationAdapter.makeHandler(cHandler: binding.cHandler)
        case "minis-sessions-cli":
            return SessionsOffloadMigrationAdapter.makeHandler(cHandler: binding.cHandler)
        case "minis-config":
            return ConfigOffloadMigrationAdapter.makeHandler(cHandler: binding.cHandler)
        case "minis-scheduled":
            return ScheduledOffloadMigrationAdapter.makeHandler(cHandler: binding.cHandler)
        default:
            throw SpecializedOffloadBindingError.missingAdapter(binding.descriptor.name)
        }
    }

    private static func makeCriticalHandler(commandName: String) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let resolver = SpecializedOffloadHostPathResolver.resolver(for: invocation.context)
            let cancellationCheck = { invocation.cancellation.isCancelled }
            switch commandName {
            case "ffmpeg":
                return NOFFCriticalOffloadMigrationAdapter.handleFFmpegCommandNamed(
                    invocation.commandName,
                    arguments: invocation.arguments,
                    stdinFD: invocation.stdinFD,
                    stdoutFD: invocation.stdoutFD,
                    stderrFD: invocation.stderrFD,
                    workingDirectory: invocation.context.workingDirectory,
                    resolver: resolver,
                    cancellationCheck: cancellationCheck
                )
            case "minis-model-use":
                return NOFFCriticalOffloadMigrationAdapter.handleModelUseCommandNamed(
                    invocation.commandName,
                    arguments: invocation.arguments,
                    stdinFD: invocation.stdinFD,
                    stdoutFD: invocation.stdoutFD,
                    stderrFD: invocation.stderrFD,
                    workingDirectory: invocation.context.workingDirectory,
                    resolver: resolver,
                    callerSessionID: invocation.context.sessionID,
                    cancellationCheck: cancellationCheck
                )
            case "minis-browser-use":
                return NOFFCriticalOffloadMigrationAdapter.handleBrowserUseCommandNamed(
                    invocation.commandName,
                    arguments: invocation.arguments,
                    stdinFD: invocation.stdinFD,
                    stdoutFD: invocation.stdoutFD,
                    stderrFD: invocation.stderrFD,
                    workingDirectory: invocation.context.workingDirectory,
                    resolver: resolver,
                    callerSessionID: invocation.context.sessionID,
                    cancellationCheck: cancellationCheck
                )
            default:
                throw SpecializedOffloadBindingError.missingAdapter(commandName)
            }
        }, cancellationStrategy: .closeStandardInput)
    }
}
