# OffloadBridge architecture

`OffloadBridge` is the transport-neutral bridge for moving OpenMinis's 29 native offload commands from the iSH execve interceptor to SwiptermKit `LinuxRuntime.registerCommand`. It defines the public contract; it does not edit existing offload implementations and does not depend on facade-core internals.

This is an integration design and implementation scaffold, not a statement of affiliation with or endorsement by the Swipterm project.

## Scope and non-goals

In scope:

- explicit `OffloadExecutionContext`;
- binary-safe stdin/stdout/stderr protocols;
- registration and invocation routing for cataloged command names;
- cancellation, timeout, and abandonment semantics;
- deterministic infrastructure error mapping;
- a synchronous fd compatibility adapter for existing `int handler(argc, argv, stdin, stdout, stderr)` implementations;
- a SwiptermKit public-API adapter compiled only when `canImport(SwiptermKit)`;
- catalog-driven migration metadata for all 29 audited commands.

Out of scope:

- changes to `src/ios/NativeOffloads/*` business logic;
- changes to shared callers or UI;
- changes to facade-core owned by another implementation worker;
- rootfs migration;
- guest process spawn pipe implementation;
- unblocking Apple framework operations that are not cancellable today.

## File map

| File | Role |
|---|---|
| `ExecutionContext.swift` | explicit session/owner/cwd/environment/mount-table model and lexical guest-path translation |
| `BinaryIO.swift` | binary stream protocols, memory implementations, copy helper |
| `Cancellation.swift` | thread-safe cooperative cancellation token |
| `CommandCatalog.swift` | exact 29-command inventory, risks, capabilities, migration notes |
| `Invocation.swift` | transport-neutral invocation/result/handler vocabulary |
| `ErrorMapping.swift` | command/bridge/path error to exit-status and stderr mapping |
| `OffloadBridge.swift` | actor registry, invocation router, inflight tracking, timeout/cancellation supervisor |
| `LegacyFDAdapter.swift` | pipe-pump adapter for legacy synchronous fd handlers |
| `MigrationAdapters.swift` | catalog-backed binding factory and bulk registration helper |
| `ExecutionContextProvider.swift` | public facade integration seam |
| `SwiptermAdapter.swift` | conditional SwiptermKit adapter for `registerCommand` |
| `Package.swift` / `Validation/main.swift` / `Validation/check_audit_parity.py` | standalone compile, behavior, and audit-parity validation harness |
| `MIGRATION.md` | command-by-command migration plan and integration contract |

## Runtime shape

```text
guest /run/host-bin/<command>
        │ SwiptermKit public host-command RPC
        ▼
SwiptermOffloadRegistrar
        │ adapts arguments/env/cwd/pipes/tty
        ▼
OffloadInvocation + explicit OffloadExecutionContext
        │
        ▼
OffloadCommandBridge (actor)
        ├─ route by command name
        ├─ track inflight invocation/session/owner
        ├─ race handler vs timeout vs cancellation
        └─ return deterministic status/termination
        │
        ▼
OffloadCommandHandler
        ├─ Swift-native async handler, or
        └─ LegacyFDOffloadAdapter
             ├─ invocation stdin  → legacy stdin fd
             ├─ legacy stdout fd → invocation stdout
             └─ legacy stderr fd → invocation stderr
```

## Explicit execution context

`OffloadExecutionContext` carries:

- `invocationID`;
- optional `sessionID` and `ownerID`;
- transitional `filesystemRoutingToken` for compatibility evidence only;
- guest `workingDirectory`;
- guest environment;
- explicit `GuestMountTable`;
- timeout and cancellation grace (bridge defaults can supply either value when the context leaves it nil);
- request timestamp.

The bridge never reads `noff_current_fs_context()` and never uses thread-local identity. The transitional provider may read `MINIS_SESSION_ID`, `MINIS_OWNER_ID`, and `MINIS_FS_CONTEXT` from guest environment as a first migration step, but production facade code should provide session identity directly through `OffloadExecutionContextProviding`.

`GuestMountTable` is a longest-prefix table. It distinguishes host-backed directories from paths inside the guest image. Relative paths are first made guest-absolute with the invocation cwd, then translated. Host-backed results carry the mount `readOnly` flag so command shims can reject writes before opening a file. The resolver is lexical and does not resolve symlinks.

## Binary stdio contract

`OffloadBinaryInputStream.read()` returns `Data` chunks and `nil` at EOF. `OffloadBinaryOutputStream.write(Data)` completes only after the downstream accepts every byte. Neither API uses `String`; NUL and non-UTF-8 bytes are valid.

The legacy fd adapter uses three pipe pairs and independent pump tasks. Handler-owned fd ends remain blocking file descriptors, preserving legacy behavior. Bridge-owned ends are nonblocking and polled, preserving backpressure and allowing close/cancellation to wake pumps.

EOF ordering is deliberate:

1. the stdin pump closes the host stdin writer when invocation stdin reaches EOF;
2. the legacy handler returns;
3. the adapter closes handler-owned stdout/stderr write ends;
4. the adapter closes and cancels the stdin pump without waiting behind a producer that never reaches EOF;
5. stdout/stderr pumps drain to EOF;
6. the command status is returned.

Invocation stdout/stderr themselves are not closed by the adapter. SwiptermKit owns final invocation pipe closure after `registerCommand` finishes.

