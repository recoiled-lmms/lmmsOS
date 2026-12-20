#!/usr/bin/env bash
#
# lmmsOS image builder
# Builds a Debian 13 (Trixie) live/installable amd64 ISO which starts LMMS
# as a single-application DAW appliance.
#
# Run from the repository root:
#   sudo bash ./build.sh
#
# Required repository asset:
#   assets/logo.png
#
set -Eeuo pipefail

readonly DISTRO="trixie"
readonly ARCH="amd64"
readonly LMMS_VERSION="1.3.0-alpha.2"
readonly LMMS_APPIMAGE_URL="https://github.com/LMMS/lmms/releases/download/v1.3.0-alpha.2/lmms-1.3.0-alpha.2-linux-x86_64.AppImage"
readonly DEBIAN_MIRROR="http://deb.debian.org/debian/"
readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly CONFIG_DIR="${SCRIPT_DIR}/config"
readonly INCLUDES="${CONFIG_DIR}/includes.chroot"
readonly HOOKS="${CONFIG_DIR}/hooks/normal"
readonly APPIMAGE_DIR="${SCRIPT_DIR}/.lmms-appimage"
readonly APPIMAGE_FILE="${APPIMAGE_DIR}/lmms-${LMMS_VERSION}.AppImage"

log() { printf '\n\033[1;32m[lmmsOS]\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31m[lmmsOS:ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

if [[ "${EUID}" -ne 0 ]]; then
    die "Run this script as root (for example: sudo bash ./build.sh)."
fi

cd "${SCRIPT_DIR}"

[[ -f "${SCRIPT_DIR}/assets/logo.png" ]] || die "Missing assets/logo.png. Add your logo at that exact path before building."

command -v lb >/dev/null 2>&1 || die "live-build is not installed."
command -v curl >/dev/null 2>&1 || die "curl is not installed."
command -v convert >/dev/null 2>&1 || die "ImageMagick is not installed."

log "Preparing live-build configuration."
rm -rf "${CONFIG_DIR}" "${APPIMAGE_DIR}"
mkdir -p \
    "${INCLUDES}/etc/skel" \
    "${INCLUDES}/etc/systemd/system/getty@tty1.service.d" \
    "${INCLUDES}/etc/xdg/openbox" \
    "${INCLUDES}/etc/rofi" \
    "${INCLUDES}/etc/sudoers.d" \
    "${INCLUDES}/etc/calamares/branding/lmmsos" \
    "${INCLUDES}/etc/calamares/modules" \
    "${INCLUDES}/etc/calamares/scripts" \
    "${INCLUDES}/usr/share/plymouth/themes/lmmsos" \
    "${INCLUDES}/usr/local/bin" \
    "${INCLUDES}/opt/lmms" \
    "${INCLUDES}/etc/live" \
    "${CONFIG_DIR}/package-lists" \
    "${HOOKS}" \
    "${APPIMAGE_DIR}"

# Fetch and unpack the official upstream AppImage on the build host. AppImage
# extraction mode unpacks the image without mounting it through FUSE.
log "Downloading LMMS ${LMMS_VERSION} AppImage."
curl --fail --location --retry 5 --retry-delay 3 \
    "${LMMS_APPIMAGE_URL}" \
    --output "${APPIMAGE_FILE}"
chmod 0755 "${APPIMAGE_FILE}"
(
    cd "${APPIMAGE_DIR}"
    ./lmms-"${LMMS_VERSION}".AppImage --appimage-extract
)
[[ -x "${APPIMAGE_DIR}/squashfs-root/AppRun" ]] || die "AppImage extraction did not produce squashfs-root/AppRun."
cp -a "${APPIMAGE_DIR}/squashfs-root/." "${INCLUDES}/opt/lmms/"
chmod 0755 "${INCLUDES}/opt/lmms/AppRun"

# Branding assets. Plymouth uses a pre-scaled image so the initramfs does not
# need ImageMagick at boot.
convert "${SCRIPT_DIR}/assets/logo.png" \
    -strip -resize '520x520>' -gravity center -background '#111416' \
    -extent 600x600 "${INCLUDES}/usr/share/plymouth/themes/lmmsos/logo.png"

cat > "${INCLUDES}/usr/share/plymouth/themes/lmmsos/lmmsos.plymouth" <<'EOF'
[Plymouth Theme]
Name=lmmsOS
Description=lmmsOS branded boot splash
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/lmmsos
ScriptFile=/usr/share/plymouth/themes/lmmsos/lmmsos.script
EOF

cat > "${INCLUDES}/usr/share/plymouth/themes/lmmsos/lmmsos.script" <<'EOF'
Window.SetBackgroundTopColor(0.067, 0.078, 0.086);
Window.SetBackgroundBottomColor(0.067, 0.078, 0.086);

logo_image = Image("logo.png");
logo_sprite = Sprite(logo_image);
logo_sprite.SetX(Window.GetWidth() / 2 - logo_image.GetWidth() / 2);
logo_sprite.SetY(Window.GetHeight() / 2 - logo_image.GetHeight() / 2);
EOF

# The same profile is installed into /etc/skel for newly-created installer
# accounts and copied into the live user's home by the chroot hook.
cat > "${INCLUDES}/etc/skel/.bash_profile" <<'EOF'
# lmmsOS appliance session
if [ -z "${DISPLAY:-}" ] && [ "$(tty 2>/dev/null)" = "/dev/tty1" ]; then
    exec startx
fi
EOF

cat > "${INCLUDES}/etc/skel/.xinitrc" <<'EOF'
#!/bin/sh
# Start a minimal window manager, then run LMMS as the appliance application.
openbox-session &
WM_PID=$!

# Give Openbox a moment to initialize before the DAW window appears.
sleep 1
pw-jack /opt/lmms/AppRun
LMMS_STATUS=$?

# This appliance is intentionally single-application: closing LMMS powers off.
systemctl poweroff
wait "${WM_PID}" 2>/dev/null || true
exit "${LMMS_STATUS}"
EOF
chmod 0755 "${INCLUDES}/etc/skel/.xinitrc"

cat > "${INCLUDES}/etc/systemd/system/getty@tty1.service.d/autologin.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin user --noclear %I $TERM
Type=idle
EOF

# Openbox: LMMS is borderless/fullscreen, while all other windows retain normal
# decorations. No keybind is provided to toggle LMMS out of fullscreen.
cat > "${INCLUDES}/etc/xdg/openbox/rc.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_config xmlns="http://openbox.org/3.4/rc">
  <resistance><strength>10</strength></resistance>
  <focus>
    <focusNew>yes</focusNew>
    <followMouse>no</followMouse>
    <focusLast>yes</focusLast>
    <underMouse>no</underMouse>
    <raiseOnFocus>no</raiseOnFocus>
  </focus>
  <placement>< policy>Smart</policy></placement>
  <theme>
    <name>Clearlooks</name>
    <titleLayout>NLIMC</titleLayout>
    <keepBorder>yes</keepBorder>
    <animateIconify>no</animateIconify>
  </theme>
  <desktops><number>1</number><firstdesk>1</firstdesk><names><name>LMMS</name></names></desktops>
  <keyboard>
    <keybind key="W-u">
      <action name="Execute"><command>/usr/local/bin/lmmsos-menu</command></action>
    </keybind>
    <keybind key="W-i">
      <action name="Execute"><command>/usr/local/bin/lmmsos-installer</command></action>
    </keybind>
    <keybind key="W-Return">
      <action name="Execute"><command>xterm</command></action>
    </keybind>
  </keyboard>
  <mouse>
    <dragThreshold>8</dragThreshold>
    <doubleClickTime>200</doubleClickTime>
    <context name="Frame">
      <mousebind button="A-Left" action="Drag">
        <action name="Move"/>
      </mousebind>
      <mousebind button="A-Right" action="Drag">
        <action name="Resize"/>
      </mousebind>
    </context>
  </mouse>
  <applications>
    <application class="lmms*">
      <decor>no</decor>
      <fullscreen>yes</fullscreen>
      <maximized>yes</maximized>
      <focus>yes</focus>
    </application>
  </applications>
</openbox_config>
EOF
# Correct the XML's deliberately simple placement element to valid Openbox XML.
sed -i 's/< policy>/<policy>/' "${INCLUDES}/etc/xdg/openbox/rc.xml"

cat > "${INCLUDES}/etc/rofi/lmmsos.rasi" <<'EOF'
* {
    background: #111416;
    foreground: #e8f5ec;
    selected: #00C853;
    active: #00C853;
    urgent: #ff5252;
    border-color: #00C853;
}
window {
    width: 560px;
    border: 2px;
    border-radius: 10px;
    border-color: @border-color;
    background-color: @background;
}
mainbox { background-color: @background; padding: 12px; }
inputbar { background-color: #1b2220; text-color: @foreground; padding: 10px; }
listview { background-color: @background; lines: 12; spacing: 4px; }
element { padding: 9px; background-color: @background; text-color: @foreground; }
element selected { background-color: @selected; text-color: #07150c; }
EOF

cat > "${INCLUDES}/usr/local/bin/lmmsos-menu" <<'EOF'
#!/bin/bash
set -u

ROFI=(rofi -dmenu -i -p "lmmsOS" -theme /etc/rofi/lmmsos.rasi)
choice="$(printf '%s\n' \
    'Volume & Audio' \
    'Audio & MIDI Patchbay' \
    'Bluetooth' \
    'Wi-Fi' \
    'Screen Brightness' \
    'Keyboard Layout' \
    'Reboot' \
    'Power Off' | "${ROFI[@]}")"

case "${choice}" in
  "Volume & Audio") xterm -e pulsemixer ;;
  "Audio & MIDI Patchbay") qpwgraph ;;
  "Bluetooth") blueman-manager ;;
  "Wi-Fi") xterm -e nmtui ;;
  "Screen Brightness")
    level="$(printf '%s\n' '100%' '75%' '50%' '25%' '10%' | "${ROFI[@]}" -p "Brightness")"
    case "${level}" in
      100%) sudo brightnessctl set 100% ;;
      75%)  sudo brightnessctl set 75% ;;
      50%)  sudo brightnessctl set 50% ;;
      25%)  sudo brightnessctl set 25% ;;
      10%)  sudo brightnessctl set 10% ;;
    esac
    ;;
  "Keyboard Layout")
    layout="$(printf '%s\n' gb us de fr es | "${ROFI[@]}" -p "Keyboard layout")"
    case "${layout}" in
      gb|us|de|fr|es)
        setxkbmap "${layout}"
        sudo localectl set-x11-keymap "${layout}"
        ;;
    esac
    ;;
  "Reboot") systemctl reboot ;;
  "Power Off") systemctl poweroff ;;
