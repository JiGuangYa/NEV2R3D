#!/bin/zsh

# Publishes dist/NEV2R3D.zip (from package_release.sh) as the update every installed copy picks up,
# and dist/NEV2R3D.dmg as the installer that apps.jiguang.fun's download button serves.
#
#   scripts/publish_update.sh [release-notes.txt]

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="NEV2R3D"
APP_DIR="$ROOT_DIR/dist/$APP_NAME.app"
ZIP_PATH="$ROOT_DIR/dist/$APP_NAME.zip"
DMG_PATH="$ROOT_DIR/dist/$APP_NAME.dmg"
INSTALLER_NAME="$APP_NAME.dmg"
NOTES_FILE="${1:-}"
UPDATE_SSH_TARGET="${UPDATE_SSH_TARGET:-root@64.81.112.34}"
UPDATE_REMOTE_DIR="${UPDATE_REMOTE_DIR:-/var/www/updates/nev2r3d}"
UPDATE_FEED_URL="${UPDATE_FEED_URL:-https://apps.jiguang.fun/updates/nev2r3d/update.json}"
SIGNING_SCRIPT="$ROOT_DIR/scripts/update_signing.swift"
CONFIG_SOURCE="$ROOT_DIR/Sources/NEV2R3DKit/Services/UpdateInstaller.swift"

fail() {
  print -r -- "publish_update: $1" >&2
  exit 1
}

[[ -d "$APP_DIR" && -f "$ZIP_PATH" && -f "$DMG_PATH" ]] || fail "run scripts/package_release.sh first"
[[ -z "$NOTES_FILE" || -f "$NOTES_FILE" ]] || fail "no such notes file: $NOTES_FILE"

work_dir="$(mktemp -d)"
trap 'hdiutil detach -quiet "$work_dir/dmg" 2>/dev/null || true; rm -rf "$work_dir"' EXIT

info_value() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"
}

APP_VERSION="$(info_value "$APP_DIR" CFBundleShortVersionString)"
APP_BUILD="$(info_value "$APP_DIR" CFBundleVersion)"
MINIMUM_SYSTEM="$(info_value "$APP_DIR" LSMinimumSystemVersion)"
ARCHIVE_NAME="$APP_NAME-$APP_VERSION-$APP_BUILD.zip"

# Keeps a build packaged with an APP_VERSION override for testing from reaching every device.
git -C "$ROOT_DIR" rev-parse -q --verify "refs/tags/v$APP_VERSION" >/dev/null \
  || fail "no tag v$APP_VERSION; tag the release before publishing it"

# The zip must hold this exact build, intact.
ditto -x -k "$ZIP_PATH" "$work_dir/unpacked"
[[ "$(info_value "$work_dir/unpacked/$APP_NAME.app" CFBundleVersion)" == "$APP_BUILD" ]] \
  || fail "dist/$APP_NAME.zip is not build $APP_BUILD; package again"
codesign --verify --deep --strict "$work_dir/unpacked/$APP_NAME.app"

# So must the installer disk image.
mkdir "$work_dir/dmg"
hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$work_dir/dmg" "$DMG_PATH"
dmg_build="$(info_value "$work_dir/dmg/$APP_NAME.app" CFBundleVersion)"
codesign --verify --deep --strict "$work_dir/dmg/$APP_NAME.app"
diff -qr "$work_dir/unpacked/$APP_NAME.app" "$work_dir/dmg/$APP_NAME.app" || fail "DMG and ZIP contain different apps"
hdiutil detach -quiet "$work_dir/dmg"
[[ "$dmg_build" == "$APP_BUILD" ]] || fail "dist/$APP_NAME.dmg is not build $APP_BUILD; package again"

