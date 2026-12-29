#!/bin/sh
set -eu
cd "$(dirname "$0")"
version=$(cat VERSION)
app=${APP_OUT:-$PWD/DockLab.app}  # install.sh 는 임시 폴더(절대경로)에 만든다
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp ../assets/icons/DockLab.icns ../assets/icons/grok.svg "$app/Contents/Resources/"
swiftc -swift-version 6 -O -warnings-as-errors -target arm64-apple-macos26.0 \
    Core.swift main.swift -o "$app/Contents/MacOS/DockLab"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>lab.docklab</string>
    <key>CFBundleName</key><string>DockLab</string>
    <key>CFBundleIconFile</key><string>DockLab</string>
    <key>CFBundleExecutable</key><string>DockLab</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>로그인 시 열기 설정과 휴지통 비우기를 위해 System Events 및 Finder 를 제어합니다.</string>
</dict></plist>
PLIST
# 서명이 같아야 다시 설치해도 손쉬운 사용 같은 허가가 유지된다.
sign_id="${SIGN_ID:-Baton Local Signing}"
if [ "$sign_id" != - ] && ! security find-identity -v -p codesigning | grep -qF -- "\"$sign_id\""; then
    echo "경고: 서명 인증서 '$sign_id' 가 없어 ad-hoc 으로 서명합니다(install.sh 는 설치를 거절합니다)." >&2
    sign_id=-
fi
codesign --force --sign "$sign_id" "$app"
echo "만듦: $app"
