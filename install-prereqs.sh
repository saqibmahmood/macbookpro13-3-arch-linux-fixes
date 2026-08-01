#!/bin/bash
#
# Install everything the four hardware fixes need, on a fresh Arch install.
#
# Arch's `base` meta ships only: bash coreutils file findutils gawk grep gzip iproute2
# iputils pacman pciutils procps-ng psmisc sed shadow systemd tar util-linux xz.
# Every package below is therefore genuinely absent on a fresh system.
#
# Safe to re-run - uses --needed, so already-installed packages are left alone.
#
# Usage: ./install-prereqs.sh [--dry-run]

set -u

DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

die()  { echo "install-prereqs: $*" >&2; exit 1; }
info() { echo "install-prereqs: $*"; }

command -v pacman >/dev/null 2>&1 || die "not an Arch system (no pacman)"

# ---------------------------------------------------------------- build the list
# Shared tooling
PKGS="sudo kmod git base-devel dkms"

# 01 sound  - DKMS build + the userspace to actually hear anything
PKGS="$PKGS alsa-utils"

# 02 touchbar - lsusb for identification; make for rebuilding after kernel updates
PKGS="$PKGS usbutils make"

# 03 bluetooth - daemon + bluetoothctl
PKGS="$PKGS bluez bluez-utils"

# 04 wifi - `iw` is required by the fix script's validation, and the firmware blob
#           that the NVRAM override configures lives in linux-firmware-broadcom
PKGS="$PKGS iw linux-firmware-broadcom"

# Kernel headers, one per installed kernel. Without these DKMS cannot build at all
# and the Touch Bar modules cannot be rebuilt after a kernel update.
KERNELS=$(ls /lib/modules/ 2>/dev/null)
[ -n "$KERNELS" ] || info "WARNING: /lib/modules is empty - is a kernel installed?"
for k in $KERNELS; do
	case "$k" in
		*-rt-lts)   PKGS="$PKGS linux-rt-lts-headers" ;;
		*-rt)       PKGS="$PKGS linux-rt-headers" ;;
		*-lts)      PKGS="$PKGS linux-lts-headers" ;;
		*-zen)      PKGS="$PKGS linux-zen-headers" ;;
		*-hardened) PKGS="$PKGS linux-hardened-headers" ;;
		*)          PKGS="$PKGS linux-headers" ;;
	esac
done

# shellcheck disable=SC2086
PKGS=$(printf '%s\n' $PKGS | sort -u | tr '\n' ' ')

echo
echo "Kernels detected:"
for k in $KERNELS; do echo "  $k"; done
echo
echo "Packages to install:"
for p in $PKGS; do
	if pacman -Q "$p" >/dev/null 2>&1; then
		printf '  \033[32m[present]\033[0m %s\n' "$p"
	else
		printf '  \033[33m[MISSING]\033[0m %s\n' "$p"
	fi
done
echo

if [ "$DRY" = 1 ]; then
	echo "--dry-run: nothing installed. Command would be:"
	echo "  sudo pacman -S --needed $PKGS"
	exit 0
fi

# shellcheck disable=SC2086
sudo pacman -S --needed $PKGS || die "pacman failed"

# ---------------------------------------------------------------- services
info "enabling bluetooth.service"
sudo systemctl enable --now bluetooth 2>/dev/null || info "  could not enable bluetooth.service"

# ---------------------------------------------------------------- not installed here
cat <<'EOF'

Deliberately NOT installed - your choice, and installing the wrong one breaks networking:

  Network client   iwd  (this machine uses it)  OR  networkmanager
                   sudo pacman -S --needed iwd
                   sudo systemctl enable --now iwd systemd-networkd

  Desktop audio    pipewire pipewire-pulse pipewire-alsa wireplumber
                   Without a sound server the speakers will work at the ALSA level
                   but nothing will route to them.

  AUR helper       yay or paru - optional. 01-sound/sound-fix.sh falls back to a
                   manual makepkg build if neither is present.

Now run the fixes - see README.md for the recommended order.
EOF
