#!/usr/bin/env bash
# Install the OptiPlex 7070 / AD106M boot-time BAR workaround.
set -euo pipefail

readonly SERVICE=optiplex-4070m.service
readonly RUNNER=/usr/local/sbin/optiplex-4070m
readonly UNIT=/etc/systemd/system/$SERVICE
# Retain the original tested filename, so the installer can adopt the manual fix.
readonly GUARD=/etc/modprobe.d/99-4070m-test.conf
readonly MARKER='Managed by optiplextools/4070m-bar-fix'
readonly GPU=/sys/bus/pci/devices/0000:01:00.0
readonly KERNEL="$(uname -r)"
BACKEND=auto
IMAGE=''
REPLACE=0
RESTORE=0

usage() {
    cat <<'HELP'
Usage:
  sudo bash 4070m-fix.sh install [--backend auto|initramfs-tools|dracut|mkinitcpio]
                                [--image PATH] [--replace-existing]
  bash 4070m-fix.sh status
  sudo bash 4070m-fix.sh uninstall [--restore-driver] [--backend ...] [--image PATH]

Install is for a Dell OptiPlex 7070 with NVIDIA device 10de:2860 at 01:00.0.
The installer does not install NVIDIA drivers, flash firmware, change power
or clocks, or reboot. Existing manually installed files require explicit
--replace-existing; they are backed up first.
Uninstall keeps the NVIDIA load guard by default so this machine can still
boot on the iGPU. --restore-driver removes it and rebuilds the initramfs,
but is refused while the affected GPU is still present.
HELP
}

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '%s\n' "$*"; }
need() { command -v "$1" >/dev/null || die "Missing command: $1"; }
root_only() { (( EUID == 0 )) || die 'Run this action with sudo.'; }

