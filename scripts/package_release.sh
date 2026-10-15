#!/bin/zsh

set -euo pipefail

# Command Line Tools may omit SDK SwiftUI macro plugins shipped with Xcode.
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == */CommandLineTools ]]; then
  for developer_dir in /Applications/Xcode.app/Contents/Developer /Applications/Xcode-beta.app/Contents/Developer; do
    if [[ -d "$developer_dir" ]]; then
      export DEVELOPER_DIR="$developer_dir"
      break
    fi
  done
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
LOCALIZATION_CODES_FILE="$ROOT_DIR/Localization/supported_localizations.txt"
RESOURCE_SOURCE_DIR="$ROOT_DIR/Sources/NEV2R3DKit/Resources"
APP_NAME="NEV2R3D"
APP_BUNDLE_ID="com.jiguang.NEV2R3D"
latest_version_tag="$(git -C "$ROOT_DIR" tag --merged HEAD --list 'v*' --sort=-version:refname 2>/dev/null | grep -E -m 1 '^v[0-9]+\.[0-9]+\.[0-9]+$' || true)"
if [[ -n "$latest_version_tag" ]]; then
  default_version="${latest_version_tag#v}"
  default_build="$(git -C "$ROOT_DIR" rev-list --count HEAD)"
else
  default_version="1.0.1"
  default_build="2"
fi
APP_VERSION="${APP_VERSION:-$default_version}"
APP_BUILD="${APP_BUILD:-$default_build}"
ICON_MASTER="$ROOT_DIR/Artwork/AppIcon.png"
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
APP_DIR="$DIST_DIR/$APP_NAME.app"
DMG_STAGING_DIR="$DIST_DIR/dmg-root"
PKG_PATH="$DIST_DIR/$APP_NAME.pkg"
DMG_PATH="$DIST_DIR/$APP_NAME.dmg"
ZIP_PATH="$DIST_DIR/$APP_NAME.zip"

rm -rf "$APP_DIR" "$ICONSET_DIR" "$DMG_STAGING_DIR" "$PKG_PATH" "$DMG_PATH" "$ZIP_PATH"
mkdir -p "$DIST_DIR" "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

swift_build_flags=(-c release --arch arm64 --arch x86_64)
swift build "${swift_build_flags[@]}" --product "$APP_NAME"
BIN_DIR="$(swift build "${swift_build_flags[@]}" --show-bin-path)"
cp "$BIN_DIR/$APP_NAME" "$APP_DIR/Contents/MacOS/$APP_NAME"
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"

supported_localizations=(${(f)"$(<"$LOCALIZATION_CODES_FILE")"})

[[ -f "$ICON_MASTER" ]] || { echo "Missing app icon: $ICON_MASTER" >&2; exit 1; }
mkdir -p "$ICONSET_DIR"

for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$ICON_MASTER" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
  retina_size=$(( size * 2 ))
  sips -z "$retina_size" "$retina_size" "$ICON_MASTER" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"

for resource_bundle in "$BIN_DIR"/*.bundle(N); do
  cp -R "$resource_bundle" "$APP_DIR/Contents/Resources/"
done

for localization_dir in "$RESOURCE_SOURCE_DIR"/*.lproj(N); do
  cp -R "$localization_dir" "$APP_DIR/Contents/Resources/"
done

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Nikon N-RAW Video</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.nikon.nev</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Folder</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.folder</string>
            </array>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.nikon.nev</string>
            <key>UTTypeDescription</key>
            <string>Nikon N-RAW Video</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.movie</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>nev</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>CFBundleIdentifier</key>
    <string>${APP_BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleLocalizations</key>
    <array>
$(for localization in "${supported_localizations[@]}"; do
  printf '        <string>%s</string>\n' "$localization"
done)
    </array>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.video</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

plutil -lint "$APP_DIR/Contents/Info.plist" >/dev/null

codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

ditto -c -k --keepParent "$APP_DIR" "$ZIP_PATH"
pkgbuild \
  --component "$APP_DIR" \
  --install-location "/Applications" \
  --identifier "$APP_BUNDLE_ID" \
  --version "$APP_VERSION" \
  "$PKG_PATH"

mkdir -p "$DMG_STAGING_DIR"
cp -R "$APP_DIR" "$DMG_STAGING_DIR/"
ln -s /Applications "$DMG_STAGING_DIR/Applications"
# `hdiutil create` is deprecated from macOS 27; older hosts lack `diskutil image`.
if diskutil image create from --help >/dev/null 2>&1; then
  # Its progress meter goes to stderr with no trailing newline; show it only on failure.
  if ! dmg_output="$(diskutil image create from \
    --volumeName "$APP_NAME" \
    --format UDZO \
    "$DMG_STAGING_DIR" \
    "$DMG_PATH" 2>&1)"; then
    print -r -- "$dmg_output" >&2
    exit 1
  fi
else
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$DMG_STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null
fi

rm -rf "$ICONSET_DIR" "$DMG_STAGING_DIR"

echo "Built $APP_NAME $APP_VERSION ($APP_BUILD) artifacts:"
echo "  $APP_DIR"
echo "  $PKG_PATH"
echo "  $DMG_PATH"
echo "  $ZIP_PATH"
