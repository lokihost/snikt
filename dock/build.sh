#!/bin/sh
set -eu
cd "$(dirname "$0")"
version=$(cat VERSION)
app=${APP_OUT:-$PWD/Snikt.app}  # install.sh 는 임시 폴더(절대경로)에 만든다
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp ../assets/icons/Snikt.icns ../assets/icons/claude.svg ../assets/icons/codex.svg ../assets/icons/gemini.svg ../assets/icons/grok.svg "$app/Contents/Resources/"
swiftc -swift-version 6 -O -warnings-as-errors -target arm64-apple-macos26.0 \
    Core.swift Usage.swift main.swift -o "$app/Contents/MacOS/DockLab"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>lab.docklab</string>
    <key>CFBundleName</key><string>Snikt</string>
    <key>CFBundleDisplayName</key><string>Snikt</string>
    <key>CFBundleIconFile</key><string>Snikt</string>
    <key>CFBundleExecutable</key><string>DockLab</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>NSAppleEventsUsageDescription</key><string>로그인 시 열기 설정, 휴지통 비우기, 음악 위젯 재생 정보·제어를 위해 System Events, Finder, Music, Spotify 를 제어합니다.</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>다음 일정 위젯에 예정된 일정을 표시하기 위해 캘린더에 접근합니다.</string>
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