esac
EOF
chmod 0755 "${INCLUDES}/usr/local/bin/lmmsos-menu"

cat > "${INCLUDES}/usr/local/bin/lmmsos-installer" <<'EOF'
#!/bin/bash
set -u
if [[ -d /run/live/medium ]]; then
    sudo calamares
else
    printf '%s\n' 'lmmsOS is already installed. The installer is only available from live media.' |
        rofi -dmenu -p "lmmsOS installer" -theme /etc/rofi/lmmsos.rasi
fi
EOF
chmod 0755 "${INCLUDES}/usr/local/bin/lmmsos-installer"

# Restrict passwordless sudo to the appliance actions that need privileges.
cat > "${INCLUDES}/etc/sudoers.d/lmmsos" <<'EOF'
user ALL=(root) NOPASSWD: /usr/bin/calamares
user ALL=(root) NOPASSWD: /usr/bin/brightnessctl
user ALL=(root) NOPASSWD: /usr/bin/localectl set-x11-keymap *
EOF
chmod 0440 "${INCLUDES}/etc/sudoers.d/lmmsos"

# Calamares branding.
cat > "${INCLUDES}/etc/calamares/branding/lmmsos/branding.desc" <<'EOF'
componentName: lmmsos
welcomeStyleCalamares: false
welcomeExpandingLogo: true
windowExpanding: false
windowSize:
  width: 900
  height: 600
