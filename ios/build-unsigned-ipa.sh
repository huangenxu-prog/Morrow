#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
root="$(pwd)"
build="$root/build/device"
out="$root/build/dist"
ipa="Morrow-unsigned.ipa"
bundle="com.morrow.privateapp"
display="PChat"
extra=()
if [[ "${1:-}" == "--test-copy" ]]; then
    export PCHAT_TEST_COPY=1
    build="$root/build/device-test"
    out="$root/build/dist-test"
    ipa="PChat-Test-unsigned.ipa"
    bundle="com.morrow.privateapp.test"
    display="PChat Test"
    extra+=(PRODUCT_BUNDLE_IDENTIFIER="$bundle" INFOPLIST_KEY_CFBundleDisplayName="$display" 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) PCHAT_TEST_COPY' CODE_SIGN_ENTITLEMENTS=)
else
    export PCHAT_TEST_COPY=0
fi
rm -rf "$build" "$out"
mkdir -p "$out"
bash prepare-assets.sh
xcodegen generate
xcodebuild -project Morrow.xcodeproj -scheme Morrow -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$build" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO ${extra[@]+"${extra[@]}"} build
app="$build/Build/Products/Release-iphoneos/Morrow.app"
# Fail packaging if iOS launch-screen metadata is absent.
/usr/libexec/PlistBuddy -c 'Print :UILaunchScreen' "$app/Info.plist" >/dev/null
echo "LAUNCH_SCREEN_METADATA_OK"
test -d "$app"
exe=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Info.plist")
platform=$(/usr/libexec/PlistBuddy -c 'Print CFBundleSupportedPlatforms:0' "$app/Info.plist")
test "$platform" = iPhoneOS
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")" = "$bundle"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleDisplayName' "$app/Info.plist")" = "$display"
test "$(xcrun lipo -archs "$app/$exe")" = arm64
test ! -f "$app/embedded.mobileprovision"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
ditto "$app" "$stage/Payload/Morrow.app"
(cd "$stage" && /usr/bin/ditto -c -k --keepParent Payload "$out/$ipa")
unzip -tq "$out/$ipa"
(
    cd "$out"
    shasum -a 256 "$ipa" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
    printf 'commit=%s\nplatform=iPhoneOS\narchitecture=arm64\nsigning=unsigned\nbundle=%s\ndisplay=%s\ntest_copy=%s\n' "$(git rev-parse HEAD)" "$bundle" "$display" "$PCHAT_TEST_COPY" > BUILD.txt
)
echo 'DEVICE_IPA_PACKAGED_UNSIGNED'
