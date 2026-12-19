#!/bin/bash
# Builds "Claude Link Installer.app" (universal) and zips it. Run on macOS 13+ with Xcode tools.
set -euo pipefail
cd "$(dirname "$0")"
OUT=${OUT:-$PWD/out}; APP="$OUT/Claude Link Installer.app"
rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS"
for a in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target $a-apple-macos13.0 \
    ClaudeLinkInstaller.swift -o "$OUT/bin-$a"
done
lipo -create "$OUT/bin-arm64" "$OUT/bin-x86_64" -output "$APP/Contents/MacOS/ClaudeLinkInstaller"
rm "$OUT"/bin-*
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --deep -s - "$APP"
(cd "$OUT" && ditto -c -k --keepParent "Claude Link Installer.app" Claude-Link-Installer-mac.zip)
ls -la "$OUT"
