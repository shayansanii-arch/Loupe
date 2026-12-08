#!/bin/sh
# Builds and runs the offline Sweep Scan tracking simulator on the Mac.
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$DIR/../.."
OUT="${TMPDIR:-/tmp}/sweepsim"
swiftc -O -o "$OUT" "$DIR/main.swift" "$ROOT/Loupe/Core/Homography.swift" "$ROOT/Loupe/Core/GrayImage.swift" \
  "$ROOT/Loupe/Core/Registration.swift" "$ROOT/Loupe/Core/ShotLocalizer.swift" "$ROOT/Loupe/Core/Stitcher.swift"
"$OUT" "$@"
