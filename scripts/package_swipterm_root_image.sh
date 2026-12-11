#!/usr/bin/env bash
# [INPUT]: depends on the vendored seed directory deps/swipterm-root-seed (seed.json plus the layer archives it lists) and Xcode TARGET_BUILD_DIR/UNLOCALIZED_RESOURCES_FOLDER_PATH
# [OUTPUT]: copies the verified seed layers into the app bundle as SwiptermRootSeed and removes any stale prebuilt SwiptermRootImage
# [POS]: Xcode build-phase packaging helper; the app builds root.ext4 from these layers on first launch (RootImageSeedGenerator), so the bundle must never contain a built disk image
# [PROTOCOL]: Update this header on change, then check CLAUDE.md
#
# Why no prebuilt image: root.ext4 is a 64 GiB logical sparse file. The iOS installer
# sizes the free-space pre-flight by logical bytes, so a bundled copy cannot be
# installed on a normal device even though it occupies about 16 MiB on disk.
set -euo pipefail

fail() {
  echo "error: $*" >&2
  exit 1
}

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_BUILD_DIR="${TARGET_BUILD_DIR:?TARGET_BUILD_DIR is required}"
UNLOCALIZED_RESOURCES_FOLDER_PATH="${UNLOCALIZED_RESOURCES_FOLDER_PATH:?UNLOCALIZED_RESOURCES_FOLDER_PATH is required}"

# Largest logical size any seed file may have. The real layers are a few MiB.
MAX_SEED_FILE_BYTES=$((64 * 1024 * 1024))

seed="${MINIS_ROOT_SEED_DIR:-$REPO_ROOT/deps/swipterm-root-seed}"
seed="$(cd "$seed" 2>/dev/null && pwd)" || fail "root seed directory does not exist: $seed"
manifest="$seed/seed.json"
[ -f "$manifest" ] || fail "missing seed manifest: $manifest"

[ "${TARGET_BUILD_DIR#/}" != "$TARGET_BUILD_DIR" ] || fail "TARGET_BUILD_DIR is not absolute: $TARGET_BUILD_DIR"
[ "$TARGET_BUILD_DIR" != "/" ] || fail "refusing to package into filesystem root"
resources_dir="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
case "$resources_dir" in
  "$TARGET_BUILD_DIR"/*) ;;
  *) fail "resource output escapes TARGET_BUILD_DIR: $resources_dir" ;;
esac

# Verify every layer against the manifest and list the files to copy.
layer_files="$(/usr/bin/python3 - "$manifest" "$seed" <<'PY'
import hashlib, json, os, sys
manifest, seed = sys.argv[1], sys.argv[2]
data = json.load(open(manifest))
if data.get("format") != "openminis-root-seed-v1" or not data.get("layers"):
    sys.exit("seed manifest has an unsupported format or no layers")
for layer in data["layers"]:
    name = layer["file"]
    if "/" in name or name in (".", ".."):
        sys.exit("layer file must be a plain file name: " + name)
    path = os.path.join(seed, name)
    if not os.path.isfile(path) or os.path.islink(path):
        sys.exit("layer file missing or not a regular file: " + path)
    digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
    if digest != layer["sha256"].lower():
        sys.exit("layer %s digest mismatch: manifest %s, file %s" % (name, layer["sha256"], digest))
    print(name)
PY
)" || fail "seed verification failed"

mkdir -p "$resources_dir"
dest="$resources_dir/SwiptermRootSeed"
tmp="$resources_dir/.SwiptermRootSeed.tmp.$$"
old="$resources_dir/.SwiptermRootSeed.old.$$"
cleanup() {
  rm -rf "$tmp" "$old"
}
trap cleanup EXIT
rm -rf "$tmp"
mkdir -p "$tmp"

cp -f "$manifest" "$tmp/seed.json"
while IFS= read -r file; do
  [ -n "$file" ] || continue
  cp -f "$seed/$file" "$tmp/$file"
done <<< "$layer_files"

# Guard: nothing large and no built disk image may reach the bundle.
if find "$tmp" -type f \( -name 'root.ext4' -o -name '*.ext4' \) | grep -q .; then
  fail "a built ext4 image is present in the seed; the bundle must carry layers only"
fi
oversize="$(find "$tmp" -type f -size +"${MAX_SEED_FILE_BYTES}c" | head -n 1)"
[ -z "$oversize" ] || fail "seed file exceeds ${MAX_SEED_FILE_BYTES} logical bytes: $oversize"

if [ -e "$dest" ]; then
  mv "$dest" "$old"
fi
mv "$tmp" "$dest"
rm -rf "$old"
trap - EXIT

# A prebuilt image left in the bundle by an earlier build would reintroduce the
# 64 GiB logical file, so remove it.
rm -rf "$resources_dir/SwiptermRootImage"

printf 'note: packaged Swipterm root seed layers: %s -> %s (%s files)\n' \
  "$seed" "$dest" "$(find "$dest" -type f | wc -l | tr -d ' ')"
