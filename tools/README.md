# tools/

Host tools that produce the inputs in `deps/swipterm-root-seed/`.

- `minis-session-exec/`: Go source of the static aarch64 helper installed at
  `/usr/local/sbin/minis-session-exec` in the guest. It enters a session's mount
  namespace and runs the command there. `GO=<go 1.26.8> ./build-linux-arm64.sh`
  rebuilds it; the result is byte-identical to the copy inside
  `deps/swipterm-root-seed/openminis-overlay.tar`
  (SHA-256 `b7720aa7b632a327edc87f27ef2edce31c3846909dfb11cfd2821e0b79333d8a`).
- `rootimage-tool/`: Swift command-line tool (macOS) that builds the
  deterministic overlay and a full root image with the engine in
  `deps/kernelminis-engine`, and inspects the result. Pass the inputs with
  `--helper <built helper>` and `--overlay src/ios/default_mount`; it downloads
  the Alpine minirootfs unless `--no-download` is given. Run
  `swift run rootimage-tool --help` for all options.

The app itself builds `root.ext4` on the device at first launch from the seed
layers; these tools are needed only to change the seed.
