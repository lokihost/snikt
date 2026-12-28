#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=DockLab.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
swiftc -swift-version 6 -O -warnings-as-errors -target arm64-apple-macos26.0 \
    Core.swift main.swift -o "$app/Contents/MacOS/DockLab"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>lab.docklab</string>
    <key>CFBundleName</key><string>DockLab</string>
    <key>CFBundleExecutable</key><string>DockLab</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "만듦: $PWD/$app"
