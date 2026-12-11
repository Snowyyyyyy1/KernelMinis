/**
 * [INPUT]: depends only on Foundation and audited facts in OffloadBridge/offload-inventory.csv
 * [OUTPUT]: exports offload risk/capability models, OffloadCommandDescriptor, and the 29-command OffloadCommandCatalog
 * [POS]: data-driven migration inventory for Execution/OffloadBridge; registration and adapters consume it instead of scattered Objective-C register functions
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

public enum OffloadRiskLevel: String, Codable, Equatable, Sendable {
    case low
    case medium
    case high
    case critical
}

/// Migration-relevant capabilities and hazards. `usesRelativePaths`,
/// `requiresSessionContext`, and `requiresPathTranslation` describe the
/// legacy implementation's assumptions; the bridge represents all three
/// explicitly in `OffloadExecutionContext`.
public struct OffloadCommandCapabilities: Equatable, Sendable {
    public var isLongRunning: Bool
    public var requiresBinaryStdio: Bool
    public var usesRelativePaths: Bool
    public var requiresSessionContext: Bool
    public var requiresPathTranslation: Bool
    public var hasLegacyAbortHook: Bool
    public var mayUseTerminal: Bool

    public init(
        isLongRunning: Bool = false,
        requiresBinaryStdio: Bool = false,
        usesRelativePaths: Bool = false,
        requiresSessionContext: Bool = false,
        requiresPathTranslation: Bool = false,
        hasLegacyAbortHook: Bool = false,
        mayUseTerminal: Bool = false
    ) {
        self.isLongRunning = isLongRunning
        self.requiresBinaryStdio = requiresBinaryStdio
        self.usesRelativePaths = usesRelativePaths
        self.requiresSessionContext = requiresSessionContext
        self.requiresPathTranslation = requiresPathTranslation
        self.hasLegacyAbortHook = hasLegacyAbortHook
        self.mayUseTerminal = mayUseTerminal
    }
}

/// Static registration and migration metadata for one guest-visible command.
public struct OffloadCommandDescriptor: Equatable, Sendable {
    public var name: String
    public var legacyImplementation: String
    public var riskLevel: OffloadRiskLevel
    public var capabilities: OffloadCommandCapabilities
    public var cancellationSemantics: String
    public var migrationNotes: String

    public init(
        name: String,
        legacyImplementation: String,
        riskLevel: OffloadRiskLevel,
        capabilities: OffloadCommandCapabilities,
        cancellationSemantics: String,
        migrationNotes: String
    ) {
        self.name = name
        self.legacyImplementation = legacyImplementation
        self.riskLevel = riskLevel
        self.capabilities = capabilities
        self.cancellationSemantics = cancellationSemantics
        self.migrationNotes = migrationNotes
    }
}

/// The exact 29 command names recorded in OffloadBridge/offload-inventory.csv.
/// Ordering is migration priority: critical/high-risk commands are explicit
/// rather than hidden behind kernel registration order.
public enum OffloadCommandCatalog {
    public static let expectedCommandCount = 29

    public static let all: [OffloadCommandDescriptor] = [
        OffloadCommandDescriptor(
            name: "ffmpeg",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/FFmpegOffload.m",
            riskLevel: .critical,
            capabilities: OffloadCommandCapabilities(
                isLongRunning: true,
                requiresBinaryStdio: true,
                usesRelativePaths: true,
                requiresPathTranslation: true,
                hasLegacyAbortHook: true
            ),
            cancellationSemantics: "Legacy abort handler asks FFmpeg to abort; a wedged worker can poison global FFmpeg state.",
            migrationNotes: "Migrate after generic fd adapter; binary-capable streams, positional file paths, relative cwd resolution, and cooperative abort must be tested end to end."
        ),
        OffloadCommandDescriptor(
            name: "apple-calendar",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/CalendarOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; EventKit waits are bounded mainly at 5/30/60 seconds.",
            migrationNotes: "Large EventKit command surface; preserve JSON envelope and bounded waits."
        ),
        OffloadCommandDescriptor(
            name: "apple-location",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/LocationOffload.m",
            riskLevel: .low,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; location/geocode waits are bounded around 5-10 seconds.",
            migrationNotes: "No filesystem paths; useful early migration candidate."
        ),
        OffloadCommandDescriptor(
            name: "apple-weather",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/WeatherOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; weather/location waits are bounded around 30 seconds.",
            migrationNotes: "Network/framework latency; no filesystem paths."
        ),
        OffloadCommandDescriptor(
            name: "apple-vision",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/VisionOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false, usesRelativePaths: true, requiresPathTranslation: true),
            cancellationSemantics: "No cancellation; CPU work runs to completion.",
            migrationNotes: "Positional image paths must be resolved exactly once; legacy code warns against double resolution."
        ),
        OffloadCommandDescriptor(
            name: "apple-open",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/OpenOffload.m",
            riskLevel: .low,
            capabilities: OffloadCommandCapabilities(),
            cancellationSemantics: "No abort hook; UIApplication open completion wait is bounded at 10 seconds.",
            migrationNotes: "URL/settings-only surface; useful early migration candidate."
        ),
        OffloadCommandDescriptor(
            name: "apple-clipboard",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/ClipboardOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(usesRelativePaths: true, requiresPathTranslation: true),
            cancellationSemantics: "No abort hook; normally short file/clipboard operation.",
            migrationNotes: "--image reads/writes binary files while stdio remains JSON/text; relative-path behavior is migration-sensitive."
        ),
        OffloadCommandDescriptor(
            name: "apple-healthkit",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/HealthKitOffload.m",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; HealthKit waits are bounded mainly at 15/30 seconds.",
            migrationNotes: "Very large privacy-sensitive surface; preserve authorization errors and large-output streaming."
        ),
        OffloadCommandDescriptor(
            name: "apple-photos",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/PhotosOffload.m",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: false, usesRelativePaths: true, requiresPathTranslation: true),
            cancellationSemantics: "No true cancellation; PHAsset/PHImage operations are bounded mainly at 10/30/60 seconds.",
            migrationNotes: "Import/export bytes and explicit resolver support guest-absolute, host-absolute, and cwd-relative paths."
        ),
        OffloadCommandDescriptor(
            name: "apple-maps",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/MapsOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; geocode/search/directions waits are bounded around 15-35 seconds.",
            migrationNotes: "Network/framework latency; no filesystem paths."
        ),
        OffloadCommandDescriptor(
            name: "apple-nlp",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/NLPOffload.m",
            riskLevel: .low,
            capabilities: OffloadCommandCapabilities(),
            cancellationSemantics: "No abort hook; normally CPU-bound short analysis.",
            migrationNotes: "Text comes from arguments or stdin; useful stdin compatibility test."
        ),
        OffloadCommandDescriptor(
            name: "apple-alarm",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/AlarmOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; framework waits are bounded around 15-30 seconds.",
            migrationNotes: "Framework operations can block briefly; no filesystem paths."
        ),
        OffloadCommandDescriptor(
            name: "apple-media",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/MediaOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; auth wait is bounded at 30 seconds and control paths include fixed sleeps.",
            migrationNotes: "MediaPlayer/now-playing can block the offload thread; test cancellation abandonment."
        ),
        OffloadCommandDescriptor(
            name: "apple-speak",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/SpeakOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: true),
            cancellationSemantics: "No abort hook; waits up to 60 seconds and timeout does not clearly stop audio.",
            migrationNotes: "Data-dependent speech duration; document incomplete cancellation rather than pretending it is exact."
        ),
        OffloadCommandDescriptor(
            name: "apple-speech",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/SpeechOffload.m",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: true, usesRelativePaths: true, requiresPathTranslation: true),
            cancellationSemantics: "No shell-signal cancellation; authorization and recognition have their own timeouts.",
            migrationNotes: "Microphone/file transcription is inherently long; --source path resolution must use explicit cwd/mounts."
        ),
        OffloadCommandDescriptor(
            name: "apple-device",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/DeviceOffload.m",
            riskLevel: .low,
            capabilities: OffloadCommandCapabilities(),
            cancellationSemantics: "No abort hook; short device-state queries.",
            migrationNotes: "No filesystem or long-running behavior found; useful smoke command."
        ),
        OffloadCommandDescriptor(
            name: "apple-homekit",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/HomeKitOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; HomeKit waits are bounded around 10-15 seconds.",
            migrationNotes: "Accessory/framework operations can block briefly."
        ),
        OffloadCommandDescriptor(
            name: "apple-notification",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/NotificationOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(isLongRunning: false),
            cancellationSemantics: "No abort hook; notification-center waits are mostly bounded at 5 seconds, one at 30 seconds.",
            migrationNotes: "Local notification scheduling/querying can block briefly."
        ),
        OffloadCommandDescriptor(
            name: "apple-player",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/PlayerOffload.m",
            riskLevel: .medium,
            capabilities: OffloadCommandCapabilities(usesRelativePaths: true, requiresPathTranslation: true),
            cancellationSemantics: "Command returns after player creation; playback persists outside the process.",
            migrationNotes: "File path is positional; later stop/pause commands control out-of-process playback."
        ),
        OffloadCommandDescriptor(
            name: "minis-model-use",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/ModelUseOffload.m + ModelUseOffloadBridge.swift",
            riskLevel: .critical,
            capabilities: OffloadCommandCapabilities(
                isLongRunning: true,
                usesRelativePaths: true,
                requiresSessionContext: true,
                requiresPathTranslation: true
            ),
            cancellationSemantics: "No kernel abort hook; bridge has an internal 300s timeout not tied to guest signal cancellation.",
            migrationNotes: "stdin JSON/text, file input/output, per-session output dirs, and guest logical path mapping require explicit session identity."
        ),
        OffloadCommandDescriptor(
            name: "apple-reminders",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/RemindersOffload.m",
            riskLevel: .low,
            capabilities: OffloadCommandCapabilities(),
            cancellationSemantics: "No abort hook; short EventKit reminder operations.",
            migrationNotes: "Small command surface; useful early migration candidate."
        ),
        OffloadCommandDescriptor(
            name: "apple-bluetooth",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/BluetoothOffload.m",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: true),
            cancellationSemantics: "No abort hook; notify can loop indefinitely and shared BLE state is process-wide.",
            migrationNotes: "Scan/connect/notify can occupy a worker indefinitely; cancellation must be considered incomplete."
        ),
        OffloadCommandDescriptor(
            name: "apple-nfc",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/NFCOffload.m",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: true),
            cancellationSemantics: "No abort hook; user-interaction-dependent NFC waits are timeout-bounded.",
            migrationNotes: "Tag scanning can hold a worker while waiting for user interaction."
        ),
        OffloadCommandDescriptor(
            name: "minis-sessions-cli",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/SessionsOffload.m + SessionsOffloadBridge.swift",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: false, usesRelativePaths: true, requiresPathTranslation: true),
            cancellationSemantics: "No abort hook; bridge blocks on semaphores/MainActor and retry can wait up to 30 seconds.",
            migrationNotes: "Attachment paths are host reads; relative paths depend on explicit cwd/mount resolution."
        ),
        OffloadCommandDescriptor(
            name: "minis-scheduled",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/ScheduledOffload.m + ScheduledOffloadBridge.swift",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: false, requiresSessionContext: true),
            cancellationSemantics: "No abort hook; main-actor semaphore handoff is uninterruptible and has no timeout.",
            migrationNotes: "Strongly coupled to legacy thread-local session identity; explicit sessionID is mandatory for migration."
        ),
        OffloadCommandDescriptor(
            name: "minis-browser-use",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/BrowserUseOffload.m + BrowserUseOffloadBridge.swift",
            riskLevel: .critical,
            capabilities: OffloadCommandCapabilities(
                isLongRunning: true,
                usesRelativePaths: true,
                requiresSessionContext: true,
                requiresPathTranslation: true
            ),
            cancellationSemantics: "No kernel abort hook; 90s semaphore timeout invokes cancelAndReclaim by per-invocation token.",
            migrationNotes: "Per-session browser tab pool, artifact output paths, cookies input, and cancellation token must all be explicit."
        ),
        OffloadCommandDescriptor(
            name: "minis-config",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/ConfigOffload.m + ConfigOffloadBridge.swift",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: true, usesRelativePaths: true, requiresSessionContext: true, requiresPathTranslation: true),
            cancellationSemantics: "No kernel abort hook; user confirmation can reject or time out after 30 seconds.",
            migrationNotes: "stdin JSON, optional --file, optional session identity, and interactive confirmation require explicit context and binary-safe stdin."
        ),
        OffloadCommandDescriptor(
            name: "minis-debug",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/DebugOffload.m",
            riskLevel: .high,
            capabilities: OffloadCommandCapabilities(isLongRunning: false, requiresPathTranslation: true),
            cancellationSemantics: "No abort hook; underlying debug RPC/shellExecute cancellation is unknown.",
            migrationNotes: "DEBUG-only RPC surface; relative-path behavior was not fully audited and must stay feature-gated."
        ),
        OffloadCommandDescriptor(
            name: "minis-hangtest",
            legacyImplementation: "OpenMinis/src/ios/NativeOffloads/DebugOffload.m",
            riskLevel: .low,
            capabilities: OffloadCommandCapabilities(isLongRunning: true, hasLegacyAbortHook: true),
            cancellationSemantics: "Legacy abort handler sets an atomic flag; intentional wedge otherwise has a 10 minute safety timeout.",
            migrationNotes: "DEBUG-only cancellation test double; use it to validate guest abort propagation before critical commands."
        ),
    ]

    public static var byName: [String: OffloadCommandDescriptor] {
        Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
    }

    public static func validate() -> Bool {
        all.count == expectedCommandCount && Set(all.map(\.name)).count == expectedCommandCount
    }
}
