#!/bin/bash
#
# Touch Bar installer for MacBookPro13,3 (T1 iBridge, USB 05AC:8600) on Arch.
#
# Problem:  Touch Bar completely dead. Mainline's hid-appletb-kbd / hid-appletb-bl only
#           match T2 hardware (PID 0x8302 / 0x8102), never 0x8600, so hid-generic claims
#           the device and nothing happens.
# Cause:    the required driver (apple-ibridge + apple-ib-tb) is out-of-tree, and both the
#           original and the maintained fork are broken as shipped - see README.md for the
#           four separate bugs that had to be fixed.
# Fix:      build the patched modules for the running kernel and load them via a boot
#           service that also steals the second HID interface back from hid-sensor-hub.
#
# Takes effect immediately - no reboot needed.
#
# Usage: sudo ./touchbar-fix.sh [--revert] [--check]

set -u

HERE="$(dirname "$(readlink -f "$0")")"
BIN=/usr/local/bin/touchbar-enable.sh
UNIT=/etc/systemd/system/apple-touchbar.service
MODDIR=/usr/local/lib/macbook-touchbar
KVER="$(uname -r)"

die()  { echo "touchbar-fix: $*" >&2; exit 1; }
info() { echo "touchbar-fix: $*"; }

# ---------------------------------------------------------------- check mode
check() {
	local rc=0
	echo "--- service"
	systemctl is-enabled apple-touchbar.service 2>&1 | sed 's/^/  enabled: /'
	systemctl is-active  apple-touchbar.service 2>&1 | sed 's/^/  active:  /'
	echo "--- modules"
	lsmod | grep -E '^apple_ibridge|^apple_ib_tb' | sed 's/^/  /' || { echo "  NOT loaded"; rc=1; }
	echo "--- HID binding (BOTH must be apple-ibridge-hid)"
	local d n found=0
	for d in /sys/bus/hid/devices/*8600*; do
		[ -e "$d" ] || continue
		found=1
		n=$(basename "$(readlink -f "$d/driver" 2>/dev/null)")
		echo "  $(basename "$d") -> $n"
		[ "$n" = apple-ibridge-hid ] || rc=1
	done
	[ "$found" = 1 ] || { echo "  no 05AC:8600 HID devices found"; rc=1; }
	echo "--- probe completed? (fnmode present == yes)"
	compgen -G "/sys/bus/hid/devices/0003:05AC:8600.*/fnmode" >/dev/null \
		&& echo "  YES" || { echo "  NO"; rc=1; }
	echo "--- fix 4 check: this line must NOT appear"
	if journalctl -k -b --no-pager 2>/dev/null | grep -q 'switching Touch Bar to cfg=2'; then
		echo "  FOUND 'switching Touch Bar to cfg=2 (display)' - fix 4 did NOT take effect"; rc=1
	else
		echo "  absent - good"
	fi
	return $rc
}

[ "${1:-}" = "--check" ] && { check; exit $?; }

[ "$(id -u)" -eq 0 ] || die "must be run as root (sudo $0)"

# ---------------------------------------------------------------- prerequisites
# Modules are built from source on demand (the .ko files are not committed), so make and
# the matching kernel headers are REQUIRED unless a build already exists for this kernel.
missing=""
command -v insmod >/dev/null 2>&1 || missing="$missing kmod"
command -v lsusb  >/dev/null 2>&1 || missing="$missing usbutils"

# Only the RUNNING kernel matters - modules are built and installed per kernel version.
# Whatever kernel flavour you run (linux, linux-lts, linux-zen, ...), we need its headers.
case "$KVER" in
	*-rt-lts)    _hdr="linux-rt-lts-headers" ;;
	*-rt)        _hdr="linux-rt-headers" ;;
	*-lts)       _hdr="linux-lts-headers" ;;
	*-zen)       _hdr="linux-zen-headers" ;;
	*-hardened)  _hdr="linux-hardened-headers" ;;
	*)           _hdr="linux-headers" ;;
esac
if [ ! -f "$MODDIR/$KVER/apple-ibridge.ko" ]; then
	command -v make >/dev/null 2>&1   || missing="$missing make"
	[ -d "/lib/modules/$KVER/build" ] || missing="$missing $_hdr"
fi

if [ -n "$missing" ]; then
	missing=$(printf '%s\n' $missing | sort -u | tr '\n' ' ' | sed 's/ *$//')
	echo "touchbar-fix: missing prerequisites: $missing" >&2
	echo "  sudo pacman -S --needed $missing" >&2
	exit 1
