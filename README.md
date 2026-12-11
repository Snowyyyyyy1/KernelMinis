# KernelMinis

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

KernelMinis is an unofficial fork of [OpenMinis](https://github.com/OpenMinis/OpenMinis)
for iOS. It keeps the OpenMinis agent, tools and integrations, and replaces the
iSH Linux sandbox with a real Linux kernel: an arm64 Linux 6.12 kernel booted
by a user-space emulator, with an ext4 root image built on the device.

**KernelMinis is not affiliated with, endorsed by, or supported by the
OpenMinis team or the authors of Swipterm/SwiptermKit.** Do not report
KernelMinis problems to them. The original OpenMinis README is kept in
[README.OpenMinis.md](README.OpenMinis.md).

> Status: experimental. It has been built and run on the iOS Simulator and on
> one iPhone (developer signing). There is no App Store or TestFlight build.

## What is different from OpenMinis

| | OpenMinis | KernelMinis |
|---|---|---|
| Linux sandbox | iSH (system-call translation, fakefs) | Linux 6.12 kernel in a user-space VMM ([kernelminis-engine](https://github.com/Snowyyyyyy1/kernelminis-engine)) |
| Root file system | fakefs directory tree | sparse 64 GiB ext4 image, built on first launch from `deps/swipterm-root-seed` |
| Sessions | shared tree with symlinks | each command runs in a new mount namespace that binds only its session's directories (`tools/minis-session-exec`) |
| Host files (`/var/minis`) | fakefs symlinks and `meta.db` rows | virtiofs mounts of the host directories |
| Speed without a debugger | AOJIT images per package | precompiled guest code linked into the engine (see below) |

The execution layer lives in `src/ios/Execution/`. Native offloads keep their
behavior and receive the session and host paths explicitly through
`src/ios/NativeOffloads/*Migration*`.

## Build (iOS)

```sh
git clone --recurse-submodules https://github.com/Snowyyyyyy1/KernelMinis.git
cd KernelMinis

# 1. Engine: the submodule is pinned to a release tag (0.1.2026121101), whose
#    Package.swift downloads the prebuilt frameworks, precompiled guest code
#    included. To build the engine yourself instead, check out its main branch
#    and run make there (Go 1.26, GitHub CLI).

# 2. OpenMinis native dependencies, as in BUILDING.md
./deps/build_lame.sh && ./deps/build_ffmpeg.sh
./deps/build_ish.sh
./deps/build_rclone_ios.sh

# 3. Your signing namespace, then open Xcode
SIGNING_NAMESPACE=com.example.kernelminis scripts/apply_signing_identity.sh --apply
open src/ios/Minis.xcodeproj
```

`SIGNING_NAMESPACE` replaces the `com.openminis.app` bundle, App Group and
iCloud identifiers with ones your Apple Developer team can register.
`--revert` restores them. Because the identifiers differ, KernelMinis does not
share Keychain items, API keys or MCP sign-ins with an installed OpenMinis.

### Precompiled guest code

Without a debugger attached, iOS does not let the app create executable memory,
so guest code runs in the interpreter. The engine can link precompiled guest
code instead. The engine's release workflow records it on a GitHub macOS
runner and ships it inside the released `LibSwipterm.xcframework`; the engine
README names the programs it is translated from and their source. To make
your own, follow `deps/kernelminis-engine/Tools/aot_gen/README.md`.

Measured on macOS with the OpenMinis AOJIT test cases, interpreter only: the
held-out cases took 13 s without the tables and 5 s with them; the trained
cases took 229 s and 74 s. Blocks also bind by content, so after an
`apk upgrade` (new musl, BusyBox and zlib builds) the trained cases took 100 s,
against 160 s with exact page matches only. On the iOS Simulator a Python
workload took 6.8 s and 1.5 s. Results on iPhones have not been measured yet.

## Repository layout

```
src/ios/Execution/     execution facade: runtime, sessions, mounts, offload bridge
deps/kernelminis-engine/  engine (git submodule)
deps/swipterm-root-seed/  Alpine minirootfs + overlay from which the root image is built
tools/                 helper and root-image tool sources for the seed
```

The Android app in `src/android` is unchanged from OpenMinis.

## License

KernelMinis is licensed under the [GNU General Public License v3.0](LICENSE),
like OpenMinis. It links:

- **kernelminis-engine**, a modified copy of SwiptermKit (Copyright (C) 2026
  nekohasekai), GPLv3 or later. Its license adds that no derivative work may use
  the SwiptermKit/Swipterm name or imply association without prior consent;
  KernelMinis therefore uses its own name, and the Swift module name
  `SwiptermKit` is kept only for code compatibility.
- **iSH** (GPLv3, ARM64 fork) and the other components in
  [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).
