#!/usr/bin/env bash
set -euo pipefail

# Template: quick health & resource check for persistent VNC + noVNC + Chromium CDP stack.

NOVNC_ADDR="${NOVNC_ADDR:-127.0.0.1:6080}"
CDP_PORT="${REMOTE_CDP_PORT:-9222}"

echo "=== Timestamp ==="
date -u '+%Y-%m-%d %H:%M:%S UTC'

echo "=== Systemd User Units ==="
for unit in remote-vnc.service remote-novnc.service remote-chromium.service; do
  state="$(systemctl --user is-active "${unit}" 2>&1 || true)"
  sub="$(systemctl --user show -p SubState,NRestarts,ActiveEnterTimestamp --value "${unit}" 2>/dev/null | tr '\n' ' ')"
  echo "${unit}: ${state} (${sub})"
done

echo "=== Listening Sockets ==="
ss -tlnp 2>/dev/null | grep -E ":(5901|6080|${CDP_PORT})\b" || echo "NO_EXPECTED_PORTS_LISTENING"

echo "=== HTTP / CDP Probes ==="
novnc_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${NOVNC_ADDR}/vnc.html" || echo "ERR")"
echo "noVNC http://${NOVNC_ADDR}/vnc.html -> ${novnc_code}"

cdp_ver="$(curl -fsS --max-time 5 "http://127.0.0.1:${CDP_PORT}/json/version" 2>/dev/null || echo "ERR")"
echo "CDP http://127.0.0.1:${CDP_PORT}/json/version -> ${cdp_ver}"

echo "=== Host Resources ==="
uptime
free -h
swapon --show || true
df -h /
