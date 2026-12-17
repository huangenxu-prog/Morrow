#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
dest="Morrow/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
mkdir -p "$(dirname "$dest")"
/usr/bin/sips -s format png -z 1024 1024 Design/AppIcon-D.jpg --out "$dest" >/dev/null
/usr/bin/sips -g pixelWidth -g pixelHeight -g hasAlpha "$dest"
