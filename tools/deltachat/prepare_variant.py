#!/usr/bin/env python3
"""Prepare one isolated PChat variant in a clean, pinned upstream checkout.

This changes the product identity, not chat protocol or cryptography. It does
not sign the application, configure push or enforce the two-person policy.
Run on separate checkouts for green and purple. Use a real Apple App Identifier
Prefix from the signing profile, not an assumed team ID.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

BASELINE = "889c4b1356244fb4bf9425fa5a1c254dee4b7ae9"
OLD_GROUP = "group.chat.delta.ios"
OLD_PREFIX = "8Y86453UA8"
VARIANTS = {
    "green": ("com.morrow.privateapp.delta", "PChat"),
    "purple": ("com.morrow.privateapp.delta.test", "PChat Test"),
}

def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args])

def prepare(root, variant, prefix, renderer):
    root = root.resolve()
    if git(root, "rev-parse", "HEAD").decode().strip() != BASELINE:
        raise SystemExit("Unexpected upstream revision; audit before changing identities.")
    if git(root, "status", "--porcelain"):
        raise SystemExit("Use a clean upstream checkout.")
    if not re.fullmatch(r"[A-Z0-9]{10}", prefix):
        raise SystemExit("A valid 10-character App Identifier Prefix is required.")
    bundle, name = VARIANTS[variant]
    group = "group." + bundle
    project = root / "deltachat-ios.xcodeproj/project.pbxproj"
    keychain = root / "DcCore/DcCore/Helper/KeychainManager.swift"
    info = root / "deltachat-ios/Info.plist"
    icon = root / "deltachat-ios/Assets.xcassets/AppIcon.appiconset"
    for path in (project, keychain, info, icon / "Contents.json", renderer):
        if not path.is_file():
            raise SystemExit(f"Expected file missing: {path}")
    original_project = project.read_text()
    original_keychain = keychain.read_text()
    if original_keychain.count('private static let teamId = "' + OLD_PREFIX + '"') != 1:
        raise SystemExit("Unexpected keychain identity source.")
    tracked = [root / os.fsdecode(p) for p in git(root, "ls-files", "-z").split(b"\0") if p]
    # Limit replacements to checked-in code and project configuration.
    # Never rewrite the Rust submodule, protocol identifiers or public URLs.
    changed = []
    group_paths = []
    for path in tracked:
        if not path.is_file() or path.suffix not in {".swift", ".m", ".mm", ".h", ".plist", ".entitlements", ".pbxproj", ".xcconfig"}:
            continue
        raw = path.read_bytes()
        if OLD_GROUP.encode() not in raw:
            continue
        raw.decode("utf-8")  # fail closed on an unexpected format
        path.write_bytes(raw.replace(OLD_GROUP.encode(), group.encode()))
        group_paths.append(str(path.relative_to(root)))
    if not group_paths or str(keychain.relative_to(root)) not in group_paths:
        raise SystemExit("Shared keychain group was not rewritten.")
    keychain.write_text(keychain.read_text().replace(
        'private static let teamId = "' + OLD_PREFIX + '"',
        'private static let teamId = "' + prefix + '"',
    ))
    # Do not replace the chat.delta scheme used by upstream protocol links.
    # Rewrite only target bundle build settings, retaining extension suffixes.
    pattern = r"(PRODUCT_BUNDLE_IDENTIFIER\s*=\s*)chat\.delta(?=\s*;|\.)"
    rewritten, count = re.subn(pattern, lambda m: m.group(1) + bundle, project.read_text())
    expected_count = len(re.findall(pattern, original_project))
    if count != expected_count or count < 10:
        raise SystemExit(f"Unexpected bundle setting count: {count}")
    project.write_text(rewritten)
    # The App Clip parent identifier is also a signing identity, not a protocol URL.
    clip = root / "DcAppClip/DcAppClip.entitlements"
    clip_plist = plistlib.loads(clip.read_bytes())
    parent = "com.apple.developer.parent-application-identifiers"
    if clip_plist.get(parent) != ["$(AppIdentifierPrefix)chat.delta"]:
        raise SystemExit("Unexpected App Clip parent identifier.")
    clip_plist[parent] = ["$(AppIdentifierPrefix)" + bundle]
    clip.write_bytes(plistlib.dumps(clip_plist, sort_keys=False))
    app_info = plistlib.loads(info.read_bytes())
    app_info["CFBundleDisplayName"] = name
    app_info["PChatBusinessAccountSlot"] = "2" if variant == "purple" else "1"
    launch_scheme = "artfish-pchat-test" if variant == "purple" else "artfish-pchat"
    app_info["PChatLaunchScheme"] = launch_scheme
    app_info.setdefault("CFBundleURLTypes", []).append({
        "CFBundleTypeRole": "Viewer",
        "CFBundleURLName": bundle + ".open",
        "CFBundleURLSchemes": [launch_scheme],
    })
    info.write_bytes(plistlib.dumps(app_info, sort_keys=False))
    # Preserve approved PChat artwork and let iOS derive alternate appearances.
    env = dict(os.environ, PCHAT_TEST_COPY="1" if variant == "purple" else "0")
    subprocess.run(["swift", str(renderer), str(icon / "appicon-any.png")], env=env, check=True)
    (icon / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "appicon-any.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")
    for path in tracked:
        if not path.is_file() or path.suffix not in {".swift", ".m", ".mm", ".h", ".plist", ".entitlements", ".pbxproj", ".xcconfig"}:
            continue
        if OLD_GROUP.encode() in path.read_bytes():
            raise SystemExit(f"Original app group remains: {path}")
    for rel in ("deltachat-ios/deltachat-ios.entitlements", "DcShare/DcShare.entitlements",
                "DcNotificationService/DcNotificationService.entitlements", "DcAppClip/DcAppClip.entitlements"):
        ent = plistlib.loads((root / rel).read_bytes())
        assert ent["com.apple.security.application-groups"] == [group], rel
        if "keychain-access-groups" in ent:
            assert ent["keychain-access-groups"] == ["$(AppIdentifierPrefix)" + group], rel
    assert prefix in keychain.read_text()
    assert OLD_PREFIX not in keychain.read_text() or prefix == OLD_PREFIX
    assert not re.search(pattern, project.read_text())
    assert git(root, "submodule", "status", "--recursive").decode().find("+") == -1
    print(json.dumps({
        "variant": variant, "displayName": name, "bundleID": bundle, "appGroup": group,
        "keychainGroup": prefix + "." + group, "bundleSettingsChanged": count,
        "groupFiles": group_paths, "upstream": BASELINE,
        "signed": False, "pushConfigured": False, "twoPersonEnforced": False,
    }, indent=2))

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--variant", choices=VARIANTS, required=True)
    parser.add_argument("--app-identifier-prefix", required=True)
    parser.add_argument("--icon-renderer", type=Path, required=True)
    args = parser.parse_args()
    prepare(args.upstream, args.variant, args.app_identifier_prefix, args.icon_renderer.resolve())
