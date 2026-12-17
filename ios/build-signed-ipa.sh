#!/usr/bin/env bash
# Local Mac signing only. No certificate/private key is uploaded.
set -euo pipefail
cd "$(dirname "$0")"
: "${MORROW_PROFILE:?Set MORROW_PROFILE to the intended mobileprovision file}"
if [[ "${1:-}" != "--check-only" ]]; then
    : "${MORROW_SIGN_IDENTITY:?Set MORROW_SIGN_IDENTITY to an installed signing identity}"
fi
profile="$(cd "$(dirname "$MORROW_PROFILE")" && pwd)/$(basename "$MORROW_PROFILE")"
test -f "$profile"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
security cms -D -i "$profile" > "$tmp/profile.plist"
# Require explicit App ID with APNs. Reject wildcard and expired profiles.
python3 - "$tmp/profile.plist" > "$tmp/settings" <<'PY'
import datetime, plistlib, sys
with open(sys.argv[1],"rb") as f: p=plistlib.load(f)
e=p["Entitlements"]
team=p["TeamIdentifier"][0]
app=e.get("application-identifier","")
prefix=app.split(".",1)
if len(prefix)!=2 or "*" in app or not prefix[1]:
    raise SystemExit("Explicit application identifier required for APNs")
env=e.get("aps-environment")
if env not in ("development","production"):
    raise SystemExit("Profile does not authorize APNs")
expiry=p["ExpirationDate"]
now=datetime.datetime.now(datetime.timezone.utc)
if expiry.replace(tzinfo=datetime.timezone.utc)<=now:
    raise SystemExit("Provisioning profile expired")
if not p.get("ProvisionedDevices") and not p.get("ProvisionsAllDevices"):
    raise SystemExit("A device-installable provisioning profile is required")
print(team)
print(prefix[1])
print(env)
print(p["UUID"])
PY
team="$(sed -n '1p' "$tmp/settings")"
bundle="$(sed -n '2p' "$tmp/settings")"
aps="$(sed -n '3p' "$tmp/settings")"
uuid="$(sed -n '4p' "$tmp/settings")"
# Preflight is read-only: decode the supplied profile, check APNs entitlement
# and expiry, then report the actual bundle and APNs environment.
if [[ "${1:-}" == "--check-only" ]]; then
    printf 'PROFILE_PREFLIGHT_OK\nBundle ID: %s\nAPNs: %s\n' "$bundle" "$aps"
    if [[ "$bundle" != "com.morrow.privateapp" ]]; then
        printf 'WARNING: Profile bundle differs from project default; confirm it matches the currently installed app before upgrade.\n'
    fi
    printf 'Device coverage and matching signing identity still require verification.\n'
    exit 0
fi
# Xcode expects an installed matching profile. Install this explicitly selected one.
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
cp "$profile" "$profiles/$uuid.mobileprovision"
# Older Xcode versions may read the legacy directory.
legacy="$HOME/Library/MobileDevice/Provisioning Profiles"
mkdir -p "$legacy"
cp "$profile" "$legacy/$uuid.mobileprovision"
bash prepare-assets.sh
xcodegen generate
root="$(pwd)"
build="$root/build/signed-device"
out="$root/build/signed-dist"
rm -rf "$build" "$out"
mkdir -p "$out"
xcodebuild -project Morrow.xcodeproj -scheme Morrow -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$build" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$team" \
    PRODUCT_BUNDLE_IDENTIFIER="$bundle" PROVISIONING_PROFILE_SPECIFIER="$uuid" \
    CODE_SIGN_IDENTITY="$MORROW_SIGN_IDENTITY" MORROW_APNS_ENV="$aps" build
app="$build/Build/Products/Release-iphoneos/Morrow.app"
# Fail packaging if iOS launch-screen metadata is absent.
/usr/libexec/PlistBuddy -c 'Print :UILaunchScreen' "$app/Info.plist" >/dev/null
echo "LAUNCH_SCREEN_METADATA_OK"
test -f "$app/embedded.mobileprovision"
codesign --verify --deep --strict "$app"
codesign -d --entitlements :- "$app" > "$tmp/signed.plist" 2>/dev/null
actual=$(/usr/libexec/PlistBuddy -c 'Print aps-environment' "$tmp/signed.plist")
test "$actual" = "$aps"
mkdir "$tmp/Payload"
ditto "$app" "$tmp/Payload/Morrow.app"
(cd "$tmp" && ditto -c -k --keepParent Payload "$out/Morrow.ipa")
unzip -tq "$out/Morrow.ipa"
(cd "$out" && shasum -a 256 Morrow.ipa > SHA256SUMS.txt)
printf 'Signed IPA: %s\nBundle ID: %s\nAPNs: %s\n' "$out/Morrow.ipa" "$bundle" "$aps"