fi

# ---------------------------------------------------------------- revert mode
if [ "${1:-}" = "--revert" ]; then
	systemctl disable --now apple-touchbar.service 2>/dev/null
	rm -fv "$UNIT" "$BIN"
	rm -rfv "$MODDIR"
	systemctl daemon-reload
	rmmod apple_ib_tb 2>/dev/null
	rmmod apple_ibridge 2>/dev/null
	info "reverted. Touch Bar will be dead again until re-installed."
	exit 0
fi

# ---------------------------------------------------------------- sanity
grep -qi "MacBookPro13,3" /sys/class/dmi/id/product_name 2>/dev/null || {
	info "WARNING: this is not a MacBookPro13,3. The driver targets the T1 iBridge"
	info "         (USB 05AC:8600) and the fork is tuned for MBP14,3."
	read -r -p "Continue anyway? [y/N] " r; [ "$r" = y ] || [ "$r" = Y ] || exit 1
}

lsusb -d 05ac:8600 >/dev/null 2>&1 || info "WARNING: USB 05AC:8600 (iBridge) not detected"

# CRITICAL: never let this be auto-loaded at boot by udev.
# apple-ibridge's modalias is ACPI APP7777, which exists on this machine. A DKMS install
# would make udev load it during boot - and before fix 2 that deadlocked the boot itself.
if dkms status 2>/dev/null | grep -q '^macbook12-spi-driver.*: installed'; then
	die "macbook12-spi-driver is DKMS-INSTALLED. Remove it first:
    sudo dkms remove macbook12-spi-driver/0+git.315 --all
    That package is AUTOINSTALL=yes, fails on every kernel update, and its ACPI
    modalias would auto-load a deadlocking module at boot."
fi

# ---------------------------------------------------------------- build if needed
SRC="$HERE/src"
[ -d "$SRC" ] || die "missing source tree $SRC"
[ -f "$HERE/touchbar-enable.sh" ]     || die "missing $HERE/touchbar-enable.sh"
[ -f "$HERE/apple-touchbar.service" ] || die "missing $HERE/apple-touchbar.service"

# .ko files are NOT committed - they are kernel-version specific. Build on demand into a
# throwaway copy, so building for a second kernel can never clobber the first, and the
# checkout is never polluted with build output.
if [ ! -f "$MODDIR/$KVER/apple-ibridge.ko" ] || [ ! -f "$MODDIR/$KVER/apple-ib-tb.ko" ]; then
	info "no modules for $KVER yet - building from source"
	BUILD=$(mktemp -d) || die "mktemp failed"
	trap 'rm -rf "$BUILD"' EXIT
	cp -a "$SRC/." "$BUILD/" || die "could not stage source"
	make -C "/lib/modules/$KVER/build" M="$BUILD" modules || die "module build failed"
	[ -f "$BUILD/apple-ibridge.ko" ] || die "build produced no apple-ibridge.ko"
	[ -f "$BUILD/apple-ib-tb.ko" ]   || die "build produced no apple-ib-tb.ko"

	info "installing modules to $MODDIR/$KVER"
	install -d -m 0755 "$MODDIR/$KVER" || die "could not create $MODDIR/$KVER"
	install -m 0644 "$BUILD/apple-ibridge.ko" "$BUILD/apple-ib-tb.ko" "$MODDIR/$KVER/" \
		|| die "could not install modules"
	rm -rf "$BUILD"; trap - EXIT
else
	info "modules already built for $KVER in $MODDIR/$KVER"
fi

info "installing $BIN"
install -m 0755 -o root -g root "$HERE/touchbar-enable.sh" "$BIN" || die "install failed"

info "installing $UNIT"
install -m 0644 -o root -g root "$HERE/apple-touchbar.service" "$UNIT" || die "install failed"

systemctl daemon-reload || die "daemon-reload failed"
systemctl enable --now apple-touchbar.service

sleep 3

# ---------------------------------------------------------------- validate
echo
if check; then
	info ""
	info "SUCCESS - but state is not proof on this machine."
	info "LOOK AT THE TOUCH BAR: it should be lit, showing brightness/volume keys."
	exit 0
fi

echo "touchbar-fix: something is not right - see the checks above." >&2
echo "  Logs:  journalctl -u apple-touchbar.service -b" >&2
echo "         journalctl -k -b | grep -iE 'apple-ibridge|Touch Bar'" >&2
echo "  Undo:  sudo $0 --revert" >&2
exit 1
