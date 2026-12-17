#!/usr/bin/env python3
"""Prepare PChat build identities through upstream's documented app.yml.

Only product identification changes; this does not restrict Matrix accounts,
configure a server, disable telemetry or make push notifications functional.
Use separate source worktrees and a valid signing team for real builds.
"""
import argparse
from pathlib import Path
import re
import subprocess
import json

BASELINE = "975651ac92c16c346852f778da108dd249d991e5"
VARIANTS = {
    "green": ("com.morrow.privateapp.elementx", "PChat"),
    "purple": ("com.morrow.privateapp.elementx.test", "PChat Test"),
}

def prepare(root, variant, team):
    head = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
    if head != BASELINE:
        raise SystemExit("Unexpected upstream baseline")
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        raise SystemExit("Invalid development team")
    bundle, display = VARIANTS[variant]
    group = "group." + bundle
    config = root / "app.yml"
    text = config.read_text()
    values = {
        "APP_DISPLAY_NAME": display,
        "PRODUCTION_APP_NAME": "PChat",
        "APP_GROUP_IDENTIFIER": group,
        "BASE_BUNDLE_IDENTIFIER": bundle,
        "DEVELOPMENT_TEAM": team,
        # The optional Element Classic migration must not read another app's
        # storage. Alias its app/keychain groups to this variant only.
        "CLASSIC_APP_GROUP_IDENTIFIER": group,
        "CLASSIC_APP_KEYCHAIN_SERVICE_IDENTIFIER": bundle + ".legacy-unused",
        "CLASSIC_APP_KEYCHAIN_ACCESS_GROUP_IDENTIFIER": '"$(DEVELOPMENT_TEAM).' + bundle + '"',
        "CLASSIC_APP_DEEP_LINK_URL": '"' + bundle + '://open"',
    }
    for key, value in values.items():
        pattern = r"(?m)^  " + key + r":.*$"
        text, count = re.subn(pattern, lambda _: "  " + key + ": " + value, text)
        if count != 1:
            raise SystemExit("Unexpected app.yml setting: " + key)
    config.write_text(text)
    # The upstream target has literal background-task names. Both Info.plist
    # and Swift registrations must be renamed together; leave Matrix URI
    # schemes and protocol identifiers alone.
    changed = []
    old = "io.element.elementx.background."
    new = bundle + ".background."
    for rel in subprocess.check_output(["git","-C",str(root),"ls-files","-z"]).split(b"\0"):
        if not rel:
            continue
        path = root / rel.decode()
        if path.suffix not in (".swift", ".yml") or not path.is_file():
            continue
        if not str(path.relative_to(root)).startswith(("ElementX/", "NSE/", "ShareExtension/", "Components/")):
            continue
        data = path.read_text()
        if old in data:
            path.write_text(data.replace(old, new))
            changed.append(str(path.relative_to(root)))
    if "ElementX/SupportingFiles/target.yml" not in changed or not any(p.endswith(".swift") for p in changed):
        raise SystemExit("Background task registration/configuration not both found")
    print(json.dumps({"variant":variant,"bundle":bundle,"appGroup":group,"team":team,
                      "backgroundTaskFiles":changed,"signed":False,"serverConfigured":False,
                      "pushConfigured":False,"twoPersonEnforced":False}, indent=2))

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True, type=Path)
    parser.add_argument("--variant", required=True, choices=VARIANTS)
    parser.add_argument("--team", required=True)
    args=parser.parse_args()
    prepare(args.upstream,args.variant,args.team)
