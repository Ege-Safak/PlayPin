#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${PLAYPIN_BUILD_DIR:-$PWD}/PlayPin.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" .build/PlayPin.iconset
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"

if [[ ! -e .build/PlayPin.icns || Resources/Icon.swift -nt .build/PlayPin.icns ]]; then
    xcrun swift -swift-version 6 Resources/Icon.swift
    iconutil --convert icns .build/PlayPin.iconset
fi

./Bridge/build.sh "$contents"
cp Resources/Info.plist "$contents/"
cp .build/PlayPin.icns "$contents/Resources/"
cp LICENSE "$contents/Resources/PlayPin-LICENSE.txt"
xcrun swiftc -swift-version 6 -Osize -whole-module-optimization -target "$(uname -m)-apple-macos14.0" \
    -Xlinker -dead_strip -Xlinker -x main.swift Sources/*.swift -o "$contents/MacOS/PlayPin"
codesign -f -s - "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
