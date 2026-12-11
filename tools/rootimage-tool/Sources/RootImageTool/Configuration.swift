/**
 * [INPUT]: depends on Foundation URL and FileManager current directory state
 * [OUTPUT]: provides BuildConfiguration, InspectConfiguration, and default production artifact paths
 * [POS]: shared CLI configuration model of tools/rootimage-tool. It does not perform file-system writes.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Foundation

struct BuildConfiguration: Sendable {
    var base: URL
    var input: URL
    var output: URL
    var work: URL
    var helper: URL
    var overlay: URL
    var force = false
    var downloadInput = true

    static func defaults() -> Self {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
        return BuildConfiguration(
            base: base,
            input: base.appendingPathComponent("input/alpine-minirootfs-3.21.0-aarch64.tar.gz").standardizedFileURL,
            output: base.appendingPathComponent("out/openminis-root").standardizedFileURL,
            work: base.appendingPathComponent("work").standardizedFileURL,
            helper: base.appendingPathComponent("input/minis-session-exec").standardizedFileURL,
            overlay: base.appendingPathComponent("input/default_mount").standardizedFileURL
        )
    }
}

struct InspectConfiguration: Sendable {
    var base: URL
    var root: URL
    var work: URL
    var helper: URL

    static func defaults() -> Self {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).standardizedFileURL
        return InspectConfiguration(
            base: base,
            root: base.appendingPathComponent("out/openminis-root").standardizedFileURL,
            work: base.appendingPathComponent("work").standardizedFileURL,
            helper: base.appendingPathComponent("input/minis-session-exec").standardizedFileURL
        )
    }
}
