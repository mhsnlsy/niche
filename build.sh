#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
rm -rf build && mkdir -p build/Niche.app/Contents/MacOS
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 Sources/main.swift -o build/Niche.app/Contents/MacOS/Niche
cp Info.plist build/Niche.app/Contents/Info.plist
codesign --force --deep -s - build/Niche.app
ditto -c -k --keepParent build/Niche.app build/Niche.zip
echo "OK: build/Niche.zip"
