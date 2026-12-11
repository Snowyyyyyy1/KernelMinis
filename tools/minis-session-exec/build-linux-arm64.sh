#!/bin/sh
set -eu

HELPER_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
GO_BIN=${GO:-go}
OUT_DIR="$HELPER_DIR/out"
OUT="$OUT_DIR/minis-session-exec"

mkdir -p "$OUT_DIR"
cd "$HELPER_DIR"

CGO_ENABLED=0 GOOS=linux GOARCH=arm64 "$GO_BIN" build \
  -buildvcs=false \
  -trimpath \
  -ldflags='-s -w -buildid=' \
  -o "$OUT" \
  .

file "$OUT"
