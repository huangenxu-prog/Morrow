#!/usr/bin/env bash
set -euo pipefail
echo '=== architecture ==='
uname -sm
echo '=== memory ==='
free -h
echo '=== disk ==='
df -h /opt
echo '=== proposed loopback port 18765 ==='
ss -ltn '( sport = :18765 )'
echo '=== current running services (names only) ==='
systemctl list-units --type=service --state=running --no-pager --no-legend | awk '{print $1}'
echo '=== tools ==='
for cmd in go python3 nginx sqlite3; do command -v "$cmd" || true; done
echo 'READ_ONLY_PREFLIGHT_DONE'
