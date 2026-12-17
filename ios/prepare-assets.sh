#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
dest="Morrow/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
mkdir -p "$(dirname "$dest")"
/usr/bin/swift Design/RenderPChatIcon.swift "$dest"
/usr/bin/sips -g pixelWidth -g pixelHeight -g hasAlpha "$dest"
