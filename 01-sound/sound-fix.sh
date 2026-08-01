#!/bin/bash
#
# Internal speaker audio fix for MacBookPro13,3 (T1, Cirrus CS8409) on Arch.
#
# Problem:  no sound from the internal speakers. The whole software stack is healthy -
#           PipeWire runs, the sink is RUNNING and unmuted, and ALSA's hw_ptr advances,
#           so the DAC really does consume samples. The audio dies AFTER the codec.
# Cause:    mainline's snd-hda-codec-cs8409 only implements the CS42L42-based T2 Macs.
#           On T1-era Macs the CS8409 is just a digital bridge; the real analog stages
#           (CS42L83 sub-codec + speaker amps) hang off I2C and are never initialised.
# Fix:      davidjo's snd_hda_macbookpro driver via AUR snd-hda-macbookpro-dkms-git,
#           plus a dkms.conf path correction, built for EVERY installed kernel.
#
# Needs a REBOOT to take effect. Lower your volume first - these amps come up loud.
#
# Usage: ./sound-fix.sh [--revert] [--check]
#        (calls sudo itself where needed; do NOT run the whole thing as root -
#         makepkg refuses to run as root)

set -u

PKG=snd-hda-macbookpro-dkms-git
DKMS_SRC=/usr/src/snd-hda-macbookpro-0.1/dkms.conf
AURURL=https://aur.archlinux.org/snd-hda-macbookpro-dkms-git.git

die()  { echo "sound-fix: $*" >&2; exit 1; }
info() { echo "sound-fix: $*"; }

[ "$(id -u)" -ne 0 ] || die "do NOT run this as root - makepkg refuses. Run as your user; it will sudo where needed."

# ---------------------------------------------------------------- prerequisites
# Nothing here is assumed to exist. Arch's `base` meta ships coreutils/sed/grep/gawk/
# pciutils/systemd/pacman - everything below must be installed explicitly.
missing=""
need() { command -v "$1" >/dev/null 2>&1 || missing="$missing $2"; }

need sudo    sudo
need dkms    dkms
need makepkg base-devel      # makepkg ships in pacman, but building needs base-devel
need gcc     base-devel
need git     git
need modinfo kmod

# Headers for every installed kernel - DKMS cannot build without them.
for k in $(ls /lib/modules/ 2>/dev/null); do
	[ -d "/lib/modules/$k/build" ] && continue
	case "$k" in
		*-lts) missing="$missing linux-lts-headers" ;;
		*)     missing="$missing linux-headers" ;;
	esac
done

if [ -n "$missing" ]; then
	# shellcheck disable=SC2086
	# sort -u strips the leading space, so add it back explicitly in the messages
	missing=$(printf '%s\n' $missing | sort -u | tr '\n' ' ' | sed 's/ *$//')
	echo "sound-fix: missing prerequisites: $missing" >&2
	echo "  sudo pacman -S --needed $missing" >&2
	exit 1
fi

