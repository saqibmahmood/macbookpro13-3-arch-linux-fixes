#!/bin/bash
#
# Trackpad palm rejection / disable-while-typing for MacBookPro13,3 on Arch.
# Applies to any machine using the `applespi` keyboard+touchpad driver.
#
# Problem:  the trackpad reacts to palm contact and stray taps while typing.
#           The compositor's disable-while-typing setting has no effect.
# Cause:    the Apple SPI Keyboard reports vendor 0x0000, so libinput's shipped
#           [Apple Internal Keyboard (SPI)] quirk - which requires
#           MatchVendor=0x05AC - never matches it. Without
#           AttrKeyboardIntegration=internal, libinput classes the built-in
#           keyboard as EXTERNAL, and it only ever pairs an INTERNAL keyboard
#           with a touchpad for disable-while-typing. So DWT silently never
#           engages, no matter what the compositor asks for.
# Fix:      a local libinput quirk that matches the keyboard by NAME instead.
#
# The touchpad half already works: libinput's
# [Apple Laptop Touchpad (SPI) applespi driver] quirk matches on vendor 0x06CB,
# so ModelAppleTouchpad / AttrTouchSizeRange / AttrPalmSizeThreshold are already
# in force. Only the typing interlock is missing. See README.md.
#
# Writes ONE file and touches nothing a package owns. Requires a re-login to
# take effect - libinput reads quirks at device init.
#
# Usage: sudo ./palm-rejection-fix.sh            apply
#        ./palm-rejection-fix.sh --check         read-only, no root
#        sudo ./palm-rejection-fix.sh --revert   undo

set -u

QUIRKS=/etc/libinput/local-overrides.quirks
BEGIN='# >>> macbookpro13-3-arch-linux-fixes: 06-trackpad >>>'
END='# <<< macbookpro13-3-arch-linux-fixes: 06-trackpad <<<'
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)

die()  { echo "palm-rejection-fix: $*" >&2; exit 1; }
info() { echo "palm-rejection-fix: $*"; }

# True if an equivalent quirk is already in place, however it got there - the
# block markers only exist if THIS script wrote it, and plenty of people will
# have pasted the four lines in by hand first.
has_equivalent_quirk() {
	[ -f "$QUIRKS" ] || return 1
	grep -qE '^[[:space:]]*MatchName[[:space:]]*=[[:space:]]*Apple SPI Keyboard[[:space:]]*$' "$QUIRKS" \
		&& grep -qE '^[[:space:]]*AttrKeyboardIntegration[[:space:]]*=[[:space:]]*internal[[:space:]]*$' "$QUIRKS"
}

MODE=${1:-apply}
case "$MODE" in
	apply|--check|--revert) ;;
	*) die "unknown argument '$MODE' (want: --check | --revert | no argument)" ;;
esac

# ---------------------------------------------------------------- device discovery
# Read names straight from the kernel so this works with no extra packages
# installed. Handlers/event numbers move between boots - never hardcode them.
kbd_line=$(grep -A4 'Name="Apple SPI Keyboard"' /proc/bus/input/devices 2>/dev/null)
tp_line=$(grep -B4 'Name="Apple SPI Touchpad"' /proc/bus/input/devices 2>/dev/null)

kbd_event=$(printf '%s\n' "$kbd_line" | grep -o 'event[0-9]\+' | head -1)
kbd_vendor=$(grep -B2 'Name="Apple SPI Keyboard"' /proc/bus/input/devices 2>/dev/null \
             | grep -o 'Vendor=[0-9a-f]\+' | head -1 | cut -d= -f2)
tp_vendor=$(printf '%s\n' "$tp_line" | grep -o 'Vendor=[0-9a-f]\+' | head -1 | cut -d= -f2)

# ---------------------------------------------------------------- check mode
if [ "$MODE" = "--check" ]; then
	echo "Apple SPI devices"
	if [ -n "$kbd_event" ]; then
		echo "   keyboard: /dev/input/$kbd_event  vendor=0x${kbd_vendor:-????}"
		[ "${kbd_vendor:-}" = "0000" ] \
			&& echo "             vendor 0x0000 -> libinput's 0x05AC quirk cannot match (this is the bug)"
	else
		echo "   keyboard: NOT FOUND - is the applespi module loaded?"
	fi
	[ -n "${tp_vendor:-}" ] \
		&& echo "   touchpad: vendor=0x$tp_vendor $([ "$tp_vendor" = "06cb" ] && echo '(matches libinput touchpad quirk - already OK)')"

	echo
	echo "Override file"
	if [ -f "$QUIRKS" ] && grep -qF "$BEGIN" "$QUIRKS"; then
		echo "   present: $QUIRKS (written by this script)"
	elif has_equivalent_quirk; then
		echo "   present: $QUIRKS (added by hand - equivalent, nothing to do)"
	elif [ -f "$QUIRKS" ]; then
		echo "   $QUIRKS exists but has no Apple SPI Keyboard quirk"
	else
		echo "   absent: $QUIRKS"
	fi

	echo
	echo "libinput verdict"
	if ! command -v libinput >/dev/null 2>&1; then
		echo "   SKIP (needs 'libinput' CLI - sudo pacman -S --needed libinput-tools)"
		echo "        note: the CLI is in libinput-TOOLS, not the libinput library package"
	elif [ -n "$kbd_event" ]; then
		if libinput quirks list "/dev/input/$kbd_event" 2>/dev/null | grep -q AttrKeyboardIntegration; then
			echo "   keyboard is quirked internal:"
			libinput quirks list "/dev/input/$kbd_event" 2>/dev/null | sed 's/^/     /'
		else
			echo "   keyboard has NO AttrKeyboardIntegration -> DWT will not engage"
		fi
		if [ "$(id -u)" -eq 0 ]; then
			libinput list-devices 2>/dev/null \
				| grep -A18 'Apple SPI Touchpad' | grep -i 'disable-w-typing' | sed 's/^/   /'
		else
			echo "   (run as root to also read 'Disable-w-typing' from libinput list-devices)"
		fi
	fi

	echo
	echo "State is not proof - type a paragraph with your palms resting normally."
	exit 0
