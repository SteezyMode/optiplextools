#!/usr/bin/env bash
# Run as the desktop user, not as root.
set -euo pipefail
cd -- "$(dirname -- "$0")"
if (( EUID == 0 )); then
    echo "Run bash install.sh as your desktop user (not sudo)." >&2
    exit 1
fi
if [[ "${XDG_SESSION_TYPE:-}" == wayland ]]; then
    echo "This utility requires an X11 desktop." >&2
    exit 1
fi
if pgrep -u "$UID" -f '^/usr/bin/python3 .*/night-light( tray)?$' >/dev/null; then
    echo "Quit the existing Night Light tray app before upgrading." >&2
    exit 1
fi

sudo apt install -y redshift python3-gi gir1.2-gtk-3.0 python3-usb
install -d "$HOME/.local/bin" "$HOME/.local/share/applications" "$HOME/.config/autostart"
backup=$(mktemp -d "$HOME/.config/night-light-backup.XXXXXXXX")
for path in "$HOME/.local/bin/night-light" "$HOME/.local/share/applications/night-light.desktop" "$HOME/.config/autostart/night-light.desktop"; do
    if [[ -f "$path" ]]; then cp -a --parents "$path" "$backup"; fi
done
for path in /usr/local/bin/epson-control /etc/udev/rules.d/70-epson-projector.rules; do
    if sudo test -f "$path"; then sudo cp -a --parents "$path" "$backup"; fi
done
install -m 755 night-light "$HOME/.local/bin/night-light"
sudo install -m 755 epson-control /usr/local/bin/epson-control
sudo install -m 644 70-epson-projector.rules /etc/udev/rules.d/70-epson-projector.rules

cat > "$HOME/.local/share/applications/night-light.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Night Light
Exec="$HOME/.local/bin/night-light"
Icon=weather-clear-night
Terminal=false
Categories=Settings;
EOF
cat > "$HOME/.config/autostart/night-light.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Night Light
Exec="$HOME/.local/bin/night-light" tray
Icon=weather-clear-night
Terminal=false
EOF

sudo udevadm control --reload-rules
sudo udevadm trigger --action=change --subsystem-match=usb --attr-match=idVendor=04b8 --attr-match=idProduct=0514
sudo udevadm settle
echo "Installed. Existing files backed up under $backup."
echo "Start with gtk-launch night-light, or use the Start menu."
echo "If USB access is denied, unplug/reconnect only the USB cable or log out/in."