# ---------------------------------------------------------------- check mode
check() {
	local rc=0
	echo "--- package"
	pacman -Q "$PKG" 2>/dev/null || { echo "  NOT installed"; rc=1; }
	echo "--- dkms (want 'installed' for every kernel below)"
	ls /lib/modules/ | sed 's/^/  kernel: /'
	dkms status snd-hda-macbookpro 2>/dev/null | sed 's/^/  /' || { echo "  no dkms entry"; rc=1; }
	echo "--- running module"
	local n; n=$(modinfo -n snd_hda_codec_cs8409 2>/dev/null)
	echo "  $n"
	case "$n" in
		*/updates/dkms/*) echo "  OK - patched DKMS module wins over in-tree" ;;
		*) echo "  WRONG - in-tree module is being used"; rc=1 ;;
	esac
	local sz; sz=$(lsmod | awk '$1=="snd_hda_codec_cs8409"{print $2}')
	echo "  loaded size: ${sz:-not loaded}  (patched ~190000, in-tree ~40960)"
	echo "--- cards"
	cat /proc/asound/cards 2>/dev/null | sed 's/^/  /'
	echo
	echo "NOTE: mixer controls are NOT a success check on this machine."
	echo "      Master/Speaker/Headphone never appear even when sound works."
	echo "      The only reliable test is to PLAY AUDIO."
	return $rc
}

[ "${1:-}" = "--check" ] && { check; exit $?; }

# ---------------------------------------------------------------- revert mode
if [ "${1:-}" = "--revert" ]; then
	sudo pacman -R --noconfirm "$PKG" || die "pacman -R failed"
	info "removed. REBOOT to fall back to the in-tree driver (sound will break again)."
	exit 0
fi

# ---------------------------------------------------------------- sanity
grep -qi "MacBookPro1[34]," /sys/class/dmi/id/product_name 2>/dev/null || {
	info "WARNING: this does not look like a MacBookPro13,x/14,x."
	read -r -p "Continue anyway? [y/N] " r; [ "$r" = y ] || [ "$r" = Y ] || exit 1
}

# ---------------------------------------------------------------- 1. install package
if pacman -Q "$PKG" >/dev/null 2>&1; then
	info "$PKG already installed ($(pacman -Q $PKG | awk '{print $2}'))"
else
	info "installing $PKG from the AUR ..."
	if command -v yay >/dev/null 2>&1; then
		yay -S --needed --noconfirm "$PKG" || die "yay install failed"
	elif command -v paru >/dev/null 2>&1; then
		paru -S --needed --noconfirm "$PKG" || die "paru install failed"
	else
		info "no AUR helper found - building manually with makepkg"
		sudo pacman -S --needed --noconfirm base-devel git dkms || die "dependency install failed"
		TMP=$(mktemp -d) || die "mktemp failed"
		git clone --depth 1 "$AURURL" "$TMP/pkg" || die "git clone failed"
		( cd "$TMP/pkg" && makepkg -si --noconfirm ) || die "makepkg failed"
		rm -rf "$TMP"
	fi
fi

# ---------------------------------------------------------------- 2. dkms.conf path fix
# Kernel 6.17+ moved HDA codecs into codecs/cirrus/. The module compiles fine (exit 0)
# and DKMS then reports "Error! Build of build/hda/... failed ... exited 7" purely
# because it looks in the wrong directory. This is NOT a compile failure.
[ -f "$DKMS_SRC" ] || die "missing $DKMS_SRC - did the package install correctly?"

if grep -q 'BUILT_MODULE_LOCATION\[0\]="build/hda"' "$DKMS_SRC"; then
	info "applying dkms.conf path fix (build/hda -> build/hda/codecs/cirrus)"
	sudo sed -i 's|BUILT_MODULE_LOCATION\[0\]="build/hda"|BUILT_MODULE_LOCATION[0]="build/hda/codecs/cirrus"|' "$DKMS_SRC" \
		|| die "sed failed"
elif grep -q 'BUILT_MODULE_LOCATION\[0\]="build/hda/codecs/cirrus"' "$DKMS_SRC"; then
	info "dkms.conf path fix already present"
else
	info "WARNING: unrecognised BUILT_MODULE_LOCATION in $DKMS_SRC:"
	grep BUILT_MODULE_LOCATION "$DKMS_SRC" | sed 's/^/    /'
	info "         the upstream package may have fixed this itself - continuing"
fi

# ---------------------------------------------------------------- 3. build for every kernel
# PRE_BUILD re-downloads kernel source each time (~1 min per kernel).
fail=0
built=0
for k in $(ls /lib/modules/); do
	if [ ! -d "/lib/modules/$k/build" ]; then
		# NOT a skip: without headers DKMS cannot build, and silently skipping every
		# kernel would let this script report success having done nothing.
		info "  MISSING kernel headers for $k"
		case "$k" in
			*-lts) info "    sudo pacman -S --needed linux-lts-headers" ;;
			*)     info "    sudo pacman -S --needed linux-headers" ;;
		esac
		fail=1
		continue
	fi
	info "building for $k ..."
	if sudo dkms install --force snd-hda-macbookpro/0.1 -k "$k"; then
		built=$((built+1))
	else
		info "  FAILED for $k"
		fail=1
	fi
done
[ "$built" -gt 0 ] || die "built for ZERO kernels - install the headers listed above and re-run"
[ "$fail" = 0 ] || die "at least one kernel failed - see output above"

# ---------------------------------------------------------------- 4. report
echo
check || true
echo
info "DONE - now REBOOT, then test by PLAYING ACTUAL AUDIO."
info "Lower your volume first: the amps have no volume control at the hw level."