if (( $# == 0 )); then usage; exit 0; fi
ACTION=$1; shift
while (( $# )); do
    case "$1" in
        --backend) (( $# >= 2 )) || die '--backend needs a value'; BACKEND=$2; shift 2 ;;
        --image) (( $# >= 2 )) || die '--image needs a path'; IMAGE=$2; shift 2 ;;
        --replace-existing) REPLACE=1; shift ;;
        --restore-driver) RESTORE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

is_target_gpu() {
    [[ -r "$1/vendor" && -r "$1/device" ]] &&
        [[ $(<"$1/vendor") == 0x10de && $(<"$1/device") == 0x2860 ]]
}

target_present() {
    local p
    for p in /sys/bus/pci/devices/*; do
        if is_target_gpu "$p"; then return 0; fi
    done
    return 1
}

preflight() {
    root_only
    need systemctl
    [[ -d /run/systemd/system ]] || die 'This installer requires systemd.'
}

choose_backend() {
    if [[ $BACKEND == auto ]]; then
        if command -v update-initramfs >/dev/null && [[ -f /boot/initrd.img-$KERNEL ]]; then
            BACKEND=initramfs-tools
        elif command -v dracut >/dev/null && [[ -f /boot/initramfs-$KERNEL.img ]]; then
            BACKEND=dracut
        elif command -v mkinitcpio >/dev/null && [[ -n $IMAGE ]]; then
            BACKEND=mkinitcpio
        else
            die 'Cannot safely identify the active initramfs. Specify --backend and, where needed, --image. See README.'
        fi
    fi
    case "$BACKEND" in
        initramfs-tools)
            need update-initramfs; need lsinitramfs
            [[ -z $IMAGE || $IMAGE == "/boot/initrd.img-$KERNEL" ]] || die 'initramfs-tools operates on the running kernel image.'
            IMAGE=/boot/initrd.img-$KERNEL ;;
        dracut)
            need dracut; need lsinitrd
            IMAGE=${IMAGE:-/boot/initramfs-$KERNEL.img} ;;
        mkinitcpio)
            need mkinitcpio; need lsinitcpio
            [[ -n $IMAGE ]] || die 'For mkinitcpio supply the image that your boot entry uses with --image.' ;;
        *) die "Unsupported initramfs backend: $BACKEND" ;;
    esac
    [[ $IMAGE == /* && -f $IMAGE ]] || die "Expected an existing initramfs image: $IMAGE"
    log "Initramfs backend: $BACKEND ($IMAGE)"
    if [[ $BACKEND != initramfs-tools ]]; then
        log 'NOTE: This backend is not hardware-tested. Verify that this is the image used by your boot entry before rebooting.'
    fi
}

rebuild_image() {
    case "$BACKEND" in
        initramfs-tools) update-initramfs -u -k "$KERNEL" ;;
        dracut) dracut --force "$IMAGE" "$KERNEL" ;;
        mkinitcpio) mkinitcpio -P ;;
    esac
}

list_image() {
    case "$BACKEND" in
        initramfs-tools) lsinitramfs "$IMAGE" ;;
        dracut) lsinitrd "$IMAGE" ;;
        mkinitcpio) lsinitcpio "$IMAGE" ;;
    esac
}

image_has_guard() {
    local contents
    contents=$(list_image) || return 2
    grep -F "${GUARD#/}" <<< "$contents" >/dev/null
}

is_managed() { [[ -f $1 ]] && grep -F "$MARKER" "$1" >/dev/null; }

backup_existing() {
    local path backup=''
    for path in "$RUNNER" "$UNIT" "$GUARD"; do
        if [[ -e $path || -L $path ]]; then
            [[ -f $path && ! -L $path ]] || die "Refusing to replace non-regular file: $path"
            if ! is_managed "$path" && (( ! REPLACE )); then
                die "$path already exists. Review it, then use --replace-existing to back up and adopt the manual fix."
            fi
            if [[ -z $backup ]]; then
                mkdir -p /var/backups
                backup=$(mktemp -d /var/backups/optiplex-4070m.XXXXXXXX)
            fi
            cp -a --parents -- "$path" "$backup"
        fi
    done
    [[ -z $backup ]] || log "Previous files backed up in $backup"
}

write_runner() {
    install -d -m 0755 /usr/local/sbin
    cat > "$RUNNER" <<'RUNNER_EOF'
#!/bin/bash
# Managed by optiplextools/4070m-bar-fix
set -euo pipefail

gpu=/sys/bus/pci/devices/0000:01:00.0
audio=/sys/bus/pci/devices/0000:01:00.1
bus=/sys/class/pci_bus/0000:01

fail() { echo "4070M: $*; leaving NVIDIA automatic loading blocked." >&2; exit 1; }
[[ -r /sys/class/dmi/id/product_name ]] || fail 'DMI not available'
[[ $(< /sys/class/dmi/id/product_name) == 'OptiPlex 7070' ]] || fail 'not an OptiPlex 7070'
if [[ ! -r "$gpu/device" || ! -r "$gpu/vendor" ]] ||
   [[ $(<"$gpu/vendor") != 0x10de || $(<"$gpu/device") != 0x2860 ]]; then
    echo '4070M not present at expected address; skipping.'
    exit 0
fi
[[ $(readlink -f "$gpu") == */0000:00:01.0/0000:01:00.0 ]] || fail 'unexpected PCI topology'

bars_ok() {
    [[ -r "$gpu/resource" ]] && awk '
        NR==1 || NR==2 || NR==4 {
            if ($1 ~ /^0x0+$/ || $1 !~ /^0x[[:xdigit:]]+$/) bad=1
            n++
        }
        END { exit !(n==3 && !bad) }
    ' "$gpu/resource"
}

if ! bars_ok; then
    [[ ! -L "$gpu/driver" ]] || fail 'GPU already bound to a driver'
    ctrl=$(setpci -s 0000:01:00.0 bc0.L)
    case "$ctrl" in
        00000d01|00000801) ;;
        *) fail "unexpected BAR register $ctrl" ;;
    esac
    cmd=$(setpci -s 0000:01:00.0 COMMAND)
    [[ $cmd =~ ^[[:xdigit:]]{4}$ ]] || fail 'invalid PCI command register'
    (( (16#$cmd & 7) == 0 )) || fail 'GPU decode or bus mastering is active'

    # Verified on the tested AD106M: only write the BAR1 size field (256 MiB).
    setpci -s 0000:01:00.0 bc0.L=00000800:00001f00
    [[ $(setpci -s 0000:01:00.0 bc0.L) == 00000801 ]] || fail 'BAR resize rejected'
    if [[ -e "$audio/remove" ]]; then
        [[ $(<"$audio/vendor") == 0x10de && $(<"$audio/device") == 0x22bd ]] || fail 'unexpected sibling device'
        echo 1 > "$audio/remove"
    fi
    echo 1 > "$gpu/remove"
    sleep 3
    echo 1 > "$bus/rescan"
    sleep 3
    echo 1 > "$bus/rescan"
fi

bars_ok || fail 'BAR allocation failed'
echo '4070M BAR allocation successful.'
modprobe --ignore-install nvidia
modprobe nvidia_modeset
modprobe nvidia_drm
modprobe nvidia_uvm
echo '4070M driver initialization complete.'
RUNNER_EOF
    chmod 0755 "$RUNNER"
    bash -n "$RUNNER"
}

write_unit() {
    cat > "$UNIT" <<'UNIT_EOF'
# Managed by optiplextools/4070m-bar-fix
[Unit]
Description=OptiPlex RTX 4070M PCIe BAR initialization
After=systemd-udev-trigger.service
Before=display-manager.service docker.service docker.socket nvidia-persistenced.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/optiplex-4070m
RemainAfterExit=yes
TimeoutStartSec=90

[Install]
WantedBy=multi-user.target
UNIT_EOF
    chmod 0644 "$UNIT"
}

case "$ACTION" in
    install)
        preflight
        [[ -r /sys/class/dmi/id/product_name && $(< /sys/class/dmi/id/product_name) == 'OptiPlex 7070' ]] || die 'This fix is deliberately restricted to the OptiPlex 7070.'
        is_target_gpu "$GPU" || die 'Expected NVIDIA 10de:2860 at 0000:01:00.0.'
        [[ $(readlink -f "$GPU") == */0000:00:01.0/0000:01:00.0 ]] || die 'Unexpected PCI topology.'
        for cmd in awk grep setpci modprobe modinfo install; do need "$cmd"; done
        modinfo nvidia >/dev/null || die 'Install the NVIDIA driver for this kernel first.'
        choose_backend
        backup_existing
        write_runner
        write_unit
        cat > "$GUARD" <<'GUARD_EOF'
# Managed by optiplextools/4070m-bar-fix
# Defer NVIDIA until the BAR fix completes. Do not remove while GPU is installed.
install nvidia /bin/false
blacklist nouveau
install nouveau /bin/false
GUARD_EOF
        chmod 0644 "$GUARD"
        # Reject conflicting install directives rather than silently proceeding.
        rules=$(modprobe -c | awk '$1=="install" && $2=="nvidia"')
        [[ $rules == 'install nvidia /bin/false' ]] || die 'Conflicting NVIDIA modprobe install directives; inspect modprobe -c.'
        rebuild_image
        image_has_guard || die 'Guard not verified in rebuilt initramfs; do not reboot normally.'
        systemctl daemon-reload
        if command -v systemd-analyze >/dev/null; then systemd-analyze verify "$UNIT"; fi
        systemctl enable "$SERVICE"
        log 'Installed. No clock or power changes were made. Reboot normally, then run status.'
        log 'If boot hangs, use motherboard video and the hard module_blacklist boot argument documented in README.'
        ;;
    status)
        systemctl is-enabled "$SERVICE" || true
        systemctl status "$SERVICE" --no-pager || true
        if command -v nvidia-smi >/dev/null; then nvidia-smi || true; fi
        ;;
    uninstall)
        preflight
        if (( RESTORE )); then
            if target_present; then die 'Affected GPU is present. Remove it before restoring automatic NVIDIA loading.'; fi
            choose_backend
            if [[ -e $GUARD ]] && ! is_managed "$GUARD"; then die "Refusing to remove unmanaged guard: $GUARD"; fi
        fi
        for path in "$RUNNER" "$UNIT"; do
            if [[ -e $path ]] && ! is_managed "$path"; then die "Refusing to remove unmanaged file: $path"; fi
        done
        systemctl disable "$SERVICE" 2>/dev/null || true
        rm -f -- "$RUNNER" "$UNIT"
        systemctl daemon-reload
        if (( RESTORE )); then
            rm -f -- "$GUARD"
            rebuild_image
            listing=$(list_image) || die 'Could not verify rebuilt initramfs.'
            if grep -F "${GUARD#/}" <<< "$listing" >/dev/null; then die 'Guard still appears in initramfs.'; fi
            log 'Removed service and guard from selected initramfs. No reboot performed.'
        else
            log 'Removed service, kept the load guard. NVIDIA will stay disabled after reboot for safety.'
            log 'Reinstall to enable the 4070M fix again; restore the guard only after removing the affected GPU.'
        fi
        ;;
    -h|--help|help) usage ;;
    *) usage; die "Unknown action: $ACTION" ;;
esac
