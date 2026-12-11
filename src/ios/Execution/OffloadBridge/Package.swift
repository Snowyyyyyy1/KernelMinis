/**
 * [INPUT]: depends on the local patched SwiptermKit package selected by SWIPTERM_KIT_PATH
 * [OUTPUT]: builds the OpenMinisOffloadBridge library and offloadbridge-validation executable
 * [POS]: standalone development/validation package for Execution/OffloadBridge; app integration may instead compile these sources into the app target
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
// swift-tools-version: 6.2

import Foundation
import PackageDescription

let swiptermKitPath = ProcessInfo.processInfo.environment["SWIPTERM_KIT_PATH"] ?? "../../../../deps/kernelminis-engine"
let swiptermKitPackage = (swiptermKitPath as NSString).lastPathComponent

let package = Package(
    name: "OpenMinisOffloadBridge",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [
        .library(name: "OpenMinisOffloadBridge", targets: ["OffloadBridge"]),
        .executable(name: "offloadbridge-validation", targets: ["OffloadBridgeValidation"]),
    ],
    dependencies: [
        .package(path: swiptermKitPath),
    ],
    targets: [
        .target(
            name: "OffloadBridge",
            dependencies: [
                .product(name: "SwiptermKit", package: swiptermKitPackage),
            ],
            path: ".",
            exclude: ["Validation", "README.md", "MIGRATION.md", "CLAUDE.md"],
            sources: [
                "BinaryIO.swift",
                "Cancellation.swift",
                "CommandCatalog.swift",
                "ErrorMapping.swift",
                "ExecutionContext.swift",
                "ExecutionContextProvider.swift",
                "Invocation.swift",
                "LegacyFDAdapter.swift",
                "MigrationAdapters.swift",
                "OffloadBridge.swift",
                "SwiptermAdapter.swift",
            ]
        ),
        .executableTarget(
            name: "OffloadBridgeValidation",
            dependencies: [
                "OffloadBridge",
                .product(name: "SwiptermKit", package: swiptermKitPackage),
            ],
            path: "Validation",
            exclude: ["check_audit_parity.py"]
        ),
    ]
)
