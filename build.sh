#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-$PWD/Notifications Copier.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
    xcrun swiftc -target "$arch-apple-macosx15.0" -O -module-cache-path "$PWD/.module-cache" \
        CopierApp.swift Detection.swift NotificationStore.swift DatabaseChanges.swift -lsqlite3 \
        -o "$app/Contents/MacOS/NotificationsCopier-$arch"
done
xcrun lipo -create "$app/Contents/MacOS/NotificationsCopier-arm64" \
    "$app/Contents/MacOS/NotificationsCopier-x86_64" -output "$app/Contents/MacOS/NotificationsCopier"
rm "$app/Contents/MacOS/NotificationsCopier-arm64" "$app/Contents/MacOS/NotificationsCopier-x86_64"
codesign --force --sign - "$app"