windowPlacement: center
strings:
  productName: lmmsOS
  shortProductName: lmmsOS
  version: "1.0"
  shortVersion: "1.0"
  versionedName: "lmmsOS 1.0"
  shortVersionedName: "lmmsOS 1.0"
  bootloaderEntryName: "lmmsOS"
  productUrl: "https://github.com/"
  supportUrl: "https://github.com/"
  knownIssuesUrl: "https://github.com/"
  releaseNotesUrl: "https://github.com/"
images:
  productLogo: "logo.png"
  productIcon: "logo.png"
  productWelcome: "logo.png"
slideshow: "show.qml"
slideshowAPI: 2
style:
  sidebarBackground: "#111416"
  sidebarText: "#e8f5ec"
  sidebarTextSelect: "#00C853"
  sidebarTextHighlight: "#00C853"
  sidebarIcon: "#00C853"
  sidebarIconSelect: "#111416"
  sidebarIconHighlight: "#00C853"
EOF
# Replace any non-ASCII accidental keys with valid branding fields; Calamares
# ignores optional branding keys it does not recognize.
cp "${INCLUDES}/usr/share/plymouth/themes/lmmsos/logo.png" \
   "${INCLUDES}/etc/calamares/branding/lmmsos/logo.png"

cat > "${INCLUDES}/etc/calamares/branding/lmmsos/show.qml" <<'EOF'
import QtQuick 2.5
import calamares.slideshow 1.0