fi

[ "$(id -u)" -eq 0 ] || die "must be run as root (sudo $0)"

# ---------------------------------------------------------------- revert mode
if [ "$MODE" = "--revert" ]; then
	[ -f "$QUIRKS" ] || die "nothing to revert - $QUIRKS does not exist"
	grep -qF "$BEGIN" "$QUIRKS" || die "nothing to revert - no 06-trackpad block in $QUIRKS"

	cp -a "$QUIRKS" "$QUIRKS.bak.$STAMP"
	sed -i "/^$(printf '%s' "$BEGIN" | sed 's/[]\/$*.^[]/\\&/g')$/,/^$(printf '%s' "$END" | sed 's/[]\/$*.^[]/\\&/g')$/d" "$QUIRKS" \
		|| die "could not edit $QUIRKS"

	# Leave no empty file behind - an empty quirks file is harmless but confusing.
	if ! grep -q '[^[:space:]]' "$QUIRKS"; then
		rm -f "$QUIRKS"
		info "removed $QUIRKS (it held nothing else)"
	else
		info "removed the 06-trackpad block; other overrides in $QUIRKS were kept"
	fi
	info "backup: $QUIRKS.bak.$STAMP"
	info "log out and back in for libinput to pick this up"
	exit 0
fi

# ---------------------------------------------------------------- sanity check
if [ -z "$kbd_event" ]; then
	die "no 'Apple SPI Keyboard' in /proc/bus/input/devices.
    This fix is for the applespi driver. Check: lsmod | grep applespi"
fi

if [ "${kbd_vendor:-}" != "0000" ]; then
	info "WARNING: keyboard reports vendor 0x${kbd_vendor:-????}, not 0x0000."
	info "         If it reports 0x05AC then libinput's shipped quirk already matches"
	info "         and this override is unnecessary. Verify with --check first."
	read -r -p "Continue anyway? [y/N] " reply
	[ "$reply" = "y" ] || [ "$reply" = "Y" ] || exit 1
fi

# ---------------------------------------------------------------- apply
if [ -f "$QUIRKS" ] && grep -qF "$BEGIN" "$QUIRKS"; then
	info "block already present in $QUIRKS - nothing to do."
	info "log out and back in if you have not since it was added."
	exit 0
fi

if has_equivalent_quirk; then
	info "$QUIRKS already contains an equivalent Apple SPI Keyboard quirk"
	info "(added by hand, without this script's markers). Leaving it alone -"
	info "appending a duplicate section would only muddy the file."
	info "log out and back in if you have not since it was added."
	exit 0
fi

mkdir -p "$(dirname "$QUIRKS")" || die "could not create $(dirname "$QUIRKS")"

# Append rather than overwrite: the user may have unrelated overrides in here.
[ -f "$QUIRKS" ] && cp -a "$QUIRKS" "$QUIRKS.bak.$STAMP" && info "backup: $QUIRKS.bak.$STAMP"

cat >> "$QUIRKS" <<EOF
$BEGIN
# The Apple SPI Keyboard reports vendor 0x0000, so it does not match libinput's
# shipped [Apple Internal Keyboard (SPI)] quirk, which requires MatchVendor=0x05AC.
# Without AttrKeyboardIntegration=internal the keyboard counts as EXTERNAL, and
# libinput only pairs an INTERNAL keyboard with a touchpad for disable-while-typing.
# Match by name instead.
[Apple SPI Keyboard Module]
MatchName=Apple SPI Keyboard
MatchUdevType=keyboard
AttrKeyboardIntegration=internal
$END
EOF
[ $? -eq 0 ] || die "could not write $QUIRKS"

info "wrote quirk to $QUIRKS"

# ---------------------------------------------------------------- validate
if command -v libinput >/dev/null 2>&1; then
	if libinput quirks list "/dev/input/$kbd_event" 2>/dev/null | grep -q 'AttrKeyboardIntegration'; then
		info "libinput now parses the quirk for /dev/input/$kbd_event:"
		libinput quirks list "/dev/input/$kbd_event" 2>/dev/null | sed 's/^/    /'
	else
		info "WARNING: libinput does not report the quirk for /dev/input/$kbd_event."
		info "         Check the file for syntax errors: $QUIRKS"
	fi
else
	info "install libinput-tools to verify: sudo pacman -S --needed libinput-tools"
	info "  (the CLI is in libinput-TOOLS, not the libinput library package)"
fi

info ""
info "NOW LOG OUT AND BACK IN. libinput reads quirks when it initialises a device,"
info "so a running session keeps the old classification. 'hyprctl reload' will NOT do it."
info ""
info "Then verify by TYPING, not by reading state:"
info "    sudo libinput list-devices | grep -A14 'Apple SPI Touchpad'   # Disable-w-typing: enabled"
info "    ...then write a paragraph with your palms resting where they normally rest."
exit 0
