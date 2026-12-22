#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/shizhen-smoke.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT

sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/Application.swift ]]; then
        sources+=("$file")
    fi
done
xcrun swiftc -swift-version 5 -parse-as-library -target arm64-apple-macos15.0 \
    "${sources[@]}" Tests/Smoke.swift -o "$tmp/smoke"
"$tmp/smoke" "$PWD/Resources/Sunset.mp4" "$tmp"