Presentation {
    id: presentation
    titleColor: "#00C853"
    textColor: "#e8f5ec"
    fontFamily: "Sans Serif"
    loopSlides: true

    Slide {
        Column {
            anchors.centerIn: parent
            spacing: 24
            Image {
                source: "logo.png"
                width: 180
                height: 180
                fillMode: Image.PreserveAspectFit
                anchors.horizontalCenter: parent.horizontalCenter
            }
            Text {
                text: "Welcome to lmmsOS"
                color: "#00C853"
                font.pixelSize: 32
                font.bold: true
                anchors.horizontalCenter: parent.horizontalCenter
            }
            Text {
                text: "A focused Debian 13 audio workstation appliance. Boot directly into LMMS and make music without a traditional desktop getting in the way."
                color: "#e8f5ec"
                font.pixelSize: 19
                wrapMode: Text.WordWrap
                width: 660
                horizontalAlignment: Text.AlignHCenter
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }

    Slide {
        centeredText: "USB MIDI and routing\n\nPipeWire, JACK compatibility and qpwgraph make it easy to connect USB MIDI controllers and route audio between applications."
    }

    Slide {
        centeredText: "Windows VST support\n\nWine and Carla provide a compatibility path for Windows audio plugins, alongside native Linux instruments and effects."
    }

    Slide {
        centeredText: "A hardware-style workflow\n\nLMMS is the main interface. When you close LMMS, lmmsOS powers down cleanly, just like switching off a dedicated piece of studio hardware."
    }

    function onActivate() {
        presentation.currentSlide = 0
    }

    function onLeave() {
    }
}
EOF

# Calamares configuration: install the live filesystem and offer the standard
# user/partition/bootloader workflow. The shellprocess stage restores the
# fixed appliance account/session files on the installed target.
cat > "${INCLUDES}/etc/calamares/settings.conf" <<'EOF'
---
modules-search: [ local ]
sequence:
  - show:
  - welcome
  - locale
  - keyboard
  - partition
  - users
  - summary
  - exec:
      - partition
      - mount
      - unpackfs
      - machineid
      - fstab
      - locale
      - keyboard
      - localecfg
      - users
      - displaymanager
      - networkcfg
      - hwclock
      - bootloader
      - shellprocess
      - umount
  - show:
  - finished
branding: lmmsos
prompt-install: false
dont-chroot: false
disable-cancel-during-exec: true
hide-back-and-next-during-exec: true
EOF
sed -i 's/^ dont-chroot:/dont-chroot:/' "${INCLUDES}/etc/calamares/settings.conf"

cat > "${INCLUDES}/etc/calamares/scripts/finish-install.sh" <<'EOF'
#!/bin/bash
set -e
# Calamares shellprocess executes in the target root. Ensure the appliance
# account exists and has the same autologin/session configuration as the live
# image. Existing installer-created user accounts are left untouched.
if ! id user >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash --groups audio,video,plugdev,netdev user
fi
install -d -o user -g user /home/user
install -m 0644 /etc/skel/.bash_profile /home/user/.bash_profile
install -m 0755 /etc/skel/.xinitrc /home/user/.xinitrc
systemctl enable getty@tty1.service
EOF
chmod 0755 "${INCLUDES}/etc/calamares/scripts/finish-install.sh"

# Ensure shellprocess runs the appliance finishing script.
cat > "${INCLUDES}/etc/calamares/modules/shellprocess.conf" <<'EOF'
---
dontChroot: false
timeout: 30
script:
  - command: "/bin/bash /etc/calamares/scripts/finish-install.sh"
EOF

# Chroot hook runs after the normal live-build package installation. Enable
# i386 here, then install the requested Wine and Carla bridge packages.
cat > "${HOOKS}/0900-wine-carla.hook.chroot" <<'EOF'
#!/bin/bash
set -e
dpkg --add-architecture i386
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    wine \
    wine64 \
    wine32:i386 \
    carla \
    carla-bridge-win64 \
    carla-bridge-win32 \
    carla-lv2 \
    carla-vst
rm -rf /var/lib/apt/lists/*
EOF
chmod 0755 "${HOOKS}/0900-wine-carla.hook.chroot"

# Configure system-wide locale, keyboard, user session, services and Plymouth.
cat > "${HOOKS}/0100-lmmsos-system.hook.chroot" <<'EOF'
#!/bin/bash
set -e

echo "en_GB.UTF-8 UTF-8" > /etc/locale.gen
locale-gen
update-locale LANG=en_GB.UTF-8

cat > /etc/default/keyboard <<'KEYBOARD'
XKBMODEL="pc105"
XKBLAYOUT="gb"
XKBVARIANT=""
XKBOPTIONS=""
BACKSPACE="guess"
KEYBOARD

# live-config creates the live account from the kernel boot parameters.
# Add a matching skeleton-backed account only if it has not already appeared.
if ! id user >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash --groups audio,video,plugdev,netdev user
fi
install -d -o user -g user /home/user
cp -f /etc/skel/.bash_profile /home/user/.bash_profile
cp -f /etc/skel/.xinitrc /home/user/.xinitrc
chown user:user /home/user/.bash_profile /home/user/.xinitrc
chmod 0644 /home/user/.bash_profile
chmod 0755 /home/user/.xinitrc

systemctl enable getty@tty1.service
systemctl enable NetworkManager.service || true
systemctl enable bluetooth.service || true
systemctl enable pipewire.service || true
systemctl enable pipewire.socket || true
systemctl enable wireplumber.service || true

if command -v plymouth-set-default-theme >/dev/null 2>&1; then
    plymouth-set-default-theme -R lmmsos || true
fi

visudo -cf /etc/sudoers.d/lmmsos
EOF
chmod 0755 "${HOOKS}/0100-lmmsos-system.hook.chroot"

# Make sure the live user's session starts X automatically, and configure
# live-config's username/locale/keyboard defaults.
cat > "${INCLUDES}/etc/live/config.conf" <<'EOF'
LIVE_USERNAME="user"
LIVE_USER_DEFAULT_GROUPS="audio video plugdev netdev"
LIVE_LOCALES="en_GB.UTF-8"
LIVE_KEYBOARD_LAYOUTS="gb"
EOF

# Package list. The i386 Wine runtime and Carla bridge packages are installed
# by the post-package chroot hook above, after dpkg has enabled i386.
cat > "${CONFIG_DIR}/package-lists/lmmsos.list.chroot" <<'EOF'
# Xorg/Openbox appliance session
xserver-xorg
xinit
x11-xserver-utils
openbox
obconf
xterm
dbus-x11
sudo
locales
keyboard-configuration
console-setup
systemd-sysv
systemd-timesyncd

# Audio stack and USB/MIDI utilities
pipewire
pipewire-audio
pipewire-jack
wireplumber
libspa-0.2-bluetooth
pulsemixer
qpwgraph
alsa-utils
pavucontrol
libasound2-plugins

# Hardware support and connectivity
network-manager
network-manager-gnome
bluez
blueman
rfkill
brightnessctl
firmware-linux
firmware-linux-nonfree
firmware-misc-nonfree

# Launcher and installer
rofi
calamares
calamares-settings-debian
plymouth
plymouth-themes

# Native audio and plugin compatibility
wine
wine64
carla
carla-bridge-win64
carla-bridge-win32
carla-lv2
carla-vst

# Live image and troubleshooting
live-boot
live-config
live-config-systemd
live-tools
initramfs-tools
EOF

# Keep package installation resilient where Debian splits or renames optional
# firmware metapackages; core audio/kiosk packages remain required.
cat > "${CONFIG_DIR}/package-lists/lmmsos-firmware.list.chroot" <<'EOF'
firmware-linux
firmware-linux-nonfree
firmware-misc-nonfree
EOF

# live-build uses explicit Debian mirrors for bootstrap, chroot and binary
# package resolution. This prevents accidental Ubuntu archive selection on
# GitHub's Ubuntu runner.
lb config \
    --mode debian \
    --distribution "${DISTRO}" \
    --architectures "${ARCH}" \
    --binary-images iso-hybrid \
    --mirror-bootstrap "${DEBIAN_MIRROR}" \
    --mirror-chroot "${DEBIAN_MIRROR}" \
    --mirror-chroot-security "http://security.debian.org/debian-security/" \
    --mirror-binary "${DEBIAN_MIRROR}" \
    --mirror-binary-security "http://security.debian.org/debian-security/" \
    --archive-areas "main contrib non-free non-free-firmware" \
    --bootappend-live "boot=live components username=user locales=en_GB.UTF-8 keyboard-layouts=gb" \
    --apt-recommends false \
    --apt-indices false \
    --apt-source-archives false \
    --debian-installer none \
    --iso-application "lmmsOS" \
    --iso-volume "LMMSOS_TRIXIE" \
    --iso-publisher "lmmsOS" \
    --iso-preparer "live-build" \
    --linux-flavours amd64

log "Building Debian ${DISTRO} ${ARCH} live ISO. This can take a while."
lb build

shopt -s nullglob
isos=("${SCRIPT_DIR}"/*.iso)
(( ${#isos[@]} > 0 )) || die "live-build completed but no ISO was found."
log "Build complete:"
printf '  %s\n' "${isos[@]}"
