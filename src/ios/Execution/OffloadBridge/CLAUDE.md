# OffloadBridge/

> L2 | Parent: `src/ios/Execution/CLAUDE.md`

`OffloadBridge` adapts audited native offload commands to SwiptermKit host-command invocation. It owns transport-neutral context, binary stdio, routing, cancellation/timeout supervision, legacy fd adaptation, and migration metadata. It does not own command business logic, facade session state, rootfs migration, or guest process spawning.

## Member list

- `BinaryIO.swift`: binary-safe stream protocols, memory-backed test streams, stream copy helper.
- `CLAUDE.md`: module map and ownership boundary.
- `Cancellation.swift`: thread-safe cooperative cancellation token and cancellation reasons.
- `CommandCatalog.swift`: exact 29-command migration catalog with risk and capability metadata.
- `ErrorMapping.swift`: deterministic error-to-exit-status and stderr mapping.
- `ExecutionContext.swift`: explicit invocation context, mount table, and lexical guest-path resolver.
- `ExecutionContextProvider.swift`: public facade integration seam for explicit context injection.
- `Invocation.swift`: transport-neutral invocation, result, terminal, and handler protocols.
- `LegacyFDAdapter.swift`: synchronous argc/argv/fd compatibility adapter using binary pipe pumps.
- `MIGRATION.md`: command-by-command migration contract, phases, and removal criteria.
- `MigrationAdapters.swift`: catalog-backed raw legacy binding, concrete registration record, adapter-kind metadata, and registration helpers.
- `OffloadBridge.swift`: actor registry, invocation router, inflight tracker, timeout/cancellation supervisor.
- `Package.swift`: standalone SwiftPM development and validation package using the patched local SwiptermKit package.
- `README.md`: architecture, semantics, integration contract, and adapter limits.
- `SwiptermAdapter.swift`: conditional adapter from public SwiptermKit `registerCommand` invocation API to bridge invocation.
- `Validation/main.swift`: executable checks for catalog, paths, routing, binary stdio, legacy fd transport, cancellation, timeout, and adapter compilation.
- `Validation/check_audit_parity.py`: audit parity checker for command names, catalog metadata, migration rows, and legacy handler symbols.

## Integration note

The executable Swift sources moved to `../Sources/OpenMinisExecution/OffloadBridge` so the facade, bridge, and legacy ABI factory compile as one app module. This directory now retains the migration contract, audit documentation, and validation harness. `Package.swift` is therefore archival; use the parent integrated package for compile validation.

[PROTOCOL]: Update this header on change, then check CLAUDE.md
