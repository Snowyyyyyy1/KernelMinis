/**
 * [INPUT]: depends on Foundation and the invocation/error vocabulary of Execution/OffloadBridge
 * [OUTPUT]: exports OffloadCommandError, OffloadBridgeError, MappedOffloadError, and OffloadErrorMapper
 * [POS]: deterministic error-to-exit-status and stderr mapping for Execution/OffloadBridge; keeps transport errors distinct from command JSON contracts
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Command-level error that handlers can throw when they need an exact exit
/// status. Business commands that already emit JSON envelopes should continue
/// doing so; this type is for migration glue and failures before that contract
/// can run.
public struct OffloadCommandError: Error, Equatable, Sendable {
    public var code: String
    public var message: String
    public var exitStatus: Int32

    public init(code: String, message: String, exitStatus: Int32 = 1) {
        self.code = code
        self.message = message
        self.exitStatus = exitStatus
    }

    public static func invalidArguments(_ message: String) -> OffloadCommandError {
        OffloadCommandError(code: "invalid_args", message: message, exitStatus: 2)
    }

    public static func authorizationDenied(_ message: String) -> OffloadCommandError {
        OffloadCommandError(code: "authorization_denied", message: message, exitStatus: 3)
    }

    public static func notAvailable(_ message: String) -> OffloadCommandError {
        OffloadCommandError(code: "not_available", message: message, exitStatus: 4)
    }
}

public enum OffloadBridgeError: Error, Equatable, Sendable {
    case duplicateCommand(String)
    case unknownCommand(String)
    case invalidRegistration(String)
    case transport(String)
}

public struct MappedOffloadError: Equatable, Sendable {
    public var status: Int32
    public var message: String
    public var code: String

    public init(status: Int32, message: String, code: String) {
        self.status = status
        self.message = message
        self.code = code
    }

    public var stderrLine: String {
        "\(message)\n"
    }
}

public enum OffloadErrorMapper {
    public static func map(_ error: any Error, commandName: String) -> MappedOffloadError {
        if let commandError = error as? OffloadCommandError {
            return MappedOffloadError(
                status: commandError.exitStatus,
                message: "\(commandName): \(commandError.message)",
                code: commandError.code
            )
        }
        if let bridgeError = error as? OffloadBridgeError {
            switch bridgeError {
            case let .unknownCommand(name):
                return MappedOffloadError(status: 127, message: "\(name): command not registered", code: "command_not_found")
            case let .duplicateCommand(name):
                return MappedOffloadError(status: 1, message: "\(name): duplicate command registration", code: "duplicate_registration")
            case let .invalidRegistration(message),
                 let .transport(message):
                return MappedOffloadError(status: 1, message: "\(commandName): \(message)", code: "bridge_error")
            }
        }
        if let pathError = error as? OffloadPathTranslationError {
            switch pathError {
            case let .relativePathWithoutWorkingDirectory(path):
                return MappedOffloadError(status: 1, message: "\(commandName): cannot resolve relative path without a working directory: \(path)", code: "path_translation")
            case let .pathEscapesGuestRoot(path):
                return MappedOffloadError(status: 1, message: "\(commandName): path escapes guest root: \(path)", code: "path_translation")
            case let .noMountBacking(path):
                return MappedOffloadError(status: 1, message: "\(commandName): path has no host-backed mount: \(path)", code: "path_translation")
            }
        }
        if error is CancellationError {
            return MappedOffloadError(status: 130, message: "\(commandName): cancelled", code: "cancelled")
        }
        return MappedOffloadError(status: 1, message: "\(commandName): \(error.localizedDescription)", code: "internal_error")
    }

    public static func write(_ mapped: MappedOffloadError, to stderr: any OffloadBinaryOutputStream) async {
        try? await stderr.writeUTF8(mapped.stderrLine)
    }
}
