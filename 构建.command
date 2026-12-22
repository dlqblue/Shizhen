#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
target="${1:-${PWD}/构建/拾帧.app}"
if [[ -e "$target" ]]; then
    print -u2 "目标已存在，请选择新的空路径或先移走旧版本：$target"
    exit 1
fi
mkdir -p "${target:h}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/shizhen-build.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/拾帧.app"
mkdir -p "$bundle/Contents/MacOS"
cp Info.plist "$bundle/Contents/Info.plist"
cp -RX Resources "$bundle/Contents/"
xcrun swiftc -O -whole-module-optimization -swift-version 5 -target arm64-apple-macos15.0 \
    -parse-as-library Sources/*.swift -o "$bundle/Contents/MacOS/Shizhen"
xattr -cr "$bundle"
codesign --force --sign - --identifier studio.shizhen.LiveCapture "$bundle"
codesign --verify --strict "$bundle"
mv "$bundle" "$target"
print "已构建 $target"
