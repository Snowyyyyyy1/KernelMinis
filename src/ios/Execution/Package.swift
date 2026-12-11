// swift-tools-version: 6.2

import Foundation
import PackageDescription

let swiptermKitPath = ProcessInfo.processInfo.environment["SWIPTERM_KIT_PATH"] ?? "../../../deps/kernelminis-engine"
let swiptermKitPackage = (swiptermKitPath as NSString).lastPathComponent

let package = Package(
    name: "OpenMinisExecution",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "OpenMinisExecution", targets: ["OpenMinisExecution"]),
        .executable(name: "facade-smoke", targets: ["facade-smoke"]),
    ],
    dependencies: [
        .package(path: swiptermKitPath),
    ],
    targets: [
        .target(
            name: "OpenMinisExecution",
            dependencies: [
                .product(name: "SwiptermKit", package: swiptermKitPackage),
                .product(name: "SwiptermKernel", package: swiptermKitPackage),
            ],
            path: "Sources/OpenMinisExecution"
        ),
        .executableTarget(
            name: "facade-smoke",
            dependencies: [
                "OpenMinisExecution",
                .product(name: "SwiptermKit", package: swiptermKitPackage),
            ],
            path: "Sources/facade-smoke"
        ),
        .testTarget(
            name: "OpenMinisExecutionTests",
            dependencies: ["OpenMinisExecution"],
            path: "Tests/OpenMinisExecutionTests"
        ),
    ]
)
