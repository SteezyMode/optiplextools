# Night Light + Epson EB-X12 remote

Small standalone GTK3 tray utility developed and used on a 2014 Mac mini running Xubuntu/Xfce (Chicagofier), with an Epson EB-X12 as its display. No timer, location detection, internet connection or continuously running Redshift daemon.

## Install / restore

Run from a local X11 desktop session, as the desktop user, not root. Quit an existing Night Light instance from its tray menu first, and disable any separately running Redshift GTK/autostart to prevent conflicts. Connect the Epson with a USB-A to USB-B printer cable, and configure its Extended > USB Type B setting to Link 21L. HDMI or VGA continues to carry the actual display.

```bash
git clone https://github.com/SteezyMode/optiplextools.git
cd optiplextools/night-light-epson
bash install.sh
gtk-launch night-light
```

The installer installs dependencies via apt, the GUI in ~/.local/bin/night-light, the USB helper in /usr/local/bin/epson-control, a device-specific udev uaccess rule, and both desktop and login/autostart launchers. It backs up pre-existing target files, retains ~/.config/night-light-state, and does not reboot or change any projector settings during installation. Read the installer before running it. The installer is reconstructed from the working manual setup and syntax-checked, not yet run end-to-end on physical hardware.

## Controls

- Left-click the moon tray icon to open/hide the window. Closing the window hides it to tray. Display opens first every time.
- **Display:** live 2000–6500 K color temperature and 20–100% software brightness sliders, reset to 6500 K and 100%, persist across logins. Color and image brightness are adjusted via Redshift's one-shot XRandR gamma-ramp mode, not projector lamp power.
- **Projector:** physical Normal/Eco lamp buttons, Menu, Back, Enter and arrow buttons. Clicking Menu automatically moves the window to the bottom-right of the current display so it does not obscure the projector's OSD.
- Right-click tray icon for display settings, reset or quit. If the icon is missing, add the Xfce Status Tray Plugin.

## Epson USB protocol and limitations

USB device 04b8:0514, interface 2, OUT endpoint 0x04. Commands are ESC/VP21 strings terminated with CR. The manual setup confirmed Eco, Normal, opening the menu and the window repositioning on the actual EB-X12. Other navigation buttons are present but their individual operation has not been confirmed.

```bash
epson-control LUMINANCE 00  # Normal
epson-control LUMINANCE 01  # Eco
epson-control KEY 03        # Menu
```

This USB interface has no IN endpoint, so commands are sent without reliable readback. The GUI deliberately reports "Sent" rather than pretending to know lamp mode or current settings. For troubleshooting, run the helper from a terminal; permission failures may require reconnecting the USB cable or logging out/in. Only a locally active desktop user gets USB access via udev. The GUI does not run as root.

The separately configured Logitech K400 power hotkey (/usr/local/bin/k400-ebx12-hotkey and k400-ebx12-hotkey.service) is not installed, altered or removed by this utility. Avoid invoking it simultaneously with projector commands.

## Removal

Reset Display from the tray before quitting. Then remove the desktop app and autostart:

```bash
rm -f ~/.local/bin/night-light ~/.local/share/applications/night-light.desktop ~/.config/autostart/night-light.desktop
```

If no other local utility needs the USB helper or rule, additionally remove them and reload udev:

```bash
sudo rm -f /usr/local/bin/epson-control /etc/udev/rules.d/70-epson-projector.rules
sudo udevadm control --reload-rules
```

Reconnect the USB cable to remove the old permission tag. Keep the saved state if reinstalling later, or delete ~/.config/night-light-state to start fresh. No other system services are affected.