## Cancellation and timeout semantics

Cancellation is deliberately split into request and wait:

- `cancelInvocation`, `cancelMatching`, `cancelSession`, `cancelOwner`, `cancelAll`, guest abort, or facade task cancellation flips `OffloadCancellationToken`; `cancelMatching` treats nil session/owner values as wildcards and requires supplied values to match;
- the bridge also cancels the Swift handler task so `Task.sleep` and cancellation-aware async code can stop;
- legacy migration adapters can invoke a command abort hook and close the host stdin pipe according to `LegacyFDCancellationStrategy`;
- the bridge waits up to `context.cancellationGrace ?? bridge.defaultCancellationGrace` (default 3 seconds);
- if the handler exits within grace, cancellation/timeout still wins deterministically;
- if it does not exit, the caller receives an abandoned result rather than blocking behind a wedged framework call.

Exit statuses:

| Condition | Status | Termination |
|---|---:|---|
| handler completes normally before interruption | handler status | `.completed` |
| cancellation wins, handler exits inside grace | 130 | `.cancelled(reason)` |
| cancellation wins, handler does not exit inside grace | 130 | `.abandoned(reason)` |
| timeout wins, handler exits inside grace | 124 | `.timedOut` |
| timeout wins, handler does not exit inside grace | 124 | `.abandoned(.timeout)` |
| unregistered command | 127 | `.completed` |
| `OffloadCommandError` | exact error status | `.completed` |

These statuses are migration semantics, not a claim that every current offload can honor cancellation. Commands such as `apple-bluetooth` notify mode, NFC user waits, speech synthesis, and main-actor semaphore handoffs may still abandon. The inflight record remains until the abandoned handler eventually finishes, then is removed.

## Error mapping

Infrastructure errors are plain stderr lines because they occur outside a command's JSON envelope contract:

- `OffloadCommandError.invalidArguments` → exit 2;
- `authorizationDenied` → exit 3;
- `notAvailable` → exit 4;
- unknown command → exit 127;
- path translation failure → exit 1 with `path_translation` diagnostics;
- cancellation error → exit 130;
- unexpected errors → exit 1.

Existing command implementations that already emit `{ok:false,...}` JSON should continue to own their business-error format. The mapper is only for bridge/transport failures and pre-contract migration glue.

## SwiptermKit integration contract


Current-source visibility constraint: all 29 legacy handler functions are `static` in their Objective-C translation units. The bridge can adapt the exact ABI, but production integration still needs a tiny visibility shim (remove `static` plus declare, or add a non-static forwarder) outside this worker's ownership. Command bodies do not need migration edits for that shim.

`SwiptermOffloadRegistrar` uses only public SwiptermKit API:

- `LinuxRuntime.registerCommand(named:handler:)`;
- `HostCommandInvocation.arguments/environment/workingDirectory`;
- `standardInput/standardOutput/standardError`;
- `enableRawTerminal()` and `terminalResizes`.

Integration requirements:

1. Build a bridge and register command handlers before boot.
2. Register commands inside `LinuxRuntime.boot(..., prepare:)` so `/run/host-bin` stubs exist before init.
3. Programmatic guest spawns must set PATH explicitly to:
   `/run/host-bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin`.
4. Provide explicit context through `OffloadExecutionContextProviding`; do not rely on thread-local fs_context. If legacy compatibility requires the old 300 second shell default, inject it as the context timeout or bridge `defaultTimeout` explicitly rather than hiding it in command code.
5. Treat `registerCommand` failure as boot/setup failure. SwiptermKit exposes no unregister rollback.
6. Keep stdout/stderr separated at the facade. If old UI requires merged text, merge in a compatibility adapter above the execution facade, not in this bridge.
7. Remember SwiptermKit argv/env/cwd are UTF-8 `String` values. Binary safety applies to stdio, not argv bytes.

Minimal integration sketch:

```swift
let bridge = OffloadCommandBridge()
try await bridge.registerLegacyBindings(bindings) // bindings reference existing C handler symbols

let provider = CoordinatorExecutionContextProvider(...) // facade-owned implementation
let registrar = SwiptermOffloadRegistrar(bridge: bridge, contextProvider: provider)
for descriptor in await bridge.registeredDescriptors {
    try await coordinator.registerHostCommand(
        named: descriptor.name,
        handler: registrar.makeHandler(commandName: descriptor.name)
    )
}
// If no facade owns boot, direct use is also supported:
// try await registrar.registerCommands(on: runtime)
```

The facade can interrupt work through:

```swift
await bridge.cancelInvocation(id, reason: .facadeStop)
await bridge.cancelSession(sessionID, reason: .facadeStop)
await bridge.cancelOwner(ownerID, reason: .facadeStop)
```

These calls only request cancellation. They are intentionally quick; abandonment policy is owned by the bridge.

## Legacy adapter limits

`LegacyFDOffloadAdapter` is a migration bridge, not the final architecture. It invokes blocking legacy handlers on a GCD worker because the existing implementations are synchronous. An abandoned invocation can therefore leave a blocked worker until the underlying Apple framework or command returns. This is explicit and observable rather than hidden.

Replace handlers incrementally with Swift-native async implementations after transport parity is proven. Priority order should follow `OffloadMigrationPlan.suggestedCommandNames()` and `MIGRATION.md`.
