/**
 * [INPUT]: depends on SwiptermExecutionCoordinator, OffloadCommandBridge, SwiptermOffloadRegistrar, LegacyOffloadRegistration, and facade context provider
 * [OUTPUT]: exports SwiptermOffloadInstallReport, SwiptermOffloadInstallError, and SwiptermOffloadBridgeInstaller
 * [POS]: host-command registration seam in src/ios/Execution; connects catalog-backed raw or specialized migration registrations to SwiptermKit registerCommand through the coordinator-owned boot seam
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

public struct SwiptermOffloadInstallReport: Equatable, Sendable {
    public var registeredCommandNames: [String]
    public var missingCommandNames: [String]
    public var interruptionObserverID: UUID
    public var adapterKindsByCommand: [String: LegacyOffloadAdapterKind]

    public init(
        registeredCommandNames: [String],
        missingCommandNames: [String],
        interruptionObserverID: UUID,
        adapterKindsByCommand: [String: LegacyOffloadAdapterKind] = [:]
    ) {
        self.registeredCommandNames = registeredCommandNames
        self.missingCommandNames = missingCommandNames
        self.interruptionObserverID = interruptionObserverID
        self.adapterKindsByCommand = adapterKindsByCommand
    }
}

public enum SwiptermOffloadInstallError: Error, Equatable, Sendable, LocalizedError {
    case incompleteCatalog([String])

    public var errorDescription: String? {
        switch self {
        case let .incompleteCatalog(names):
            return "The offload catalog is incomplete; missing bindings for \(names.joined(separator: ", "))."
        }
    }
}

/// Narrow integration seam. Call it before `SwiptermExecutionCoordinator.boot`
/// for the production path: coordinator then replays registrations inside
/// LinuxRuntime.boot's prepare closure, so `/run/host-bin` entries exist before
/// guest user processes can execute them.
public struct SwiptermOffloadBridgeInstaller: Sendable {
    public var coordinator: SwiptermExecutionCoordinator
    public var bridge: OffloadCommandBridge

    public init(coordinator: SwiptermExecutionCoordinator, bridge: OffloadCommandBridge) {
        self.coordinator = coordinator
        self.bridge = bridge
    }

    @discardableResult
    public func install(
        bindings: [LegacyOffloadBinding],
        requireCompleteCatalog: Bool
    ) async throws -> SwiptermOffloadInstallReport {
        try await install(
            registrations: bindings.map { $0.makeRegistration() },
            requireCompleteCatalog: requireCompleteCatalog
        )
    }

    @discardableResult
    public func install(
        registrations: [LegacyOffloadRegistration],
        requireCompleteCatalog: Bool
    ) async throws -> SwiptermOffloadInstallReport {
        let missing = OffloadMigrationPlan.missingCommandNames(registrations: registrations)
        if requireCompleteCatalog && !missing.isEmpty {
            throw SwiptermOffloadInstallError.incompleteCatalog(missing)
        }

        let observerID = coordinator.addInterruptionObserver { sessionID, ownerID in
            Task {
                await bridge.cancelMatching(sessionID: sessionID, ownerID: ownerID, reason: .facadeStop)
            }
        }
        do {
            _ = try await bridge.registerLegacyRegistrations(registrations)
            let provider = SwiptermOffloadExecutionContextProvider(coordinator: coordinator)
            let registrar = SwiptermOffloadRegistrar(bridge: bridge, contextProvider: provider)
            var registeredNames: [String] = []
            for registration in registrations {
                let name = registration.descriptor.name
                try await coordinator.registerHostCommand(
                    named: name,
                    handler: registrar.makeHandler(commandName: name)
                )
                registeredNames.append(name)
            }
            return SwiptermOffloadInstallReport(
                registeredCommandNames: registeredNames.sorted(),
                missingCommandNames: missing,
                interruptionObserverID: observerID,
                adapterKindsByCommand: Dictionary(uniqueKeysWithValues: registrations.map {
                    ($0.descriptor.name, $0.adapterKind)
                })
            )
        } catch {
            coordinator.removeInterruptionObserver(observerID)
            throw error
        }
    }
}
