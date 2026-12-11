# Offload migration plan

This document maps the 29 audited native offload commands to the bridge migration contract. Facts come from `offload-inventory.csv` (this directory); this file does not modify the legacy implementations.

## Binding model

Each Objective-C implementation keeps its existing handler body. A current-source audit shows all 29 handler functions are declared `static`, and the two abort hooks are also static. They therefore cannot be imported through a bridging header or otherwise referenced safely outside their translation units today. The bridge itself does not depend on worker-specific internals, but production integration needs one small visibility shim outside this worker's ownership: either remove `static` and declare the handler in a header, or add a non-static forwarding function beside the existing body. Neither change alters command behavior. Registration-hook interposition is not an acceptable substitute because the iSH registry implementation remains linked and Mach-O interposition would be fragile.

After that visibility shim exists, integration constructs a `LegacyOffloadBinding` in this shape:

```swift
LegacyOffloadBinding(
    commandName: "apple-device",
    cHandler: device_handler
)
```

For commands with legacy abort hooks (`bool(int)` in the iSH ABI):

```swift
LegacyOffloadBinding(
    commandName: "ffmpeg",
    cHandler: ffmpeg_handler,
    abortHandler: ffmpeg_abort_requested,
    cancellationStrategy: .abortHandlerAndCloseStandardInput
)
```

The Swipterm host-command abort callback drops the guest signal number, so the adapter passes a synthetic `SIGTERM` to legacy abort hooks. This is sufficient for the audited ffmpeg/hangtest hooks because they only use the value for logging, but exact signal-number preservation is impossible through the current public SwiptermKit API.

Register bindings before `LinuxRuntime.boot` prepare completes:

```swift
try await bridge.registerLegacyBindings(bindings)
let registrar = SwiptermOffloadRegistrar(
    bridge: bridge,
    contextProvider: coordinatorProvider
)
for descriptor in await bridge.registeredDescriptors {
    try await coordinator.registerHostCommand(
        named: descriptor.name,
        handler: registrar.makeHandler(commandName: descriptor.name)
    )
}
```

Production registration should fail closed when `OffloadMigrationPlan.missingCommandNames(bindings:)` is non-empty. A staged bring-up may intentionally register a subset, but then missing commands must remain absent rather than falling back to iSH in the same guest.

## Exact command map

| Command | Legacy handler symbol | Risk | Migration notes |
|---|---|---|---|
| `apple-device` | `device_handler` | low | Best first smoke command: short, bounded, no filesystem paths. |
| `apple-location` | `location_handler` | low | Bounded CoreLocation waits; no paths. Validate auth error mapping. |
| `apple-nlp` | `nlp_handler` | low | Exercises text stdin; validates fd pump EOF. |
| `apple-open` | `open_handler` | low | Bounded UIApplication completion; no file paths. |
| `apple-reminders` | `reminders_handler` | low | Small EventKit surface. |
| `minis-hangtest` | `hangtest_handler` | low | DEBUG-only cancellation double; bind `hangtest_abort_requested` in DEBUG and validate abort propagation. |
| `apple-alarm` | `alarm_handler` | medium | Bounded framework waits. |
| `apple-calendar` | `calendar_handler` | medium | Large EventKit surface; validate JSON and date behavior unchanged. |
| `apple-clipboard` | `clipboard_handler` | medium | Binary files for `--image`; relative paths require explicit cwd/mount resolution. |
| `apple-maps` | `maps_handler` | medium | Network/framework latency. |
| `apple-media` | `media_handler` | medium | Fixed sleeps/auth waits; test abandonment behavior honestly. |
| `apple-notification` | `notification_handler` | medium | Mostly bounded notification-center waits. |
| `apple-player` | `player_handler` | medium | Positional file path and out-of-process playback lifecycle. |
| `apple-speak` | `speak_handler` | medium | Timeout may not stop audio; do not claim exact cancellation. |
| `apple-vision` | `vision_handler` | medium | Image paths must be resolved exactly once. |
| `apple-weather` | `weather_handler` | medium | Network/location latency. |
| `apple-homekit` | `homekit_handler` | medium | HomeKit framework waits bounded around 10-15s; main-thread singleton/semaphore initialization needs cancellation-abandonment validation; no filesystem paths. |
| `apple-healthkit` | `healthkit_handler` | high | Privacy-sensitive, very large surface, potentially large JSON output. |
| `apple-photos` | `photos_handler` | high | Byte import/export and three path forms; validate no double translation. |
| `apple-bluetooth` | `bluetooth_handler` | high | Notify can run indefinitely; cooperative cancellation is incomplete. |
| `apple-nfc` | `nfc_handler` | high | User-interaction-dependent session waits. |
| `apple-speech` | `speech_handler` | high | Long recognition and `--source` path resolution. |
| `minis-config` | `config_handler` | high | stdin JSON, optional `--file`, optional session identity, interactive confirmation. |
| `minis-debug` | `debug_handler` | high | DEBUG-only; path/cancellation behavior not fully audited. Keep feature-gated. |
| `minis-scheduled` | `scheduled_handler` | high | Existing implementation depends on thread-local session capture and uninterruptible main-actor semaphore handoff. Explicit session resolver is mandatory. |
| `minis-sessions-cli` | `sessions_handler` | high | Attachment paths and MainActor semaphore behavior. |
| `ffmpeg` | `ffmpeg_handler` | critical | Binary-capable, long-running, cwd-sensitive, global FFmpeg state; bind `ffmpeg_abort_requested` only after fd parity is proven. |
| `minis-browser-use` | `browser_use_handler` | critical | Per-session tab pool/artifacts/cookies and 90s cancellation token; explicit sessionID mandatory. |
| `minis-model-use` | `model_use_handler` | critical | stdin JSON/files, per-session output dirs, 300s internal timeout; explicit sessionID mandatory. |

