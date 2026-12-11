// swift-tools-version: 6.2

/**
 * [INPUT]: depends on the engine package at ../../deps/kernelminis-engine and SwiftPM 6.2
 * [OUTPUT]: builds the rootimage-tool executable
 * [POS]: package manifest of tools/rootimage-tool. It declares no external network dependency.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import PackageDescription

let package = Package(
    name: "OpenMinisProductionRootImageTool",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "rootimage-tool", targets: ["RootImageTool"]),
    ],
    dependencies: [
        .package(path: "../../deps/kernelminis-engine"),
    ],
    targets: [
        .executableTarget(
            name: "RootImageTool",
            dependencies: [
                .product(name: "SwiptermKit", package: "SwiptermKit"),
            ]
        ),
    ]
)
