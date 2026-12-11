/**
 * [INPUT]: depends on OffloadExecutionContext, GuestMountTable, and LegacyOffloadRegistration in src/ios/Execution
 * [OUTPUT]: exports SpecializedOffloadBindingPolicy and SpecializedOffloadHostPathResolver
 * [POS]: target-independent specialized-binding policy in src/ios/Execution; app-target glue uses it to select migration adapters and resolve explicit guest paths fail-closed
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Central catalog policy for commands that must not use the generic raw
/// migration path. The concrete factories live in the app target because the
/// low/medium and critical adapters are Objective-C types and the high-risk
/// factories live beside their NativeOffloads implementations.
public enum SpecializedOffloadBindingPolicy {
    public static let lowMediumPathCommandNames: Set<String> = [
        "apple-clipboard",
        "apple-vision",
        "apple-player",
    ]

    public static let highRiskCommandNames: Set<String> = [
        "apple-photos",
        "apple-speech",
        "minis-sessions-cli",
        "minis-scheduled",
        "minis-config",
    ]

    public static let criticalCommandNames: Set<String> = [
        "ffmpeg",
        "minis-model-use",
        "minis-browser-use",
    ]

    public static func requiredAdapterKind(forCommandName commandName: String) -> LegacyOffloadAdapterKind {
        if lowMediumPathCommandNames.contains(commandName) {
            return .lowMediumPathMigration
        }
        if highRiskCommandNames.contains(commandName) {
            return .highRiskMigration
        }
        if criticalCommandNames.contains(commandName) {
            return .criticalMigration
        }
        return .rawLegacy
    }

    /// Audit helper used by tests and by the app-target factory as a
    /// fail-closed consistency check after construction.
    public static func misboundCommandNames(registrations: [LegacyOffloadRegistration]) -> [String] {
        registrations.compactMap { registration in
            let required = requiredAdapterKind(forCommandName: registration.descriptor.name)
            return registration.adapterKind == required ? nil : registration.descriptor.name
        }.sorted()
    }
}

/// Shared resolver contract for the Objective-C low/medium and critical
/// migration adapters. Input reads may use writable or read-only host backing;
/// output writes fail before invocation on read-only mounts. Guest-image paths
/// fail closed because they are not directly host-openable.
public enum SpecializedOffloadHostPathResolver {
    public static func resolve(
        absoluteGuestPath: String,
        forOutput: Bool,
        mountTable: GuestMountTable
    ) -> String? {
        guard absoluteGuestPath.hasPrefix("/"),
              let resolved = try? mountTable.resolve(absoluteGuestPath) else {
            return nil
        }
        switch resolved {
        case let .hostPath(path, readOnly):
            return forOutput && readOnly ? nil : path
        case .guestImagePath:
            return nil
        }
    }

    public static func resolver(
        for context: OffloadExecutionContext
    ) -> @Sendable (String, Bool) -> String? {
        let mountTable = context.mountTable
        return { absoluteGuestPath, forOutput in
            resolve(
                absoluteGuestPath: absoluteGuestPath,
                forOutput: forOutput,
                mountTable: mountTable
            )
        }
    }
}
