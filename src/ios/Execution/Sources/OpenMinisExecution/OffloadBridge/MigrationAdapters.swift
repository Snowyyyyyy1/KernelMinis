/**
 * [INPUT]: depends on OffloadCommandCatalog, LegacyFDAdapter, and OffloadCommandBridge in Execution/OffloadBridge
 * [OUTPUT]: exports LegacyOffloadBinding, LegacyOffloadAdapterKind, LegacyOffloadRegistration, and catalog-driven registration helpers for migrating existing native offload handlers
 * [POS]: migration adapter factory for Execution/OffloadBridge; integration code binds raw C handler entry points or app-supplied specialized fd handlers under explicit adapter-kind metadata
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Binding between one catalog descriptor and the existing legacy handler
/// entry point. The handler body remains owned by its original Objective-C file;
/// this package only adapts invocation transport and cancellation. Commands
/// with a specialized migration adapter use that adapter as the registration
/// handler while retaining this captured ABI value as the underlying entry point.
public struct LegacyOffloadBinding: Sendable {
    public var descriptor: OffloadCommandDescriptor
    public var cHandler: CLegacyOffloadHandler
    public var abortHandler: CLegacyOffloadAbortHandler?
    public var cancellationStrategy: LegacyFDCancellationStrategy

    public init(
        descriptor: OffloadCommandDescriptor,
        cHandler: CLegacyOffloadHandler,
        abortHandler: CLegacyOffloadAbortHandler? = nil,
        cancellationStrategy: LegacyFDCancellationStrategy? = nil
    ) {
        self.descriptor = descriptor
        self.cHandler = cHandler
        self.abortHandler = abortHandler
        self.cancellationStrategy = cancellationStrategy ?? (abortHandler != nil ? .abortHandlerAndCloseStandardInput : .closeStandardInput)
    }

    public init?(
        commandName: String,
        cHandler: CLegacyOffloadHandler,
        abortHandler: CLegacyOffloadAbortHandler? = nil,
        cancellationStrategy: LegacyFDCancellationStrategy? = nil
    ) {
        guard let descriptor = OffloadCommandCatalog.byName[commandName] else {
            return nil
        }
        self.init(
            descriptor: descriptor,
            cHandler: cHandler,
            abortHandler: abortHandler,
            cancellationStrategy: cancellationStrategy
        )
    }

    public func makeAdapter() -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(
            cHandler: cHandler,
            abortHandler: abortHandler,
            cancellationStrategy: cancellationStrategy
        )
    }

    public func makeRegistration(
        adapterKind: LegacyOffloadAdapterKind = .rawLegacy
    ) -> LegacyOffloadRegistration {
        LegacyOffloadRegistration(
            descriptor: descriptor,
            handler: makeAdapter(),
            adapterKind: adapterKind
        )
    }
}

/// Transport implementation selected for one catalog command. `rawLegacy`
/// means the captured argc/argv/fd handler is invoked without command-specific
/// migration adaptation; the other cases name the explicit-context adapter family.
public enum LegacyOffloadAdapterKind: String, Equatable, Sendable {
    case rawLegacy
    case lowMediumPathMigration
    case highRiskMigration
    case criticalMigration
}

/// Concrete command registration consumed by the production installer. Unlike
/// `LegacyOffloadBinding`, this record can carry a specialized fd adapter while
/// preserving an explicit audit kind for the chosen migration path.
public struct LegacyOffloadRegistration: Sendable {
    public var descriptor: OffloadCommandDescriptor
    public var handler: any OffloadCommandHandler
    public var adapterKind: LegacyOffloadAdapterKind

    public init(
        descriptor: OffloadCommandDescriptor,
        handler: any OffloadCommandHandler,
        adapterKind: LegacyOffloadAdapterKind
    ) {
        self.descriptor = descriptor
        self.handler = handler
        self.adapterKind = adapterKind
    }
}

public extension OffloadCommandBridge {
    /// Register catalog-backed legacy adapters. Integration code can register
    /// low-risk commands first because this helper does not require all 29
    /// bindings to be present.
    @discardableResult
    func registerLegacyBindings(_ bindings: [LegacyOffloadBinding]) throws -> Int {
        try registerLegacyRegistrations(bindings.map { $0.makeRegistration() })
    }

    /// Register concrete migration handlers. Specialized registrations use the
    /// same catalog/duplicate checks as raw bindings but do not reinterpret the
    /// supplied handler through the generic raw C ABI adapter.
    @discardableResult
    func registerLegacyRegistrations(_ registrations: [LegacyOffloadRegistration]) throws -> Int {
        var count = 0
        for registration in registrations {
            try register(descriptor: registration.descriptor, handler: registration.handler)
            count += 1
        }
        return count
    }
}

public enum OffloadMigrationPlan {
    /// Catalog names not yet represented in a binding set. Integration code
    /// should fail closed when production registration leaves this non-empty.
    public static func missingCommandNames(bindings: [LegacyOffloadBinding]) -> [String] {
        let bound = Set(bindings.map(\.descriptor.name))
        return OffloadCommandCatalog.all.map(\.name).filter { !bound.contains($0) }
    }

    /// Catalog names not represented in a concrete registration set.
    public static func missingCommandNames(registrations: [LegacyOffloadRegistration]) -> [String] {
        let bound = Set(registrations.map(\.descriptor.name))
        return OffloadCommandCatalog.all.map(\.name).filter { !bound.contains($0) }
    }

    /// Suggested migration order from the audit: low-risk bounded commands
    /// first, then medium/high, with critical commands last after cancellation,
    /// path translation, and session routing are proven.
    public static func suggestedCommandNames() -> [String] {
        let order: [OffloadRiskLevel] = [.low, .medium, .high, .critical]
        return order.flatMap { risk in
            OffloadCommandCatalog.all.filter { $0.riskLevel == risk }.map(\.name)
        }
    }
}
