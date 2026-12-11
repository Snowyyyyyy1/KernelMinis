/**
 * [INPUT]: depends on Foundation Data and the hash-pinned files under input/default_mount
 * [OUTPUT]: provides the production overlay file catalog, output permissions, exact input hashes, and the adapted profile hook
 * [POS]: deterministic overlay contract of tools/rootimage-tool. RootImageBuilder validates and serializes it; RootImageInspector verifies its installed bytes.
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

import Foundation

struct ProductionOverlayDirectory: Sendable {
    let path: String
    let permissions: UInt32
}

enum ProductionOverlayTransform: Sendable {
    case exact
    case productionProfile
}

struct ProductionOverlayFile: Sendable {
    let sourcePath: String
    let outputPath: String
    let inputSHA256: String
    let permissions: UInt32
    let transform: ProductionOverlayTransform
}

struct ProductionOverlayOutput: Sendable {
    let path: String
    let sha256: String
    let byteCount: Int?
    let permissions: UInt32
}

enum OverlayCatalog {
    static let provenance = "worktrees/OpenMinis-facade/src/ios/default_mount @ worker-26 pinned hashes"
    static let minisSessionExecSHA256 = "b7720aa7b632a327edc87f27ef2edce31c3846909dfb11cfd2821e0b79333d8a"
    static let emptySHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

    static let directories: [ProductionOverlayDirectory] = [
        ProductionOverlayDirectory(path: "etc/pip", permissions: 0o755),
        ProductionOverlayDirectory(path: "run/host-bin", permissions: 0o755),
        ProductionOverlayDirectory(path: "usr/local/sbin", permissions: 0o755),
        ProductionOverlayDirectory(path: "usr/local/lib/minis-mcp-cli", permissions: 0o555),
        ProductionOverlayDirectory(path: "usr/local/lib/minis-mcp-cli/transport", permissions: 0o555),
        ProductionOverlayDirectory(path: "usr/local/lib/minis-mcp-cli/utils", permissions: 0o555),
        ProductionOverlayDirectory(path: "var/minis", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/attachments", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/browser", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/mcp-servers", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/memory", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/mounts", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/offloads", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/shared", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/skills", permissions: 0o755),
        ProductionOverlayDirectory(path: "var/minis/workspace", permissions: 0o755),
    ]

    static let files: [ProductionOverlayFile] = [
        ProductionOverlayFile(
            sourcePath: "etc/pip/pip.conf",
            outputPath: "etc/pip/pip.conf",
            inputSHA256: "36e57a2846a0c36b9318da84f15c93ece479e134d58aecd5b59212a5f576bdc4",
            permissions: 0o644,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "etc/profile.d/minis.sh",
            outputPath: "etc/profile.d/minis.sh",
            inputSHA256: "95750dde1f6f1b167f71f40baa3f884ec8bc5523cacedf05b8b999331c69c7bc",
            permissions: 0o644,
            transform: .productionProfile
        ),
        ProductionOverlayFile(
            sourcePath: "root/.ashrc",
            outputPath: "root/.ashrc",
            inputSHA256: "ee3c3962f1b53e3ba52bdf9bf5e6cffe3ac45e0aa4d1fe92293c6be9418834be",
            permissions: 0o644,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/gnome-open",
            outputPath: "usr/local/bin/gnome-open",
            inputSHA256: "bb25a2d2cdb70b02f6ed97364dadf8d69f93197e155bea3738b35efbc6f97ec4",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/kde-open",
            outputPath: "usr/local/bin/kde-open",
            inputSHA256: "bb25a2d2cdb70b02f6ed97364dadf8d69f93197e155bea3738b35efbc6f97ec4",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/minis-mcp-cli",
            outputPath: "usr/local/bin/minis-mcp-cli",
            inputSHA256: "543c9f38bdce6a975e44e35a2abafd95a61428c576d7a5fe8340d9342a237942",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/minis-open",
            outputPath: "usr/local/bin/minis-open",
            inputSHA256: "24f782b74554d1a95e75cf80d736dea4ce36edd9d82400e44aa3304ee89f83e1",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/sensible-browser",
            outputPath: "usr/local/bin/sensible-browser",
            inputSHA256: "bb25a2d2cdb70b02f6ed97364dadf8d69f93197e155bea3738b35efbc6f97ec4",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/www-browser",
            outputPath: "usr/local/bin/www-browser",
            inputSHA256: "bb25a2d2cdb70b02f6ed97364dadf8d69f93197e155bea3738b35efbc6f97ec4",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/x-www-browser",
            outputPath: "usr/local/bin/x-www-browser",
            inputSHA256: "bb25a2d2cdb70b02f6ed97364dadf8d69f93197e155bea3738b35efbc6f97ec4",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/bin/xdg-open",
            outputPath: "usr/local/bin/xdg-open",
            inputSHA256: "4aac2f9d4e74c47908ba18eb32b586d7b12af959c668e9d7868fa0d2265fc670",
            permissions: 0o755,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/daemon.py",
            outputPath: "usr/local/lib/minis-mcp-cli/daemon.py",
            inputSHA256: "baead321da818a596d31906390f86a408175e1fb008cfa57b6bfaa06f4186735",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/main.py",
            outputPath: "usr/local/lib/minis-mcp-cli/main.py",
            inputSHA256: "e1c77cb1c3deb413a6b53d12eb7ead79cbafaea83ee2195aca293afb12dbfcbb",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/transport/__init__.py",
            outputPath: "usr/local/lib/minis-mcp-cli/transport/__init__.py",
            inputSHA256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/transport/http.py",
            outputPath: "usr/local/lib/minis-mcp-cli/transport/http.py",
            inputSHA256: "e5612a56bac1929c07cb9a71bf65863c8ac2876b7668669d93fd18104080cc2b",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/transport/stdio.py",
            outputPath: "usr/local/lib/minis-mcp-cli/transport/stdio.py",
            inputSHA256: "5cd5f22b88450d22ea31d57974438ada39c497c9dbfe189fe8d69830d465ba16",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/utils/__init__.py",
            outputPath: "usr/local/lib/minis-mcp-cli/utils/__init__.py",
            inputSHA256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/utils/config.py",
            outputPath: "usr/local/lib/minis-mcp-cli/utils/config.py",
            inputSHA256: "a9750b47fa22beef93bafb996f403a41b3e0e8929139d93c4c446db1a8aa8993",
            permissions: 0o444,
            transform: .exact
        ),
        ProductionOverlayFile(
            sourcePath: "usr/local/lib/minis-mcp-cli/utils/deps.py",
            outputPath: "usr/local/lib/minis-mcp-cli/utils/deps.py",
            inputSHA256: "6cf02fd11ae3d4cbd2e15f047597c420ce6a3c522b7e584e8a16090b9a339614",
            permissions: 0o444,
            transform: .exact
        ),
    ]

    static let productionProfileScript = """
    # OpenMinis shell configuration for the migrated Linux root image.
    # Loaded by /etc/profile through the profile.d mechanism.

    # Keep host-command stubs ahead of guest binaries.
    export PATH="/run/host-bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    # Enable ash command history with arrow keys.
    export HISTFILE="$HOME/.ash_history"
    export HISTSIZE=1000

    # Point ENV to .ashrc so interactive ash picks up line-editing config.
    export ENV="$HOME/.ashrc"

    # URL interception: execution integration injects BROWSER=/usr/local/bin/minis-open
    # into process environments. The open/browser wrappers are real files in
    # /usr/local/bin and emit the OSC 1337 MinisOpenURL marker on stdout.
    """ + "\n"

    static var expectedSourcePaths: Set<String> {
        Set(files.map(\.sourcePath))
    }

    static func productionProfileData() -> Data {
        Data(productionProfileScript.utf8)
    }

    static func outputData(for file: ProductionOverlayFile, sourceData: Data) -> Data {
        switch file.transform {
        case .exact:
            sourceData
        case .productionProfile:
            productionProfileData()
        }
    }

    static func expectedOutputs() -> [ProductionOverlayOutput] {
        files.map { file in
            let data = file.transform == .productionProfile ? productionProfileData() : nil
            return ProductionOverlayOutput(
                path: file.outputPath,
                sha256: data.map { DigestAndELF.sha256($0) } ?? file.inputSHA256,
                byteCount: data?.count,
                permissions: file.permissions
            )
        }
    }

    static func inputTreeSHA256() -> String {
        let manifest = files
            .sorted { $0.sourcePath < $1.sourcePath }
            .map { "\($0.sourcePath) sha256=\($0.inputSHA256)" }
            .joined(separator: "\n") + "\n"
        return DigestAndELF.sha256(Data(manifest.utf8))
    }

    static func imageManifest(inputTreeSHA256: String, helperSHA256: String, alpineSHA256: String) -> String {
        """
        format=openminis-production-root-v1
        distribution=alpine
        alpine_version=3.21.0
        alpine_arch=aarch64
        alpine_sha256=\(alpineSHA256)
        minis_session_exec=sha256:\(helperSHA256)
        overlay_source=openminis-default-mount-worker26
        overlay_input_tree_sha256=\(inputTreeSHA256)
        overlay_file_count=\(files.count)
        profile_hook=swipterm-path-and-ash-v1
        browser_alias_contract=osc1337-minisopenurl-stdout-v1
        mcp_cli_dependency=runtime-apk-python3-httpx-legacy-v1

        """
    }
}