## Path migration contract

Legacy handlers receive argv strings whose absolute paths were kernel-translated before execution. Swipterm host commands receive original guest argv. Migration adapters must therefore perform resolution explicitly before opening host files:

1. If a path argument is relative, join it lexically to `invocation.context.workingDirectory` and normalize it as a guest path.
2. Match the resulting absolute guest path against `context.mountTable` using longest-prefix matching.
3. Open the file only when the winning entry is `.hostDirectory`.
4. Treat `.guestImage` as not directly host-openable. Use a guest file transfer/RPC handoff or require the command contract to use a host-backed `/var/minis` path.
5. Never apply host-root mapping twice. Audit each positional/option path at the command boundary.

`LegacyFDOffloadAdapter` intentionally does not rewrite argv automatically. Only the command knows which arguments are paths, whether they are input or output, and whether host-absolute legacy paths are already valid.

## Phased migration order

### Phase A — transport proof

Commands: `apple-device`, `apple-location`, `apple-nlp`, `apple-open`, `apple-reminders`, DEBUG `minis-hangtest`.

Validate:

- exact argv order and environment;
- cwd propagation;
- text and binary stdin EOF;
- independent stdout/stderr;
- nonzero exit statuses;
- cancellation token propagation and abort hook behavior.

### Phase B — bounded framework commands

Commands: remaining medium-risk `apple-*` commands.

Validate authorization errors, bounded waits, JSON compatibility, large output streaming, and timeout abandonment where framework operations cannot stop.

### Phase C — path-heavy and session-heavy commands

Commands: `apple-clipboard`, `apple-photos`, `apple-speech`, `apple-player`, `apple-vision`, `minis-sessions-cli`, `minis-config`, `minis-scheduled`.

Validate explicit mount table coverage, guest-image fallback behavior, relative path handling, no double translation, and explicit session routing.

### Phase D — critical long-running commands

Commands: `ffmpeg`, `minis-model-use`, `minis-browser-use`.

Do not migrate these before Phases A-C pass. Required extra validation:

- binary input/output larger than pipe buffers;
- cancellation while work is in progress;
- behavior after abandonment;
- concurrent sessions using the same command;
- no cross-session artifact or tab/model state leakage.

## Required integration tests per command

Every migrated command should have a golden test recording:

1. argv and environment observed by the host handler;
2. cwd value;
3. stdin bytes, including NUL/non-UTF-8 where the command contract permits binary input;
4. stdout bytes and stderr bytes independently;
5. exit status;
6. cancellation behavior and whether it is exact, bounded, or abandonment-only;
7. path fixture behavior when the command accepts paths;
8. session fixture behavior when the command uses session state.

## Removal criteria for legacy transport glue

The fd adapter can be removed for a command only when all are true:

- the command has a Swift-native async handler using binary streams directly;
- cancellation is wired to framework/task cancellation or documented as impossible;
- relative/path arguments use `OffloadExecutionContext` explicitly;
- no Objective-C semaphore/main-thread blocking handoff remains on the invocation path;
- golden output tests match the legacy behavior or deliberate differences are documented.
