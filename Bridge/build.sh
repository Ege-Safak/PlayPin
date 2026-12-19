#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

framework="$1/Frameworks/MediaRemoteAdapter.framework"
version="$framework/Versions/A"
mkdir -p "$version/Resources" "$1/Resources"
cp Bridge/mediaremote-adapter.pl "$1/Resources/"
cp Bridge/LICENSE "$1/Resources/MediaRemoteAdapter-LICENSE.txt"

xcrun clang -Os -Wall -fobjc-arc -dynamiclib -mmacosx-version-min=14.0 \
    -Wl,-dead_strip,-x,-exported_symbol,_adapter_players,-exported_symbol,_adapter_command \
    -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter \
    Bridge/*.m \
    -framework Foundation -framework AppKit \
    -o "$version/MediaRemoteAdapter"

cat > "$version/Resources/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MediaRemoteAdapter</string>
    <key>CFBundleIdentifier</key><string>com.vandenbe.MediaRemoteAdapter</string>
    <key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>0.1.0</string>
</dict>
</plist>
PLIST
ln -sfn A "$framework/Versions/Current"
ln -sfn Versions/Current/MediaRemoteAdapter "$framework/MediaRemoteAdapter"
ln -sfn Versions/Current/Resources "$framework/Resources"
codesign -f -s - "$framework"
