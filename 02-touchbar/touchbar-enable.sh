#!/bin/bash
# Enable the T1 Touch Bar (MacBookPro13,3) - keys AND display.
#
# Loads the patched apple-ibridge/apple-ib-tb modules, then hands the second HID
# interface over from hid-sensor-hub, which otherwise steals it and silently
# prevents appletb_probe() from completing.
#
# Installed to /usr/local/bin/ and run by apple-touchbar.service at boot.
# Idempotent - safe to re-run. See README.md for the full story.

set -u

# Modules are installed per-kernel by touchbar-fix.sh. MODDIR may also be set in
# /etc/default/macbook-touchbar to override the location.
MODDIR=/usr/local/lib/macbook-touchbar
[ -r /etc/default/macbook-touchbar ] && . /etc/default/macbook-touchbar

SRC="$MODDIR/$(uname -r)"

# Fall back to running straight out of a checkout, so the script also works when
# invoked directly from the repo without installing.
if [ ! -f "$SRC/apple-ibridge.ko" ]; then
	HERE="$(dirname "$(readlink -f "$0")")"
	cand="$HERE/src"
	[ -f "$cand/apple-ibridge.ko" ] && SRC="$cand"
fi

if [ ! -f "$SRC/apple-ibridge.ko" ]; then
	echo "touchbar: no modules for $(uname -r) in $SRC" >&2
	echo "touchbar: build and install them with: sudo ./touchbar-fix.sh" >&2
	exit 1
fi

# tb_mode_param MUST be keyboard: 'auto' selects USB config 2 (display mode),
# which this hardware and this driver cannot drive.
if ! lsmod | grep -q '^apple_ibridge'; then
	insmod "$SRC/apple-ibridge.ko" tb_mode_param=keyboard || exit 1
fi

# fnmode: 0=F-keys only, 1=special keys w/ fn to switch (default), 2=inverse, 3=special only
if ! lsmod | grep -q '^apple_ib_tb'; then
	insmod "$SRC/apple-ib-tb.ko" fnmode=1 idle_timeout=-1 dim_timeout=-1 || exit 1
fi

# The USB config switch re-enumerates asynchronously, so the HID device names
# are not stable immediately after load. Poll for them.
steal() {
	local d found=0
	for _ in $(seq 1 60); do
		for d in /sys/bus/hid/drivers/hid-sensor-hub/0003:05AC:8600.*; do
			[ -e "$d" ] || continue
			d=$(basename "$d")
			# printf, not echo: trailing newlines matter to some sysfs stores
			printf '%s' "$d" > /sys/bus/hid/drivers/hid-sensor-hub/unbind 2>/dev/null
			printf '%s' "$d" > /sys/bus/hid/drivers/apple-ibridge-hid/bind 2>/dev/null
			found=1
		done
		[ "$found" = 1 ] && return 0
		sleep 0.25
	done
	echo "touchbar: hid-sensor-hub never claimed an iBridge interface" >&2
	return 1
}

steal

# appletb_probe() only completes with BOTH interfaces; these attributes appearing
# is the proof it did.
for _ in $(seq 1 20); do
	if compgen -G "/sys/bus/hid/devices/0003:05AC:8600.*/fnmode" > /dev/null; then
		echo "touchbar: initialised (keys and display active)"
		exit 0
	fi
	sleep 0.25
done

echo "touchbar: modules loaded but appletb_probe did not complete" >&2
exit 1
