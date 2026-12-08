#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin ]]; then
  printf '%s\n' 'Building the iOS IPA requires macOS and Xcode.' >&2
  exit 1
fi

xcrun --sdk iphoneos --show-sdk-version
rustup target add aarch64-apple-ios
npm run tauri -- ios init --ci --skip-targets-install

apple_dir="$PWD/src-tauri/gen/apple"
cp src-tauri/icons/ios/*.png "$apple_dir/Assets.xcassets/AppIcon.appiconset/"

build_dir=$(mktemp -d)
tauri_pid=
cleanup() {
  if [[ -n "$tauri_pid" ]]; then
    kill "$tauri_pid" 2>/dev/null || true
    wait "$tauri_pid" 2>/dev/null || true
  fi
  rm -rf "$build_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Tauri builds the frontend and serves the settings consumed by its Xcode
# build phase. Keep it running until the unsigned device archive is ready.
tauri_log="$build_dir/tauri.log"
node node_modules/@tauri-apps/cli/tauri.js ios build --ci --open >"$tauri_log" 2>&1 &
tauri_pid=$!
deadline=$((SECONDS + 300))
until grep -q 'Opening Xcode' "$tauri_log"; do
  if ! kill -0 "$tauri_pid" 2>/dev/null || (( SECONDS >= deadline )); then
    cat "$tauri_log" >&2
    printf '%s\n' 'Tauri did not finish preparing the iOS build.' >&2
    exit 1
  fi
  sleep 1
done
cat "$tauri_log"

archive="$build_dir/OpenCodeUI.xcarchive"
xcodebuild \
  -project "$apple_dir/opencodeui.xcodeproj" \
  -scheme opencodeui_iOS \
  -configuration release \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  archive

app="$archive/Products/Applications/OpenCodeUI.app"
plist="$app/Info.plist"
platform=$(/usr/libexec/PlistBuddy -c 'Print CFBundleSupportedPlatforms:0' "$plist")
[[ "$platform" == iPhoneOS ]]
executable=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$plist")
xcrun lipo "$app/$executable" -verify_arch arm64

mkdir -p "$build_dir/Payload" "$PWD/dist/ipa"
ditto "$app" "$build_dir/Payload/OpenCodeUI.app"
ditto -c -k --keepParent "$build_dir/Payload" "$build_dir/OpenCodeUI-iOS-unsigned.ipa"
unzip -tq "$build_dir/OpenCodeUI-iOS-unsigned.ipa"
mv "$build_dir/OpenCodeUI-iOS-unsigned.ipa" "$PWD/dist/ipa/"
printf '%s\n' "$PWD/dist/ipa/OpenCodeUI-iOS-unsigned.ipa"
