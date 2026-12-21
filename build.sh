#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${1:-$PWD/Notifications Copier.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
for localization in Resources/*.lproj; do
    ditto "$localization" "$app/Contents/Resources/${localization##*/}"
done
if [[ "${BUILD_LIQUID_GLASS_ICON:-0}" == 1 ]]; then
    icon_build=$(mktemp -d)
    trap 'rm -rf "$icon_build"' EXIT
    xcrun actool "$PWD/assets/AppIcon.icon" --compile "$icon_build" \
        --app-icon AppIcon --platform macosx --target-device mac \
        --minimum-deployment-target 15.0 --output-format human-readable-text \
        --output-partial-info-plist "$icon_build/icon.plist"
    cp "$icon_build/AppIcon.icns" "$icon_build/Assets.car" "$app/Contents/Resources/"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile AppIcon' \
        -c 'Add :CFBundleIconName string AppIcon' "$app/Contents/Info.plist"
else
    rm -f "$app/Contents/Resources/Assets.car"
fi
for arch in arm64 x86_64; do
    xcrun swiftc -target "$arch-apple-macosx15.0" -O -module-cache-path "$PWD/.module-cache" \
        CopierApp.swift Detection.swift KeywordLanguagePreferences.swift NotificationStore.swift DatabaseChanges.swift Updater.swift -lsqlite3 \
        -o "$app/Contents/MacOS/NotificationsCopier-$arch"
done
xcrun lipo -create "$app/Contents/MacOS/NotificationsCopier-arm64" \
    "$app/Contents/MacOS/NotificationsCopier-x86_64" -output "$app/Contents/MacOS/NotificationsCopier"
rm "$app/Contents/MacOS/NotificationsCopier-arm64" "$app/Contents/MacOS/NotificationsCopier-x86_64"
codesign --force --sign - "$app"