# A key other than the one compiled into the app would make every installed copy refuse the update.
embedded_key="$(sed -n 's/.*publicKey = "\([^"]*\)".*/\1/p' "$CONFIG_SOURCE")"
signing_key="$(swift "$SIGNING_SCRIPT" public-key)"
[[ -n "$embedded_key" && "$signing_key" == "$embedded_key" ]] \
  || fail "the keychain's signing key doesn't match UpdateConfiguration.publicKey"

published_build=0
if curl -fsS --max-time 20 "$UPDATE_FEED_URL" -o "$work_dir/published.json" 2>/dev/null; then
  published_build="$(plutil -extract build raw -o - "$work_dir/published.json")"
fi
(( APP_BUILD > published_build )) \
  || fail "build $APP_BUILD is not newer than the published build $published_build"

signature="$(swift "$SIGNING_SCRIPT" sign "$ZIP_PATH")"
manifest="$work_dir/update.json"
plutil -create xml1 "$manifest"
plutil -insert version -string "$APP_VERSION" "$manifest"
plutil -insert build -integer "$APP_BUILD" "$manifest"
plutil -insert minimumSystemVersion -string "$MINIMUM_SYSTEM" "$manifest"
plutil -insert archive -string "$ARCHIVE_NAME" "$manifest"
plutil -insert length -integer "$(stat -f %z "$ZIP_PATH")" "$manifest"
plutil -insert signature -string "$signature" "$manifest"
if [[ -n "$NOTES_FILE" ]]; then
  plutil -insert notes -string "$(<"$NOTES_FILE")" "$manifest"
fi
plutil -convert json -r "$manifest"

# The archive goes up first and update.json is renamed into place, so a client never sees a
# manifest whose archive isn't there yet.
ssh "$UPDATE_SSH_TARGET" "mkdir -p '$UPDATE_REMOTE_DIR'"
scp -q "$ZIP_PATH" "$UPDATE_SSH_TARGET:$UPDATE_REMOTE_DIR/$ARCHIVE_NAME"
# An interrupted installer upload must leave the old feed in place. The same
# build cannot be published twice, so check the staged image before either rename.
local_digest="$(shasum -a 256 "$DMG_PATH" | cut -d ' ' -f 1)"
scp -q "$DMG_PATH" "$UPDATE_SSH_TARGET:$UPDATE_REMOTE_DIR/.$INSTALLER_NAME.tmp"
staged_digest="$(ssh "$UPDATE_SSH_TARGET" "sha256sum '$UPDATE_REMOTE_DIR/.$INSTALLER_NAME.tmp'" | cut -d ' ' -f 1)"
[[ "$staged_digest" == "$local_digest" ]] || fail "SHA-256 mismatch for $INSTALLER_NAME"
scp -q "$manifest" "$UPDATE_SSH_TARGET:$UPDATE_REMOTE_DIR/.update.json.tmp"
ssh "$UPDATE_SSH_TARGET" "cd '$UPDATE_REMOTE_DIR' && chmod 644 '$ARCHIVE_NAME' '.$INSTALLER_NAME.tmp' .update.json.tmp && mv -f '.$INSTALLER_NAME.tmp' '$INSTALLER_NAME' && mv -f .update.json.tmp update.json"

served_build="$(curl -fsS --max-time 20 "$UPDATE_FEED_URL" | plutil -extract build raw -o - -)"
archive_url="${UPDATE_FEED_URL%/*}/$ARCHIVE_NAME"
curl -fsS --max-time 60 "$archive_url" -o "$work_dir/served.zip"
[[ "$served_build" == "$APP_BUILD" ]] && cmp -s "$ZIP_PATH" "$work_dir/served.zip" \
  || fail "the server isn't serving build $APP_BUILD correctly"

installer_url="${UPDATE_FEED_URL%/*}/$INSTALLER_NAME"
served_digest="$(ssh "$UPDATE_SSH_TARGET" "sha256sum '$UPDATE_REMOTE_DIR/$INSTALLER_NAME'" | cut -d ' ' -f 1)"
served_length="$(curl -fsSI --max-time 20 "$installer_url" | tr -d '\r' | awk 'tolower($1) == "content-length:" { print $2 }')"
[[ "$served_digest" == "$local_digest" && "$served_length" == "$(stat -f %z "$DMG_PATH")" ]] \
  || fail "the server isn't serving $INSTALLER_NAME correctly"

echo "Published $APP_NAME $APP_VERSION ($APP_BUILD):"
echo "  $UPDATE_FEED_URL"
echo "  $archive_url"
echo "  $installer_url"
