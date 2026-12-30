#!/bin/sh
set -eu
cd "$(dirname "$0")"
swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-macos26.0 Core.swift Usage.swift test/main.swift -o test/dock-test
exec test/dock-test
