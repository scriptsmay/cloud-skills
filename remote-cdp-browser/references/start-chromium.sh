#!/usr/bin/env bash
set -euo pipefail

# Template: start persistent headed Chromium with loopback-only CDP on DISPLAY=:1.
# Customize CHROME_BIN and PROFILE_DIR for your host.

export HOME="${HOME:-/home/<USER>}"
export USER="${USER:-<USER>}"
export DISPLAY=:1
export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx

CHROME_BIN="${CHROME_BIN:-/usr/bin/chromium}"
PROFILE_DIR="${PROFILE_DIR:-${HOME}/desktop-browser/profile}"
CDP_PORT="${REMOTE_CDP_PORT:-9222}"

mkdir -p "${PROFILE_DIR}"

# Wait until X11 :1 is ready
for _ in $(seq 1 30); do
  if xdpyinfo -display :1 >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# Clean stale Chromium profile locks if no Chromium process uses this profile
if ! pgrep -u "${USER}" -f "user-data-dir=${PROFILE_DIR}" >/dev/null 2>&1; then
  rm -f "${PROFILE_DIR}/SingletonLock" "${PROFILE_DIR}/SingletonSocket" "${PROFILE_DIR}/SingletonCookie"
fi

exec "${CHROME_BIN}" \
  --user-data-dir="${PROFILE_DIR}" \
  --remote-debugging-address=127.0.0.1 \
  --remote-debugging-port="${CDP_PORT}" \
  --no-first-run \
  --no-default-browser-check \
  --disable-dev-shm-usage \
  --disable-gpu \
  --disable-software-rasterizer \
  --disable-background-timer-throttling \
  --disable-backgrounding-occluded-windows \
  --disable-renderer-backgrounding \
  --lang=zh-CN \
  --window-size=1220,730 \
  --window-position=20,20 \
  --new-window about:blank
