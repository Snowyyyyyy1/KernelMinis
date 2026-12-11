/**
 * [INPUT]: depends on Foundation, Objective-C runtime lookup, LegacyOffloadBinding, and the offload command catalog
 * [OUTPUT]: exports MinisLegacyOffloadBindingRegistry and LegacyOffloadBindingFactory
 * [POS]: ABI capture and binding construction seam in src/ios/Execution; Objective-C registration factory supplies legacy handler function pointers without requiring a bridging-header rewrite
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

public enum LegacyOffloadRegistrationError: Error, Equatable, Sendable, LocalizedError {
    case captureAlreadyActive
    case captureFailed([String])
    case registrationFactoryUnavailable
    case registrationFactoryRejected
    case invalidHandlerAddress(String)
    case missingCommands([String])

    public var errorDescription: String? {
        switch self {
        case .captureAlreadyActive:
            return "Legacy offload registration capture is already active."
        case let .captureFailed(errors):
            return "Legacy offload registration capture failed: \(errors.joined(separator: "; "))."
        case .registrationFactoryUnavailable:
            return "MinisLegacyOffloadRegistrationFactory is not linked into the app target."
        case .registrationFactoryRejected:
            return "MinisLegacyOffloadRegistrationFactory did not accept the registration request."
        case let .invalidHandlerAddress(command):
            return "Legacy offload command '\(command)' has an invalid handler address."
        case let .missingCommands(names):
            return "Legacy offload registration is missing commands: \(names.joined(separator: ", "))."
        }
    }
}

/// Objective-C-facing capture registry. Function pointers cross as raw object
/// addresses because Swift/Objective-C generated headers cannot express the
/// legacy argc/argv/fd C function type. On the supported Darwin arm64 ABI a C
/// function pointer and void pointer have the same representation; conversion
/// back is centralized here rather than scattered through offload code.
@objc(MinisLegacyOffloadBindingRegistry)
public final class MinisLegacyOffloadBindingRegistry: NSObject {
    struct RawRegistration {
        let commandName: String
        let handlerAddress: UInt
        let abortHandlerAddress: UInt
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var captureActive = false
    nonisolated(unsafe) private static var registrations: [RawRegistration] = []
    nonisolated(unsafe) private static var errors: [String] = []

    @objc public class func isCaptureActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return captureActive
    }

    @objc(registerCommand:handler:abortHandler:)
    public class func registerCommand(
        _ commandName: String,
        handler: UnsafeMutableRawPointer,
        abortHandler: UnsafeMutableRawPointer?
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard captureActive else {
            errors.append("\(commandName): registration outside an active capture")
            return
        }
        guard OffloadCommandCatalog.byName[commandName] != nil else {
            errors.append("\(commandName): unknown command in migration catalog")
            return
        }
        guard !registrations.contains(where: { $0.commandName == commandName }) else {
            errors.append("\(commandName): duplicate registration")
            return
        }
        registrations.append(RawRegistration(
            commandName: commandName,
            handlerAddress: UInt(bitPattern: handler),
            abortHandlerAddress: abortHandler.map { UInt(bitPattern: $0) } ?? 0
        ))
    }

    static func capture(_ body: () throws -> Void) throws -> [RawRegistration] {
        lock.lock()
        guard !captureActive else {
            lock.unlock()
            throw LegacyOffloadRegistrationError.captureAlreadyActive
        }
        captureActive = true
        registrations = []
        errors = []
        lock.unlock()

        var bodyError: Error?
        do {
            try body()
        } catch {
            bodyError = error
        }

        lock.lock()
        let captured = registrations
        let captureErrors = errors
        captureActive = false
        registrations = []
        errors = []
        lock.unlock()

        if let bodyError { throw bodyError }
        if !captureErrors.isEmpty {
            throw LegacyOffloadRegistrationError.captureFailed(captureErrors)
        }
        return captured
    }
}

public enum LegacyOffloadBindingFactory {
    /// Invoke the target-linked Objective-C factory and convert its raw ABI
    /// registrations into catalog-backed Swift bindings. The runtime lookup is
    /// deliberate: it makes missing target membership a precise integration
    /// error instead of requiring edits to MinisApp-Bridging-Header.h, which is
    /// outside the execution worker's ownership.
    public static func captureCatalogBindings() throws -> [LegacyOffloadBinding] {
        let raw = try MinisLegacyOffloadBindingRegistry.capture {
            try invokeObjectiveCFactory()
        }
        return try raw.map { registration in
            guard let handlerPointer = UnsafeMutableRawPointer(bitPattern: registration.handlerAddress) else {
                throw LegacyOffloadRegistrationError.invalidHandlerAddress(registration.commandName)
            }
            let abortPointer = registration.abortHandlerAddress == 0
                ? nil
                : UnsafeMutableRawPointer(bitPattern: registration.abortHandlerAddress)
            guard registration.abortHandlerAddress == 0 || abortPointer != nil else {
                throw LegacyOffloadRegistrationError.invalidHandlerAddress(registration.commandName)
            }
            guard let binding = LegacyOffloadBinding(
                commandName: registration.commandName,
                cHandler: unsafeBitCast(handlerPointer, to: CLegacyOffloadHandler.self),
                abortHandler: abortPointer.map { unsafeBitCast($0, to: CLegacyOffloadAbortHandler.self) }
            ) else {
                throw LegacyOffloadRegistrationError.captureFailed(["\(registration.commandName): missing catalog descriptor"])
            }
            return binding
        }
    }

    private static func invokeObjectiveCFactory() throws {
        guard let factory = NSClassFromString("MinisLegacyOffloadRegistrationFactory") as? NSObject.Type else {
            throw LegacyOffloadRegistrationError.registrationFactoryUnavailable
        }
        let selector = NSSelectorFromString("registerAllAndReturnCount")
        guard factory.responds(to: selector),
              let result = factory.perform(selector)?.takeUnretainedValue() as? NSNumber,
              result.intValue > 0 else {
            throw LegacyOffloadRegistrationError.registrationFactoryRejected
        }
    }
}
