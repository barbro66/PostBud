#!/bin/bash
# Builds PostBud.app and PostBud.zip. Needs Xcode and the patched Perl libs in ~/perl5.
set -euo pipefail
cd "$(dirname "$0")"
APP=build/PostBud.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/perl" "$APP/Contents/Library/LaunchAgents"
swiftc -O -parse-as-library -target arm64-apple-macos15 -o "$APP/Contents/MacOS/PostBud" Sources/*.swift \
  -framework SwiftUI -framework WebKit -framework ServiceManagement -framework Translation -framework Vision -framework PDFKit
cp Resources/Info.plist "$APP/Contents/"
cp Resources/LaunchAgents/*.plist "$APP/Contents/Library/LaunchAgents/"
cp -R Resources/perl/. "$APP/Contents/Resources/perl/"
mkdir -p "$APP/Contents/Resources/perl/lib"
cp -R "$HOME/perl5/lib/perl5/." "$APP/Contents/Resources/perl/lib/"
# Use the clean Net::MitDK-free set: only what Net::Eboks needs.
rm -rf "$APP/Contents/Resources/perl/lib/Net/MitDK"* "$APP/Contents/Resources/perl/lib/darwin-thread-multi-2level/auto/Net/MitDK" 2>/dev/null || true
chmod 755 "$APP/Contents/Resources/perl/bin/eboks-auth-mitid"
swift make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep --sign "${SIGN_ID:--}" "$APP"   # SIGN_ID: a real identity keeps Keychain access across rebuilds
codesign --verify --deep "$APP"
(cd build && ditto -c -k --keepParent PostBud.app PostBud.zip)
echo "Built $APP and build/PostBud.zip"
