#!/usr/bin/env bash
set -euo pipefail

# Template: start persistent TigerVNC (:1) bound to loopback or private mesh IP.
# Replace <BIND_IP> with 127.0.0.1 (if only accessed via local Nginx/SSH) or your private VPN/Tailscale IP.

export HOME="${HOME:-/home/<USER>}"
export USER="${USER:-<USER>}"
export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8

BIND_IP="${VNC_BIND_IP:-127.0.0.1}"
GEOMETRY="${VNC_GEOMETRY:-1280x800}"

# Wait briefly for private interface IP on cold boot (no-op for 127.0.0.1)
if [ "${BIND_IP}" != "127.0.0.1" ]; then
  for _ in $(seq 1 20); do
    if ip -4 addr show 2>/dev/null | grep -q "${BIND_IP}"; then
      break
    fi
    sleep 1
  done
fi

# Clean stale lock files if no Xtigervnc :1 is alive
if ! pgrep -u "${USER}" -f "Xtigervnc :1" >/dev/null 2>&1; then
  rm -f /tmp/.X1-lock /tmp/.X11-unix/X1
fi

exec /usr/bin/tigervncserver :1 \
  -fg \
  -interface "${BIND_IP}" \
  -geometry "${GEOMETRY}" \
  -depth 24 \
  -desktop "remote-desktop" \
  -xstartup "${HOME}/.vnc/xstartup"
