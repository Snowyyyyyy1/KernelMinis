# Execution/
> L2 | Parent: src/ios/CLAUDE.md

Integrated execution facade and offload migration layer for the Minis app target.

## Member list

- `Package.swift`: standalone validation manifest for the integrated core; Xcode excludes it through the synchronized-group exception.
- `Sources/OpenMinisExecution/`: facade core plus integrated offload-bridge and target-independent registration sources.
- `Sources/OpenMinisExecution/SwiptermExecutionCoordinator.swift`: Swipterm backend coordinator, pre-boot host-command seam, and raw/specialized offload installation overloads.
- `Sources/OpenMinisExecution/AppIntegration/ExecutionMigrationSeam.swift`: Objective-C-readable migration switch consumed by ISHKernel.
- `Sources/OpenMinisExecution/AppIntegration/LegacyOffloadBindingRegistry.swift`: raw ABI capture registry and catalog binding factory.
- `Sources/OpenMinisExecution/AppIntegration/SpecializedOffloadBindingPolicy.swift`: target-independent command-to-adapter policy and fail-closed host-path resolver shared by specialized registration glue.
- `Sources/OpenMinisExecution/AppIntegration/OffloadExecutionContextAdapter.swift`: facade-to-offload context and mount-table adapter.
- `Sources/OpenMinisExecution/AppIntegration/SwiptermOffloadBridgeInstaller.swift`: pre-boot host-command registration seam for raw or specialized adapter-backed registrations.
- `Sources/OpenMinisExecution/OffloadBridge/`: worker-13 transport-neutral offload bridge sources integrated into the same app module.
- `Sources/OpenMinisExecution/OffloadBridge/MigrationAdapters.swift`: raw legacy binding vocabulary, adapter-kind metadata, concrete registrations, and bridge registration helpers.
- `Sources/facade-smoke/main.swift`: standalone boot smoke executable; excluded from the app target.
- `Tests/OpenMinisExecutionTests/`: standalone facade and registration-policy tests; excluded from the app target.
- `Tests/OpenMinisExecutionTests/SpecializedOffloadBindingTests.swift`: adapter-policy, fail-closed resolver, misbinding audit, and installer dispatch tests.
- `AppIntegration/SwiptermStage1ExecutionDriver.swift`: app-owned concrete runtime driver connecting root image generator registration, facade boot, specialized offload registration, terminal I/O, caller locator, runtime shutdown, user-data, and migration hook registration.
- `AppIntegration/RootImageSeedGenerator.swift`: verifies the bundled `SwiptermRootSeed` layers (SHA-256) and builds `swipterm.json` plus sparse `root.ext4` on the device with `LinuxRootImageBuilder`; `FakefsMigration` reuses its layer application. The bundle never carries a built `root.ext4`.
- `AppIntegration/RootImageSetupBanner.swift`: `RootImageSetupModel` and the top overlay that shows generation progress, free-space shortage and failure with a Retry button; also starts generation at launch on a fresh install.
- `AppIntegration/RootImageUserDataLifecycle.swift`: production `/root` backup package export/restore implementation using facade binary pipes and guest tar streams.
- `AppIntegration/FakefsMigration.swift`: production fail-closed fakefs inventory, GNU tar export, offline seed-layers-plus-migration ext4 composition, verification, and completion-marker implementation.
- `AppIntegration/SwiptermEngineStatus.swift`: read-only snapshot of SwiptermKit code generation (AOT table state, pages and blocks linked and bound, blocks the JIT still had to compile, JIT prepared/enabled); read by the `debug.swiptermEngine` RPC.
- `AppIntegration/SwiptermEngineSection.swift`: Rootfs-page "Execution Engine" section. It replaces the iSH AOJIT section, which probed the legacy fakefs path. It shows the Precompiled Code switch, the table size, the share of code pages in use, a warning when the table is rejected, and the JIT state.
- `AppIntegration/SpecializedOffloadBindingFactory.swift`: app-target-only factory that converts raw ABI captures into low/medium, high-risk, critical, or direct registrations.
- `AppIntegration/ExecutionIntegrationLoader.m`: minimal startup hook that installs the shared driver on the main queue.
- `AppIntegration/LegacyOffloadRegistrationFactory.h/.m`: central Objective-C catalog of legacy registration functions and exported handler ABI pointers.
- `OffloadBridge/`: retained architecture and migration documentation plus the original validation harness; the executable Swift sources moved into `Sources/OpenMinisExecution/OffloadBridge` for single-module app integration.

Laws: explicit execution context · backend-neutral core · binary-safe pipes · nonblocking cancellation dispatch · central registration ownership · no caller rewrites in this layer

[PROTOCOL]: Update this header on change, then check CLAUDE.md
