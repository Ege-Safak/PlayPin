#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

for option in "$@"; do
    case "$option" in
        --menu|--live|--routing) ;;
        *) echo "Usage: ./test.sh [--menu] [--live] [--routing]" >&2; exit 2 ;;
    esac
done

mkdir -p .build
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
clang=(xcrun clang -Wall -Wextra -fobjc-arc -mmacosx-version-min=14.0 -framework Foundation)
"${clang[@]}" -I Bridge \
    Bridge/Metadata.m Tests/MetadataFixtures.m -o .build/MetadataFixtures
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" \
    Sources/*.swift Tests/*.swift -o .build/PlayPinTests
.build/MetadataFixtures | .build/PlayPinTests

for option in "$@"; do
    if [[ "$option" == --routing ]]; then
        ./Bridge/build.sh .build/Routing
        "${clang[@]}" -framework MediaPlayer Tests/TestPlayer.m -o .build/TestPlayer
        for name in PlayPinTest1 PlayPinTest2; do
            app=".build/$name.app"
            mkdir -p "$app/Contents/MacOS"
            cp .build/TestPlayer "$app/Contents/MacOS/$name"
            cat > "$app/Contents/Info.plist" <<PLIST
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>local.PlayPin.$name</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
            codesign -f -s - "$app"
        done
    fi
    .build/PlayPinTests "$option"
done
