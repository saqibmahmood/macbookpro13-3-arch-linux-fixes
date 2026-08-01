#!/bin/bash
#
# Bluetooth fix for MacBookPro13,3 (BCM20703A2 over UART) on Arch.
#
# Problem:  bluetoothctl reports "No default controller available". The kernel detects the
#           chip fine but aborts setup at "BCM: Patch failed (-16)".
# Cause:    a stray /lib/firmware/brcm/BCM.hcd that no package owns. That is the driver's
#           generic last-resort firmware name; this chip needs NO patch file, and the
#           bogus one is rejected by the chip, killing setup.
# Fix:      move it out of the way and reload hci_uart.
#
# One-shot fix - NOT a boot service. The rename persists because no package owns the file.
# See BLUETOOTH-NOTES.md for the full analysis.
#
# Usage: sudo ./bluetooth-fix.sh [--revert]

set -u

FW=/lib/firmware/brcm/BCM.hcd
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)

die()  { echo "bluetooth-fix: $*" >&2; exit 1; }
info() { echo "bluetooth-fix: $*"; }

[ "$(id -u)" -eq 0 ] || die "must be run as root (sudo $0)"

# ---------------------------------------------------------------- prerequisites
# None of these ship in Arch's base meta.
missing=""
command -v modprobe     >/dev/null 2>&1 || missing="$missing kmod"
command -v bluetoothctl >/dev/null 2>&1 || missing="$missing bluez-utils"
pacman -Q bluez         >/dev/null 2>&1 || missing="$missing bluez"
if [ -n "$missing" ]; then
	echo "bluetooth-fix: missing prerequisites:$missing" >&2
	echo "  sudo pacman -S --needed$missing" >&2
	echo "  then: sudo systemctl enable --now bluetooth" >&2
	exit 1
fi

# ---------------------------------------------------------------- revert mode
if [ "${1:-}" = "--revert" ]; then
	shopt -s nullglob
	found=("$FW".disabled*)
	[ ${#found[@]} -gt 0 ] || die "nothing to revert - no $FW.disabled* found"
	mv -v "${found[-1]}" "$FW" || die "revert failed"
	modprobe -r hci_uart 2>/dev/null; modprobe hci_uart
	info "reverted. Bluetooth will likely be broken again - that is the point of --revert."
	exit 0
fi

# ---------------------------------------------------------------- sanity check
if ! grep -qi "MacBookPro13,3" /sys/class/dmi/id/product_name 2>/dev/null; then
	info "WARNING: this is not a MacBookPro13,3. The stray-firmware problem is specific"
	info "         to this machine's history; verify before continuing."
	read -r -p "Continue anyway? [y/N] " reply
	[ "$reply" = "y" ] || [ "$reply" = "Y" ] || exit 1
fi

# ---------------------------------------------------------------- apply
if [ ! -e "$FW" ]; then
	info "$FW is already absent - nothing to do."
else
	# Never touch a file a package legitimately owns.
	if owner=$(pacman -Qo "$FW" 2>/dev/null); then
		die "REFUSING to move $FW - it is owned by: $owner
    That is not the situation this script fixes. Investigate manually."
	fi

	info "found stray unowned firmware: $FW"
	info "  size $(stat -c%s "$FW") bytes, md5 $(md5sum "$FW" | cut -d' ' -f1)"
	mv -v "$FW" "$FW.disabled.$STAMP" || die "could not move $FW"
fi

# ---------------------------------------------------------------- reload
info "reloading hci_uart ..."
modprobe -r hci_uart 2>/dev/null
sleep 1
modprobe hci_uart || die "modprobe hci_uart failed"

systemctl is-active --quiet bluetooth || systemctl start bluetooth
sleep 2

# ---------------------------------------------------------------- validate
if journalctl -k -b --no-pager 2>/dev/null | tail -40 | grep -q "Patch file not found"; then
	info "kernel is no longer trying to load a patch file - good"
fi

if bluetoothctl list 2>/dev/null | grep -q "^Controller"; then
	info "SUCCESS: $(bluetoothctl list | head -1)"
	info ""
	info "State is not proof on this machine - confirm by actually scanning:"
	info "    bluetoothctl --timeout 15 scan on"
	exit 0
fi

echo "bluetooth-fix: controller still not available." >&2
echo "  Check: journalctl -k -b | grep -E 'Bluetooth:|hci_uart'" >&2
echo "  Note:  'failed to write update baudrate' and the ACPI GPIO warnings are BENIGN" >&2
echo "         and appear even when Bluetooth works. See BLUETOOTH-NOTES.md." >&2
exit 1
