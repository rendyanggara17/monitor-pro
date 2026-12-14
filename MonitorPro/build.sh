#!/usr/bin/env bash
#
# Builds MonitorPro as a menu bar .app plus a CLI (same binary).
# Requires the Xcode Command Line Tools (swiftc).
#
set -euo pipefail
cd "$(dirname "$0")"

APP="build/MonitorPro.app"
BIN="$APP/Contents/MacOS/MonitorPro"
ICON="build/AppIcon.icns"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

SOURCES=($(find Sources -name '*.swift' | sort))

# App icon: emoji on a gradient squircle. Cached until the generator changes.
if [ ! -f "$ICON" ] || [ Tools/make_icon.swift -nt "$ICON" ]; then
  swift Tools/make_icon.swift "$ICON"
fi
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

swiftc -Osize -whole-module-optimization -swift-version 5 \
  -import-objc-header Sources/PrivateAPI.h \
  -framework Cocoa \
  -framework CoreGraphics \
  -framework IOKit \
  -framework ServiceManagement \
  -Xlinker -dead_strip \
  -Xlinker -undefined -Xlinker dynamic_lookup \
  -o "$BIN" \
  "${SOURCES[@]}"

# Drop local symbols; the binary is standalone and ad-hoc signed below.
strip -x "$BIN" 2>/dev/null || true

cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature so macOS treats it as a stable app (needed for login item).
codesign --force --sign - "$APP" >/dev/null 2>&1 || true

echo "Built: $APP"
