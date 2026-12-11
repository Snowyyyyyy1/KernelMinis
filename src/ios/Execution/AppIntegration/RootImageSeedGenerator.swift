/**
 * [INPUT]: depends on SwiptermKit LinuxRootImageBuilder, CryptoKit SHA-256, and the bundled SwiptermRootSeed directory (seed.json plus the layer archives it lists)
 * [OUTPUT]: exports RootImageSeedGenerator (seed lookup, digest verification, on-device image generation, layer application for migration) and RootImageSeedError
 * [POS]: the only code that turns the small bundled seed layers into a metadata-v2 root image on the device; RootImageManager calls it through an injected hook and FakefsMigration reuses addLayers, so neither depends on a prebuilt 64 GiB root.ext4 in the app bundle
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import CryptoKit
import Foundation
import SwiptermKit

enum RootImageSeedError: LocalizedError {
    case manifestInvalid(String)
    case layerMissing(String)
    case digestMismatch(layer: String, expected: String, actual: String)
    case validationFailed(String)

    var errorDescription: String? {
        switch self {
        case .manifestInvalid(let reason):
            return "The bundled root image seed manifest is invalid: \(reason)."
        case .layerMissing(let layer):
            return "The bundled root image seed layer \(layer) is missing."
        case .digestMismatch(let layer, let expected, let actual):
            return "The bundled root image seed layer \(layer) is corrupt (expected SHA-256 \(expected), got \(actual))."
        case .validationFailed(let reason):
            return "The generated Linux root image failed validation: \(reason)."
        }
    }
}

enum RootImageSeedGenerator {
    static let bundleDirectoryName = "SwiptermRootSeed"
    private static let manifestName = "seed.json"
    private static let manifestFormat = "openminis-root-seed-v1"
    private static let overlayManifestPath = "/etc/minis-root-image"
    private static let overlayManifestMarker = "format=openminis-production-root-v1"
    private static let requiredGuestFiles = [
        "/bin/sh", "/sbin/apk", "/etc/os-release", "/etc/passwd", "/usr/local/sbin/minis-session-exec",
    ]

    struct Layer: Decodable, Sendable {
        let name: String
        let file: String
        let sha256: String
    }

    private struct Manifest: Decodable {
        let format: String
        let layers: [Layer]
    }

    struct VerifiedLayer: Sendable {
        let name: String
        let url: URL
    }

    static func seedDirectory(in bundle: Bundle = .main) -> URL? {
        guard let resources = bundle.resourceURL else { return nil }
        let directory = resources.appendingPathComponent(bundleDirectoryName, isDirectory: true)
        let manifest = directory.appendingPathComponent(manifestName)
        return FileManager.default.fileExists(atPath: manifest.path) ? directory : nil
    }

    /// Reads the manifest and checks every layer's SHA-256 before any of it is
    /// unpacked, so a damaged bundle fails with a clear message instead of
    /// producing a subtly broken image.
    static func verifiedLayers(in directory: URL) throws -> [VerifiedLayer] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(manifestName)) else {
            throw RootImageError.seedMissing
        }
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
        } catch {
            throw RootImageSeedError.manifestInvalid(error.localizedDescription)
        }
        guard manifest.format == manifestFormat else {
            throw RootImageSeedError.manifestInvalid("unsupported format \(manifest.format)")
        }
        guard !manifest.layers.isEmpty else {
            throw RootImageSeedError.manifestInvalid("no layers")
        }
        return try manifest.layers.map { layer in
            guard !layer.file.contains("/"), layer.file != "..", layer.file != "." else {
                throw RootImageSeedError.manifestInvalid("layer file must be a plain file name: \(layer.file)")
            }
            let url = directory.appendingPathComponent(layer.file)
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                throw RootImageSeedError.layerMissing(layer.name)
            }
            let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard actual == layer.sha256.lowercased() else {
                throw RootImageSeedError.digestMismatch(layer: layer.name, expected: layer.sha256, actual: actual)
            }
            return VerifiedLayer(name: layer.name, url: url)
        }
    }

    /// Applies the seed layers in manifest order. `progress` receives the layer
    /// name and its own 0...1 fraction.
    static func addLayers(
        to builder: LinuxRootImageBuilder,
        directory: URL,
        progress: @escaping @Sendable (_ layer: String, _ fraction: Double) -> Void
    ) async throws {
        for layer in try verifiedLayers(in: directory) {
            try Task.checkCancellation()
            let name = layer.name
            try await builder.add(.archive(at: layer.url)) { fraction in progress(name, fraction) }
        }
    }

    /// Builds a complete root image (swipterm.json + sparse root.ext4) into `staging`.
    static func generate(
        into staging: URL,
        directory: URL? = nil,
        progress: @escaping @Sendable (RootImageSetupStage, Double) -> Void
    ) async throws {
        guard let directory = directory ?? seedDirectory() else {
            throw RootImageError.seedMissing
        }
        progress(.verifyingSeed, 0)
        let layers = try verifiedLayers(in: directory)
        let layerCount = Double(layers.count)

        let builder = try LinuxRootImageBuilder(root: staging)
        // Layers fill 0...0.8; validation and the disk write take the rest.
        for (index, layer) in layers.enumerated() {
            try Task.checkCancellation()
            let name = layer.name
            let base = Double(index) / layerCount * 0.8
            let span = 0.8 / layerCount
            try await builder.add(.archive(at: layer.url)) { fraction in
                progress(.extracting(layer: name), base + fraction * span)
            }
        }

        try Task.checkCancellation()
        progress(.validating, 0.8)
        try validate(builder)

        try Task.checkCancellation()
        progress(.writingDisk, 0.9)
        try await builder.finish()
        progress(.writingDisk, 1)
    }

    private static func validate(_ builder: LinuxRootImageBuilder) throws {
        for path in requiredGuestFiles {
            guard try builder.contents(of: path) != nil else {
                throw RootImageSeedError.validationFailed("\(path) is missing")
            }
        }
        guard let manifest = try builder.contents(of: overlayManifestPath),
              String(decoding: manifest, as: UTF8.self).contains(overlayManifestMarker) else {
            throw RootImageSeedError.validationFailed("\(overlayManifestPath) does not carry \(overlayManifestMarker)")
        }
    }
}
