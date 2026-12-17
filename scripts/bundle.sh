#!/bin/sh
# Assemble "build/AFile Manager.app" from the SwiftPM release binary and ad-hoc sign it.
# Build-time helper only; it is not part of the app. No entitlements are applied.
set -eu
cd "$(dirname "$0")/.."

# 050: the archive libraries are built from source into Vendor/ first (scripts/archive-libs.sh, checksummed).
if [ ! -d Vendor/ArchiveKit.xcframework ] || [ ! -d Vendor/Licenses ]; then
    echo "Vendor/ArchiveKit.xcframework is missing: run scripts/archive-libs.sh first" >&2
    exit 1
fi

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
# 050: the licences of the archive libraries compiled into the binary (listed in Settings › Archives).
mkdir -p "$APP/Contents/Resources/Licenses"
for file in libarchive.txt zstd.txt lz4.txt xz.txt lzma-sdk.txt; do
    if [ ! -s "Vendor/Licenses/$file" ]; then
        echo "Missing Vendor/Licenses/$file" >&2
        exit 1
    fi
    cp "Vendor/Licenses/$file" "$APP/Contents/Resources/Licenses/"
done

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
