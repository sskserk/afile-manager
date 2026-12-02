#!/bin/sh
# Assemble "build/AFile Manager.app" from the SwiftPM release binary and ad-hoc sign it.
# Build-time helper only; it is not part of the app. No entitlements are applied.
set -eu
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/FileManager"

APP="build/AFile Manager.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FileManager"
cp Support/Info.plist "$APP/Contents/Info.plist"
# The app icon (design option A, "Twin panes"; regenerate with scripts/make_icon.swift + iconutil).
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 026: the app's string tables (Localizable.strings/.stringsdict, from BrowserCore) and its translated
# Info.plist usage descriptions (InfoPlist.strings, from Support) go into the main bundle, one folder per
# language, so macOS picks one language for the whole app. Every language Info.plist declares must be complete.
for lang in $(/usr/libexec/PlistBuddy -c 'Print :CFBundleLocalizations' Support/Info.plist | sed '1d;$d'); do
    dest="$APP/Contents/Resources/$lang.lproj"
    mkdir -p "$dest"
    for file in "Sources/BrowserCore/Resources/$lang.lproj/Localizable.strings" \
                "Sources/BrowserCore/Resources/$lang.lproj/Localizable.stringsdict" \
                "Support/$lang.lproj/InfoPlist.strings"; do
        if [ ! -f "$file" ]; then
            echo "Missing $file" >&2
            exit 1
        fi
        plutil -lint -s "$file"
        cp "$file" "$dest/"
    done
done

codesign --force --sign - --options runtime --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
