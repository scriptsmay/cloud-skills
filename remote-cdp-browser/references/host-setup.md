# Remote Host Provisioning Reference (Ubuntu 24.04 x86_64 / ARM64)

Complete template for provisioning a persistent virtual desktop (`XFCE + TigerVNC + noVNC`) and headed Chromium (`127.0.0.1:9222`) managed by `systemd --user` with `loginctl enable-linger`.

## 1. Install Packages

```bash
sudo DEBIAN_FRONTEND=noninteractive apt-get update
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  xfce4 xfce4-terminal dbus-x11 x11-xserver-utils x11-utils xdotool xclip xauth \
  tigervnc-standalone-server tigervnc-common tigervnc-tools novnc websockify python3-numpy \
  fonts-noto-cjk fonts-noto-color-emoji \
  fcitx5 fcitx5-pinyin fcitx5-chinese-addons fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 im-config
```

### Non-Snap Chromium on Ubuntu 24.04 ARM64 / x86_64

Official Google Chrome Linux `.deb` is x86_64-only. On ARM64 (or when you prefer non-Snap upstream Chromium without the `Chrome for Testing` banner), install Chromium from `xtradeb/apps` pinned strictly to `chromium*`:

```bash
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x5301FA4FD93244FBC6F6149982BB6851C64F6880" \
  | gpg --dearmor | sudo tee /etc/apt/keyrings/xtradeb-apps.gpg >/dev/null
sudo chmod 644 /etc/apt/keyrings/xtradeb-apps.gpg

echo "deb [signed-by=/etc/apt/keyrings/xtradeb-apps.gpg] https://ppa.launchpadcontent.net/xtradeb/apps/ubuntu noble main" \
  | sudo tee /etc/apt/sources.list.d/xtradeb-apps.list >/dev/null

sudo tee /etc/apt/preferences.d/xtradeb-chromium >/dev/null <<'EOF'
Package: *
Pin: release o=LP-PPA-xtradeb-apps
Pin-Priority: 100

Package: chromium chromium-common chromium-l10n chromium-driver
Pin: release o=LP-PPA-xtradeb-apps
Pin-Priority: 600
EOF

sudo apt-get update && sudo apt-get install -y --no-install-recommends chromium chromium-l10n
```

### Ubuntu 24.04 AppArmor `userns` Profile (Keep Browser Sandbox Enabled)

Avoid `--no-sandbox`. Grant `userns` only to the Chromium binary:

```bash
sudo tee /etc/apparmor.d/chromium-xtradeb >/dev/null <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile chromium-xtradeb /usr/lib/chromium/chromium flags=(unconfined) {
  userns,
  include if exists <local/chromium-xtradeb>
}
EOF
sudo apparmor_parser -r /etc/apparmor.d/chromium-xtradeb
```

## 2. VNC & noVNC Tuning

`~/.vnc/tigervnc.conf`:

```perl
$localhost = "yes"; # Use "no" only when binding strictly to a private VPN/Tailscale interface
$AlwaysShared = "yes";
$SecurityTypes = "VncAuth,TLSVnc";
$vncPasswdFile = "$ENV{HOME}/.vnc/passwd";
1;
```

`~/.vnc/xstartup` (`chmod +x`):

```sh
#!/bin/sh
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx

xset s off || true
xset -dpms || true
xset s noblank || true
command -v fcitx5 >/dev/null 2>&1 && fcitx5 -d --replace >/dev/null 2>&1 &

mkdir -p "$HOME/.config/xfce4/xfconf/xfce-perchannel-xml"
if [ ! -f "$HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml" ]; then
  cat > "$HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="use_compositing" type="bool" value="false"/>
  </property>
</channel>
EOF
fi

exec dbus-launch --exit-with-session startxfce4
```

`~/desktop-browser/novnc-web/index.html` (symlink static assets from `/usr/share/novnc/*` alongside it):

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta http-equiv="refresh" content="0; url=vnc.html?resize=scale&quality=3&compression=6&autoconnect=1">
  <title>Remote Desktop</title>
</head>
<body>
  <p>Redirecting to <a href="vnc.html?resize=scale&quality=3&compression=6&autoconnect=1">noVNC</a>...</p>
</body>
</html>
```

Generate a random VNC password (`chmod 600 ~/.vnc/passwd`, never commit):

```bash
vncpasswd
```

## 3. Systemd User Units (`loginctl enable-linger <USER>`)

Place under `~/.config/systemd/user/`:

`remote-vnc.service`:

```ini
[Unit]
Description=Persistent XFCE Desktop via TigerVNC (:1)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/home/<USER>/desktop-browser/start-vnc.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
```

`remote-novnc.service`:

```ini
[Unit]
Description=noVNC WebSocket Proxy (:6080)
After=remote-vnc.service
Requires=remote-vnc.service

[Service]
Type=simple
ExecStart=/usr/bin/websockify --web /home/<USER>/desktop-browser/novnc-web 127.0.0.1:6080 127.0.0.1:5901
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
```

`remote-chromium.service`:

```ini
[Unit]
Description=Persistent Chromium with Loopback CDP (127.0.0.1:9222)
After=remote-vnc.service
Wants=remote-vnc.service

[Service]
Type=simple
ExecStart=/home/<USER>/desktop-browser/start-chromium.sh
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
```

Enable and start:

```bash
sudo loginctl enable-linger "<USER>"
systemctl --user daemon-reload
systemctl --user enable --now remote-vnc.service remote-novnc.service remote-chromium.service
```

## 4. Nginx HTTPS Reverse Proxy with Basic Auth (Optional Public Handoff URL)

Generate Basic Auth file (never commit):

```bash
openssl passwd -apr1 "<STRONG_PASSWORD>" | awk '{print "<AUTH_USER>:"$0}' | sudo tee /etc/nginx/.htpasswd-desk >/dev/null
sudo chown root:www-data /etc/nginx/.htpasswd-desk
sudo chmod 640 /etc/nginx/.htpasswd-desk
```

`/etc/nginx/sites-available/<YOUR_DOMAIN>`:

```nginx
server {
    listen 80;
    server_name <YOUR_DOMAIN>;
    location / { return 301 https://$host$request_uri; }
}

server {
    listen 443 ssl http2;
    server_name <YOUR_DOMAIN>;

    ssl_certificate     <SSL_CERT_PATH>;
    ssl_certificate_key <SSL_KEY_PATH>;
    ssl_protocols TLSv1.2 TLSv1.3;

    add_header X-Robots-Tag "noindex, nofollow" always;
    auth_basic "Remote Desktop";
    auth_basic_user_file /etc/nginx/.htpasswd-desk;

    location / {
        proxy_pass http://127.0.0.1:6080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header Authorization "";
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $connection_upgrade;
        proxy_read_timeout 86400s;
        proxy_send_timeout 86400s;
        proxy_buffering off;
        proxy_cache off;
    }
}
```
