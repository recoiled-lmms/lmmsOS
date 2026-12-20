#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(pwd)"
WORK_DIR="$ROOT_DIR/work"

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cd "$WORK_DIR"

# 1. Configure Debian 13 (Trixie) Live-Build
lb config \
  --distribution trixie \
  --architectures amd64 \
  --binary-images iso-hybrid \
  --bootappend-live "boot=live components quiet splash locales=en_GB.UTF-8 keyboard-layouts=gb" \
  --debian-installer none \
  --archive-areas "main contrib non-free non-free-firmware" \
  --iso-application "lmmsOS" \
  --iso-volume "LMMSOS_LIVE" \
  --memtest none

# 2. Package List (X11, Openbox, PipeWire, Wine+Carla, Rofi, Calamares, Plymouth)
mkdir -p config/package-lists
cat << 'EOF' > config/package-lists/lmmsos.list.chroot
# Display & Window Manager
xorg
xinit
openbox
x11-xserver-utils
xterm
rofi
unclutter-xfixes

# Audio & Pro-Audio Routing
pipewire-audio
pipewire-jack
wireplumber
libspa-0.2-bluetooth
pulsemixer

# Windows VST Support (Wine + Carla)
wine
wine64
carla
carla-bridge-win64
carla-bridge-win32
carla-lv2
carla-vst

# Hardware, Networking & Utilities
network-manager
blueman
brightnessctl
plymouth
plymouth-themes
ca-certificates
curl
sudo

# Live Installer
calamares
calamares-settings-debian
EOF

# 3. Download & Extract LMMS 1.3.0-alpha.2 AppImage directly into /opt/lmms
mkdir -p config/includes.chroot/opt/lmms
echo "Fetching LMMS 1.3.0-alpha.2 AppImage from GitHub Releases..."
APPIMAGE_URL=$(curl -s "https://github.com" \

  | jq -r '.assets[] | select(.name | test("linux.*x86_64.*\\.AppImage$"; "i")) | .browser_download_url' \
  | head -n 1)

if [ -z "$APPIMAGE_URL" ] || [ "$APPIMAGE_URL" = "null" ]; then
  echo "ERROR: Could not resolve LMMS 1.3.0-alpha.2 AppImage URL."
  exit 1
fi

curl -L "$APPIMAGE_URL" -o /tmp/lmms.AppImage
chmod +x /tmp/lmms.AppImage
cd /tmp
./lmms.AppImage --appimage-extract
cp -a squashfs-root/. "$WORK_DIR/config/includes.chroot/opt/lmms/"
rm -rf /tmp/lmms.AppImage /tmp/squashfs-root
cd "$WORK_DIR"

# 4. Super + U Utilities Script (/usr/local/bin/lmmsos-utils)
mkdir -p config/includes.chroot/usr/local/bin
cat << 'EOF' > config/includes.chroot/usr/local/bin/lmmsos-utils
#!/usr/bin/env bash

CHOICE=$(printf "Volume & Audio\nBluetooth\nWi-Fi\nBrightness\nKeyboard Layout\nReboot\nPower Off" | rofi -dmenu -i -p "lmmsOS Utilities")

case "$CHOICE" in
  "Volume & Audio")
    xterm -T "Audio Mixer" -e pulsemixer
    ;;
  "Bluetooth")
    blueman-manager
    ;;
  "Wi-Fi")
    xterm -T "Wi-Fi Setup" -e nmtui
    ;;
  "Brightness")
    LEVEL=$(printf "100%%\n75%%\n50%%\n25%%\n10%%" | rofi -dmenu -i -p "Brightness")
    [ -n "$LEVEL" ] && brightnessctl set "$LEVEL"
    ;;
  "Keyboard Layout")
    LAYOUT=$(printf "gb (UK)\nus (US)\nde (German)\nfr (French)\nes (Spanish)" | rofi -dmenu -i -p "Keyboard" | awk '{print $1}')
    if [ -n "$LAYOUT" ]; then
      setxkbmap "$LAYOUT"
      sudo localectl set-x11-keymap "$LAYOUT" 2>/dev/null || true
    fi
    ;;
  "Reboot")
    systemctl reboot
    ;;
  "Power Off")
    systemctl poweroff
    ;;
esac
EOF
chmod +x config/includes.chroot/usr/local/bin/lmmsos-utils

# 5. Super + I Live Installer Wrapper (/usr/local/bin/lmmsos-install)
cat << 'EOF' > config/includes.chroot/usr/local/bin/lmmsos-install
#!/usr/bin/env bash
if [ -d /run/live/medium ]; then
  sudo calamares
else
  rofi -e "lmmsOS is already installed on this drive!"
fi
EOF
chmod +x config/includes.chroot/usr/local/bin/lmmsos-install

