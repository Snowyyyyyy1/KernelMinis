/**
 * [INPUT]: depends on Foundation and the backend-independent execution facade
 * [OUTPUT]: exports LegacyISHCommandResult and LegacyISHExecutionAdapter
 * [POS]: compatibility adapter in OpenMinis/Execution that preserves ISHExecutionCoordinator shell_execute result/callback semantics over the new backend
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Value shape currently consumed by shell_execute callers. Keep it separate
/// from `ISHCommandResult` until the app target migration so both types can
/// coexist while callers are moved one at a time.
public struct LegacyISHCommandResult: Equatable, Sendable {
    public var output: String
    public var exitCode: Int

    public init(output: String, exitCode: Int) {
        self.output = output
        self.exitCode = exitCode
    }
}

/// Compatibility adapter over any `MinisExecutionBackend`. It preserves the
/// important public semantics of `ISHExecutionCoordinator.execute`:
/// independent concurrent commands, merged line callbacks, positive PID-like
/// callback value while running, merged stdout/stderr text, nonzero-exit
/// annotation, empty-output placeholder, timeout partial output, and the
/// stop-abandon notice. It does not preserve the implementation accidents of
/// fakefs, fs_context thread-locals, or a shared static mount owner.
///
/// TODO(execution-integration): construct this adapter with EnvVarStore as
/// the environment provider when wiring the app target. The core package must
/// not read the Keychain-backed store directly.
/// TODO(execution-integration): AIChatViewModel currently assumes line
/// callbacks are already on the main queue. Either hop there in the caller or
/// install a small MainActor adapter when replacing ISHExecutionCoordinator;
/// this backend-independent package deliberately does not impose UI affinity.
public struct LegacyISHExecutionAdapter: Sendable {
    public static let partialOutputCharacterLimit = 256_000

    private let backend: any MinisExecutionBackend
    private let environmentProvider: @Sendable () -> [String: String]
    private let defaultTimeout: TimeInterval
    private let stopAbandonGrace: TimeInterval

    public init(
        backend: any MinisExecutionBackend,
        environmentProvider: @escaping @Sendable () -> [String: String] = { [:] },
        defaultTimeout: TimeInterval = 300,
        stopAbandonGrace: TimeInterval = 3
    ) {
        self.backend = backend
        self.environmentProvider = environmentProvider
        self.defaultTimeout = defaultTimeout
        self.stopAbandonGrace = stopAbandonGrace
    }

    /// Compatibility form of `ISHExecutionCoordinator.execute`. The extra
    /// workingDirectory/environment parameters have defaults so existing call
    /// shapes still compile, but new callers should pass them explicitly.
    public func execute(
        sessionId: String,
        command: String,
        timeout: TimeInterval?,
        ownerId: String? = nil,
        workingDirectory: String = "/root",
        environment: [String: String]? = nil,
        lineCallback: @escaping @Sendable (String) -> Void,
        pidCallback: @escaping @Sendable (Int32) -> Void
    ) async throws -> LegacyISHCommandResult {
        let effectiveTimeout = timeout ?? defaultTimeout
        var mergedEnvironment = environmentProvider()
        if let environment {
            for (name, value) in environment {
                mergedEnvironment[name] = value
            }
        }
        let context = ExecutionContext(
            sessionID: sessionId,
            ownerID: ownerId,
            workingDirectory: workingDirectory,
            environment: mergedEnvironment
        )
        let request = ExecutionRequest(
            context: context,
            command: .shell(command),
            stdin: .none,
            timeout: effectiveTimeout
        )

        let lines = MergedLineCallback(callback: lineCallback)
        let result = try await backend.run(request) { event in
            switch event {
            case let .started(handle):
                pidCallback(handle.compatibilityProcessID)
            case let .stdout(data), let .stderr(data):
                lines.append(data)
            }
        }
        lines.finish()

        let output = compatibilityOutput(for: result, timeout: effectiveTimeout)
        if case .timedOut = result.termination {
            pidCallback(0)
        }
        if case .abandonedAfterStop = result.termination {
            pidCallback(0)
        }
        return LegacyISHCommandResult(output: output, exitCode: result.exitCode)
    }

    /// Stop compatibility helper mirroring the owner-aware selection rule.
    /// It remains dispatch-only; callers must not await it as proof of exit.
    @discardableResult
    public func stopAll(sessionId: String? = nil, ownerId: String? = nil) -> Int {
        backend.interrupt(sessionID: sessionId, ownerID: ownerId)
    }

    private func compatibilityOutput(for result: ExecutionResult, timeout: TimeInterval) -> String {
        switch result.termination {
        case .timedOut:
            let notice = "[Command timed out after \(Int(timeout))s"
            return outputEndingWith(
                result.mergedText,
                notice: notice + " — above is partial output captured before the timeout]",
                emptyNotice: notice + " with no output captured]"
            )
        case .abandonedAfterStop:
            let notice = "[Stopped by user. The command did not exit within \(Int(stopAbandonGrace))s of the stop signal - it is probably blocked in file I/O (for example an iCloud folder waiting to sync) - so Minis stopped waiting for it.]"
            return outputEndingWith(result.mergedText, notice: notice, emptyNotice: notice)
        case .exited, .signaled, .stopped:
            var output = result.mergedText
            if result.exitCode != 0 && !output.contains("exit code") {
                output += "\n(exit code: \(result.exitCode))"
            }
            if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                output = "(command completed with no output)"
            }
            return output
        }
    }

    /// Match the legacy timeout mirror: keep the newest text, say that older
    /// output was dropped above the kept tail, and put the termination notice
    /// after everything the command printed.
    private func outputEndingWith(_ text: String, notice: String, emptyNotice: String) -> String {
        guard !text.isEmpty else { return emptyNotice }
        let tail = tailPreserving(text, limit: Self.partialOutputCharacterLimit)
        let kept = tail.truncated
            ? "[Earlier output beyond the last \(Self.partialOutputCharacterLimit) chars was dropped]\n\n" + tail.text
            : tail.text
        return kept + "\n\n" + notice
    }

    private func tailPreserving(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        return (String(text.suffix(limit)), true)
    }
}
