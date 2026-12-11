#!/usr/bin/env bash
# Rewrites the iOS app identifiers between the upstream namespace and a signing namespace
# that the local Apple Developer team has registered. Reversible: run with --revert.
#
# upstream:  com.openminis.app   (also covers group.com.openminis.app, iCloud.com.openminis.app)
# local:     $SIGNING_NAMESPACE, e.g. com.example.kernelminis (also covers group.… and iCloud.… variants)
#
# Usage: SIGNING_NAMESPACE=com.example.kernelminis scripts/apply_signing_identity.sh [--apply|--revert|--status]
set -euo pipefail

UPSTREAM="com.openminis.app"
LOCAL="${SIGNING_NAMESPACE:-}"
ROOT="$(cd "$(dirname "$0")/../src/ios" && pwd)"
mode="${1:---status}"

list_files() { # $1 = needle
  grep -rIlF "$1" "$ROOT" --exclude-dir=.build --exclude-dir=build --exclude-dir=DerivedData --exclude-dir=.git || true
}

if [ "$mode" != "--status" ] && [ -z "$LOCAL" ]; then
  echo "set SIGNING_NAMESPACE to the bundle-id prefix your Apple Developer team registered" >&2
  exit 2
fi

case "$mode" in
  --apply)  from="$UPSTREAM"; to="$LOCAL" ;;
  --revert) from="$LOCAL"; to="$UPSTREAM" ;;
  --status)
    echo "upstream-namespace files: $(list_files "$UPSTREAM" | wc -l | tr -d ' ')"
    [ -n "$LOCAL" ] && echo "local-namespace files:    $(list_files "$LOCAL" | wc -l | tr -d ' ')"
    exit 0 ;;
  *) echo "usage: $0 [--apply|--revert|--status]" >&2; exit 2 ;;
esac

files="$(list_files "$from")"
[ -n "$files" ] || { echo "nothing to rewrite ($from not found)"; exit 0; }
count=0
while IFS= read -r f; do
  sed -i '' "s/${from//./\\.}/${to}/g" "$f"
  count=$((count + 1))
done <<< "$files"
echo "rewrote $count files: $from -> $to"