# 6. User Skeleton (/etc/skel) -> Openbox Kiosk Rules, Keybinds & Kiosk Shutdown Loop
mkdir -p config/includes.chroot/etc/skel/.config/openbox

cat << 'EOF' > config/includes.chroot/etc/skel/.config/openbox/rc.xml
<?xml version="1.0" encoding="UTF-8"?>
<openbox_config xmlns="http://openbox.org" xmlns:xi="http://w3.org">
  <resistance>
    <strength>10</strength>
    <screen_edge_strength>20</screen_edge_strength>
  </resistance>
  <focus>
    <focusNew>yes</focusNew>
    <followMouse>no</followMouse>
  </focus>
  <desktops>
    <number>1</number>
    <firstdesk>1</firstdesk>
  </desktops>
  <keyboard>
    <keybind key="W-u">
      <action name="Execute">
        <command>/usr/local/bin/lmmsos-utils</command>
      </action>
    </keybind>
    <keybind key="W-i">
      <action name="Execute">
        <command>/usr/local/bin/lmmsos-install</command>
      </action>
    </keybind>
    <keybind key="A-Tab">
      <action name="NextWindow"/>
    </keybind>
  </keyboard>
  <applications>
    <application name="lmms*">
      <decor>no</decor>
      <fullscreen>yes</fullscreen>
      <maximized>true</maximized>
    </application>
    <application class="*">
      <decor>yes</decor>
    </application>
  </applications>
</openbox_config>
EOF

cat << 'EOF' > config/includes.chroot/etc/skel/.xinitrc
#!/usr/bin/env bash
setxkbmap gb
xset s off -dpms
openbox-session &
sleep 1

# Launch LMMS via PipeWire-JACK; closing LMMS powers off the device
pw-jack /opt/lmms/AppRun
systemctl poweroff
EOF
chmod +x config/includes.chroot/etc/skel/.xinitrc

cat << 'EOF' > config/includes.chroot/etc/skel/.bash_profile
if [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
  exec startx
fi
EOF

# 7. Custom Plymouth Boot Splash with your logo.png
if [ -f "$ROOT_DIR/assets/logo.png" ]; then
  THEME_DIR="config/includes.chroot/usr/share/plymouth/themes/lmmsos"
  mkdir -p "$THEME_DIR"
  cp "$ROOT_DIR/assets/logo.png" "$THEME_DIR/logo.png"

  cat << 'EOF' > "$THEME_DIR/lmmsos.plymouth"
[Plymouth Theme]
Name=lmmsOS
Description=lmmsOS Boot Splash
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/lmmsos
ScriptFile=/usr/share/plymouth/themes/lmmsos/lmmsos.script
EOF

  cat << 'EOF' > "$THEME_DIR/lmmsos.script"
Window.SetBackgroundTopColor(0.067, 0.078, 0.086);
Window.SetBackgroundBottomColor(0.067, 0.078, 0.086);
logo.image = Image("logo.png");
logo.sprite = Sprite(logo.image);
logo.sprite.SetX(Window.GetWidth() / 2 - logo.image.GetWidth() / 2);
logo.sprite.SetY(Window.GetHeight() / 2 - logo.image.GetHeight() / 2);
EOF
fi

# 8. Chroot Hook: Enable Multiarch (i386 for 32-bit VSTs), Auto-Login, and Plymouth
mkdir -p config/hooks/live
cat << 'EOF' > config/hooks/live/0100-lmmsos-setup.hook.chroot
#!/usr/bin/env bash
set -e

# Enable 32-bit architecture for Windows VST compatibility
dpkg --add-architecture i386
apt-get update
apt-get install -y --no-install-recommends wine32:i386 || true

# Copy /etc/skel to live user if created, and configure tty1 autologin
mkdir -p /etc/systemd/system/getty@tty1.service.d
cat << 'AUTOLOGIN' > /etc/systemd/system/getty@tty1.service.d/autologin.conf
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin user --noclear %I $TERM
AUTOLOGIN

# Ensure user 'user' exists for installed system too and has passwordless sudo for utils/installer
if ! id -u user >/dev/null 2>&1; then
  useradd -m -s /bin/bash -G audio,video,netdev,bluetooth,sudo user
  echo "user:lmms" | chpasswd
fi
cp -rn /etc/skel/. /home/user/
chown -R user:user /home/user
echo "user ALL=(ALL) NOPASSWD: /usr/bin/calamares, /usr/bin/localectl" > /etc/sudoers.d/lmmsos

# Activate custom Plymouth theme if present
if [ -f /usr/share/plymouth/themes/lmmsos/lmmsos.plymouth ]; then
  plymouth-set-default-theme -R lmmsos
fi
EOF
chmod +x config/hooks/live/0100-lmmsos-setup.hook.chroot

# 9. Build the ISO
lb build
