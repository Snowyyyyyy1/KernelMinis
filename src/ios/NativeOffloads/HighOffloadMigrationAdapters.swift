/**
 * [INPUT]: depends on OffloadExecutionContext, LegacyFDOffloadAdapter, CLegacyOffloadHandler, and OffloadCommandError from Execution/OffloadBridge
 * [OUTPUT]: exports migration handler factories for high-risk native offloads whose legacy implementations need explicit path or session propagation
 * [POS]: worker-20 adapter layer inside NativeOffloads; reuses Objective-C command implementations without depending on iSH thread-local identity or process cwd
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Darwin
import Foundation

/// Shared argv and explicit-path helpers for the high-risk offload adapters.
/// These helpers intentionally operate before the legacy C handler runs: the
/// handler receives the same fd ABI, while hidden override arguments carry the
/// already-resolved host backing paths needed by that specific command.
enum HighOffloadMigrationSupport {
    static func invokeLegacy(
        _ cHandler: CLegacyOffloadHandler,
        commandName: String,
        arguments: [String],
        stdinFD: Int32,
        stdoutFD: Int32,
        stderrFD: Int32
    ) throws -> Int32 {
        try withCArguments([commandName] + arguments) { argc, argv in
            cHandler(argc, argv, stdinFD, stdoutFD, stderrFD)
        }
    }

    static func withCArguments<Result>(
        _ arguments: [String],
        _ body: (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) throws -> Result
    ) throws -> Result {
        var allocated: [UnsafeMutablePointer<CChar>] = []
        allocated.reserveCapacity(arguments.count)
        defer {
            for pointer in allocated { free(pointer) }
        }
        for argument in arguments {
            guard let pointer = strdup(argument) else {
                throw OffloadCommandError(code: "argv_allocation_failed", message: "failed to allocate legacy argv", exitStatus: 1)
            }
            allocated.append(pointer)
        }
        var pointers: [UnsafeMutablePointer<CChar>?] = allocated.map { Optional($0) } + [nil]
        return try pointers.withUnsafeMutableBufferPointer { buffer in
            try body(Int32(arguments.count), buffer.baseAddress)
        }
    }

    /// Match NativeOffloadUtils' legacy subcommand scan, including its
    /// assumption that a long option followed by a non-dash token consumes it.
    static func legacySubcommand(arguments: [String]) -> String? {
        var index = 0
        while index < arguments.count {
            let value = arguments[index]
            if value.hasPrefix("-") {
                if value.hasPrefix("--"), index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            return value
        }
        return nil
    }

    /// Match noff_positional_args: the first non-option token is the
    /// subcommand and is not included in the returned positional list.
    static func legacyPositionals(arguments: [String]) -> [String] {
        var output: [String] = []
        var foundSubcommand = false
        var index = 0
        while index < arguments.count {
            let value = arguments[index]
            if value.hasPrefix("-") {
                if value.hasPrefix("--"), index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            if !foundSubcommand {
                foundSubcommand = true
            } else {
                output.append(value)
            }
            index += 1
        }
        return output
    }

    static func value(for option: String, in arguments: [String]) -> String? {
        guard arguments.count > 1 else { return nil }
        for index in 0..<(arguments.count - 1) where arguments[index] == option {
            return arguments[index + 1]
        }
        return nil
    }

    /// Remove migration-private key/value pairs supplied by a caller so the
    /// adapter remains the only writer of these seams.
    static func strippingValueOptions(_ names: Set<String>, from arguments: [String]) -> [String] {
        var output: [String] = []
        var index = 0
        while index < arguments.count {
            if names.contains(arguments[index]) {
                index += index + 1 < arguments.count ? 2 : 1
                continue
            }
            output.append(arguments[index])
            index += 1
        }
        return output
    }

    /// Resolve a user input path through the explicit invocation context. A
    /// host-absolute path that already exists is kept byte-for-byte, matching
    /// the legacy kernel translation idempotence rule; otherwise the path is
    /// interpreted as a guest path relative to the explicit guest cwd.
    static func hostInputPath(_ path: String, context: OffloadExecutionContext) throws -> String {
        let candidate = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else {
            throw OffloadCommandError.invalidArguments("empty filesystem path")
        }
        if candidate.hasPrefix("/"), access(candidate, F_OK) == 0 {
            return candidate
        }
        switch try context.resolveGuestPath(candidate) {
        case let .hostPath(hostPath, _):
            return hostPath
        case let .guestImagePath(guestPath):
            throw OffloadCommandError.notAvailable("path is inside the guest root image and is not host-openable: \(guestPath)")
        }
    }

    /// Resolve an output path or directory. Writes are rejected before the
    /// legacy implementation starts when the winning mount is read-only.
    static func hostOutputPath(_ path: String, context: OffloadExecutionContext) throws -> String {
        switch try context.resolveGuestPath(path) {
        case let .hostPath(hostPath, readOnly):
            if readOnly {
                throw OffloadCommandError(code: "read_only_mount", message: "host-backed mount is read-only: \(path)", exitStatus: 1)
            }
            return hostPath
        case let .guestImagePath(guestPath):
            throw OffloadCommandError.notAvailable("path is inside the guest root image and is not host-openable: \(guestPath)")
        }
    }
}

public enum PhotosOffloadMigrationAdapter {
    private static let hiddenOptions: Set<String> = [
        "--minis-host-input-path",
        "--minis-host-paths",
        "--minis-host-offloads-dir",
    ]

    public static func makeHandler(cHandler: @escaping CLegacyOffloadHandler) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let rewritten = try rewrite(arguments: invocation.arguments, context: invocation.context)
            return try HighOffloadMigrationSupport.invokeLegacy(
                cHandler,
                commandName: invocation.commandName,
                arguments: rewritten,
                stdinFD: invocation.stdinFD,
                stdoutFD: invocation.stdoutFD,
                stderrFD: invocation.stderrFD
            )
        }, cancellationStrategy: .closeStandardInput)
    }

    static func rewrite(arguments: [String], context: OffloadExecutionContext) throws -> [String] {
        var output = HighOffloadMigrationSupport.strippingValueOptions(hiddenOptions, from: arguments)
        switch HighOffloadMigrationSupport.legacySubcommand(arguments: arguments) {
        case "import", "save":
            let input = HighOffloadMigrationSupport.value(for: "--path", in: output)
                ?? HighOffloadMigrationSupport.legacyPositionals(arguments: output).first
            if let input, !input.isEmpty {
                output += ["--minis-host-input-path", try HighOffloadMigrationSupport.hostInputPath(input, context: context)]
            }
        case "add-to-album":
            if let rawPaths = HighOffloadMigrationSupport.value(for: "--paths", in: output) {
                let resolved = try rawPaths.split(separator: ",", omittingEmptySubsequences: false).compactMap { raw -> String? in
                    let item = raw.trimmingCharacters(in: .whitespaces)
                    guard !item.isEmpty else { return nil }
                    return try HighOffloadMigrationSupport.hostInputPath(item, context: context)
                }
                if !resolved.isEmpty {
                    output += ["--minis-host-paths", resolved.joined(separator: ",")]
                }
            }
        case "export":
            let hostDirectory = try HighOffloadMigrationSupport.hostOutputPath("/var/minis/offloads", context: context)
            output += ["--minis-host-offloads-dir", hostDirectory]
        default:
            break
        }
        return output
    }
}

public enum SpeechOffloadMigrationAdapter {
    private static let hiddenOptions: Set<String> = ["--minis-host-source-path"]

    public static func makeHandler(cHandler: @escaping CLegacyOffloadHandler) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let rewritten = try rewrite(arguments: invocation.arguments, context: invocation.context)
            return try HighOffloadMigrationSupport.invokeLegacy(
                cHandler,
                commandName: invocation.commandName,
                arguments: rewritten,
                stdinFD: invocation.stdinFD,
                stdoutFD: invocation.stdoutFD,
                stderrFD: invocation.stderrFD
            )
        }, cancellationStrategy: .closeStandardInput)
    }

    static func rewrite(arguments: [String], context: OffloadExecutionContext) throws -> [String] {
        var output = HighOffloadMigrationSupport.strippingValueOptions(hiddenOptions, from: arguments)
        guard HighOffloadMigrationSupport.legacySubcommand(arguments: arguments) == "transcribe",
              let source = HighOffloadMigrationSupport.value(for: "--source", in: output) else {
            return output
        }
        let normalized = source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nonPathTokens: Set<String> = ["", "mic", "system-mic", "system_mic", "microphone", "audio-file", "audio_file"]
        guard !nonPathTokens.contains(normalized) else { return output }
        output += ["--minis-host-source-path", try HighOffloadMigrationSupport.hostInputPath(source, context: context)]
        return output
    }
}

public enum SessionsOffloadMigrationAdapter {
    public static func makeHandler(cHandler: @escaping CLegacyOffloadHandler) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let rewritten = try rewrite(arguments: invocation.arguments, context: invocation.context)
            return try HighOffloadMigrationSupport.invokeLegacy(
                cHandler,
                commandName: invocation.commandName,
                arguments: rewritten,
                stdinFD: invocation.stdinFD,
                stdoutFD: invocation.stdoutFD,
                stderrFD: invocation.stderrFD
            )
        }, cancellationStrategy: .closeStandardInput)
    }

    /// Resolve every repeated --attach value in place. The logical target
    /// session is deliberately not inferred: omitting --session means "create
    /// a new session" in the existing CLI contract.
    static func rewrite(arguments: [String], context: OffloadExecutionContext) throws -> [String] {
        guard let subcommand = HighOffloadMigrationSupport.legacySubcommand(arguments: arguments),
              subcommand == "send" || subcommand == "retry" else {
            return arguments
        }
        var output = arguments
        guard output.count > 1 else { return output }
        for index in 0..<(output.count - 1) where output[index] == "--attach" {
            output[index + 1] = try HighOffloadMigrationSupport.hostInputPath(output[index + 1], context: context)
        }
        return output
    }
}

public enum ConfigOffloadMigrationAdapter {
    private static let hiddenOptions: Set<String> = [
        "--minis-host-file-path",
        "--minis-context-session-id",
    ]

    public static func makeHandler(cHandler: @escaping CLegacyOffloadHandler) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let rewritten = try rewrite(arguments: invocation.arguments, context: invocation.context)
            return try HighOffloadMigrationSupport.invokeLegacy(
                cHandler,
                commandName: invocation.commandName,
                arguments: rewritten,
                stdinFD: invocation.stdinFD,
                stdoutFD: invocation.stdoutFD,
                stderrFD: invocation.stderrFD
            )
        }, cancellationStrategy: .closeStandardInput)
    }

    static func rewrite(arguments: [String], context: OffloadExecutionContext) throws -> [String] {
        var output = HighOffloadMigrationSupport.strippingValueOptions(hiddenOptions, from: arguments)
        if let sessionID = context.sessionID,
           HighOffloadMigrationSupport.value(for: "--session", in: output) == nil {
            output += ["--minis-context-session-id", sessionID]
        }
        let subcommand = HighOffloadMigrationSupport.legacySubcommand(arguments: arguments)
        if subcommand == "set" || subcommand == "add",
           let file = HighOffloadMigrationSupport.value(for: "--file", in: output) {
            output += ["--minis-host-file-path", try HighOffloadMigrationSupport.hostInputPath(file, context: context)]
        }
        return output
    }
}

public enum ScheduledOffloadMigrationAdapter {
    private static let hiddenOptions: Set<String> = [
        "--minis-context-session-id",
        "--minis-context-session-source",
    ]

    public static func makeHandler(cHandler: @escaping CLegacyOffloadHandler) -> LegacyFDOffloadAdapter {
        LegacyFDOffloadAdapter(swiftHandler: { invocation in
            let rewritten = try rewrite(arguments: invocation.arguments, context: invocation.context)
            return try HighOffloadMigrationSupport.invokeLegacy(
                cHandler,
                commandName: invocation.commandName,
                arguments: rewritten,
                stdinFD: invocation.stdinFD,
                stdoutFD: invocation.stdoutFD,
                stderrFD: invocation.stderrFD
            )
        }, cancellationStrategy: .closeStandardInput)
    }

    /// Always mark the caller source as explicit, including when sessionID is
    /// nil. That prevents the legacy process-wide mounted-session fallback
    /// from reappearing in the Swipterm path.
    static func rewrite(arguments: [String], context: OffloadExecutionContext) throws -> [String] {
        var output = HighOffloadMigrationSupport.strippingValueOptions(hiddenOptions, from: arguments)
        output += ["--minis-context-session-source", "execution_context"]
        if let sessionID = context.sessionID {
            output += ["--minis-context-session-id", sessionID]
        }
        return output
    }
}
