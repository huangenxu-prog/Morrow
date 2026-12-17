#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(pwd)"
build="$root/build/device"
out="$root/build/dist"
rm -rf "$build" "$out"
mkdir -p "$out"
bash prepare-assets.sh
xcodegen generate
xcodebuild -project Morrow.xcodeproj -scheme Morrow -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$build" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
app="$build/Build/Products/Release-iphoneos/Morrow.app"
# Fail packaging if iOS launch-screen metadata is absent.
/usr/libexec/PlistBuddy -c 'Print :UILaunchScreen' "$app/Info.plist" >/dev/null
echo "LAUNCH_SCREEN_METADATA_OK"
test -d "$app"
exe=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Info.plist")
platform=$(/usr/libexec/PlistBuddy -c 'Print CFBundleSupportedPlatforms:0' "$app/Info.plist")
test "$platform" = iPhoneOS
test "$(xcrun lipo -archs "$app/$exe")" = arm64
test ! -f "$app/embedded.mobileprovision"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
ditto "$app" "$stage/Payload/Morrow.app"
(cd "$stage" && /usr/bin/ditto -c -k --keepParent Payload "$out/Morrow-unsigned.ipa")
unzip -tq "$out/Morrow-unsigned.ipa"
(
    cd "$out"
    shasum -a 256 Morrow-unsigned.ipa > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
    printf 'commit=%s\nplatform=iPhoneOS\narchitecture=arm64\nsigning=unsigned\n' "$(git rev-parse HEAD)" > BUILD.txt
)
echo 'DEVICE_IPA_PACKAGED_UNSIGNED'
