#!/bin/bash
# Construit « NOVA Browser.app » universelle (Apple Silicon + Intel) sans Xcode, avec swiftc.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)"
OUT="$ROOT/../dist/macos"
APP="$OUT/NOVA Browser.app"
MIN="13.0"
rm -rf "$APP" "$OUT/obj"; mkdir -p "$OUT/obj" "$APP/Contents/MacOS" "$APP/Contents/Resources/shared"
SRC=(Sources/*.swift)
for ARCH in arm64 x86_64; do
  swiftc -swift-version 5 -O -target "$ARCH-apple-macos$MIN" -module-name NOVABrowser "${SRC[@]}" \
    -framework AppKit -framework WebKit -o "$OUT/obj/nova-$ARCH"
done
lipo -create "$OUT/obj/nova-arm64" "$OUT/obj/nova-x86_64" -output "$APP/Contents/MacOS/NOVA Browser"
S="$ROOT/../shared"
cp -R "$S/pages" "$S/i18n" "$S/scripts" "$APP/Contents/Resources/shared/"
mkdir -p "$APP/Contents/Resources/shared/filters"
cp "$S/filters/nova-filters.json" "$S/filters/youtube.json" "$APP/Contents/Resources/shared/filters/"
cp "$S/brand/nova.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>NOVA Browser</string>
  <key>CFBundleDisplayName</key><string>NOVA Browser</string>
  <key>CFBundleIdentifier</key><string>app.nova.browser</string>
  <key>CFBundleExecutable</key><string>NOVA Browser</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>CFBundleLocalizations</key><array><string>fr</string><string>en</string></array>
  <key>LSMinimumSystemVersion</key><string>$MIN</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSCameraUsageDescription</key><string>Un site Web demande l'accès à la caméra.</string>
  <key>NSMicrophoneUsageDescription</key><string>Un site Web demande l'accès au micro.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Un site Web demande votre position.</string>
  <key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>Web</string><key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array></dict></array>
  <key>CFBundleDocumentTypes</key><array><dict><key>CFBundleTypeName</key><string>HTML</string><key>CFBundleTypeRole</key><string>Viewer</string><key>LSItemContentTypes</key><array><string>public.html</string></array></dict></array>
</dict></plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"
xattr -cr "$APP"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP" && echo "signature ad hoc vérifiée"
lipo -info "$APP/Contents/MacOS/NOVA Browser"
du -sh "$APP"
