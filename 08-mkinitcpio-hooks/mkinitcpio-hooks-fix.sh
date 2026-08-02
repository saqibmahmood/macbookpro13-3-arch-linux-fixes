#!/bin/bash
#
# mkinitcpio hook audit for Omarchy on Arch - filesystem-aware.
#
# Problem:  a kernel update fails with
#               ==> ERROR: Hook 'btrfs-overlayfs' cannot be found
#           leaving a stale initramfs/UKI against a freshly installed kernel.
# Cause:    Omarchy's installer writes /etc/mkinitcpio.conf.d/omarchy_hooks.conf
#           with btrfs-overlayfs in HOOKS. That hook ships in
#           limine-mkinitcpio-hook, which is only pulled in for btrfs snapshot
#           setups. On a non-btrfs root the hook is never installed, so HOOKS
#           references something that does not exist and mkinitcpio aborts.
# Fix:      make the hook list match reality. WHICH fix depends on the root
#           filesystem, so this script checks it rather than assuming:
#
#             root IS btrfs      -> btrfs-overlayfs is wanted. Do NOT strip it.
#                                   Install limine-mkinitcpio-hook instead.
#             root is NOT btrfs  -> btrfs-overlayfs is meaningless here.
#                                   Strip it from the drop-in.
#
# The general rule underneath both branches: HOOKS must never name a hook with
# no install script. This script audits every listed hook, not just that one.
#
# Nothing here is btrfs-hostile - on a btrfs system it changes nothing and tells
# you what to install. See README.md.
#
# Usage: sudo ./mkinitcpio-hooks-fix.sh            audit and fix
#        ./mkinitcpio-hooks-fix.sh --check         read-only, no root
#        sudo ./mkinitcpio-hooks-fix.sh --revert   restore newest backup

set -u

# Overridable so this can be exercised against a fixture rather than /etc, and
# so an unusual layout can be pointed at explicitly. Defaults are the real paths.
CONF=${MKINITCPIO_CONF:-/etc/mkinitcpio.conf}
DROPDIR=${MKINITCPIO_CONFD:-/etc/mkinitcpio.conf.d}
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)

die()  { echo "mkinitcpio-hooks-fix: $*" >&2; exit 1; }
info() { echo "mkinitcpio-hooks-fix: $*"; }

MODE=${1:-apply}
case "$MODE" in
	apply|--check|--revert) ;;
	*) die "unknown argument '$MODE' (want: --check | --revert | no argument)" ;;
esac

ROOTFS=$(findmnt -no FSTYPE / 2>/dev/null)
[ -n "$ROOTFS" ] || die "could not determine the root filesystem type"

# Does a hook have an install script? That, not the runtime hook, is what
# mkinitcpio requires - a missing install script is the hard error.
hook_exists() {
	[ -e "/usr/lib/initcpio/install/$1" ] || [ -e "/etc/initcpio/install/$1" ]
}

# Effective HOOKS: mkinitcpio.conf first, then drop-ins in the order
# mkinitcpio reads them (sorted). HOOKS= replaces, HOOKS+= appends.
effective_hooks() {
	local line hooks="" f
	line=$(grep -hE '^[[:space:]]*HOOKS=' "$CONF" 2>/dev/null | tail -1)
	hooks=$(printf '%s' "$line" | sed 's/^[[:space:]]*HOOKS=(//; s/)[[:space:]]*$//')
	if [ -d "$DROPDIR" ]; then
		for f in $(printf '%s\n' "$DROPDIR"/*.conf 2>/dev/null | sort); do
			[ -e "$f" ] || continue
			while IFS= read -r line; do
				case "$line" in
					*HOOKS+=\(*) hooks="$hooks $(printf '%s' "$line" | sed 's/.*HOOKS+=(//; s/)[[:space:]]*$//')" ;;
					*HOOKS=\(*)  hooks=$(printf '%s' "$line" | sed 's/.*HOOKS=(//; s/)[[:space:]]*$//') ;;
				esac
			done < <(grep -E '^[[:space:]]*HOOKS\+?=' "$f" 2>/dev/null)
		done
	fi
	printf '%s\n' "$hooks"
}

# Which files put btrfs-overlayfs into HOOKS?
files_with_btrfs_hook() {
	grep -lE '^[[:space:]]*HOOKS\+?=.*btrfs-overlayfs' "$CONF" "$DROPDIR"/*.conf 2>/dev/null
}

HOOKS=$(effective_hooks)
MISSING=""
for h in $HOOKS; do
	hook_exists "$h" || MISSING="$MISSING $h"
done
MISSING=${MISSING# }

# ---------------------------------------------------------------- check mode
if [ "$MODE" = "--check" ]; then
	echo "Filesystem"
	echo "   root is $ROOTFS"
	case "$ROOTFS" in
		btrfs) echo "   -> btrfs-overlayfs is APPROPRIATE here; it must be installed, not removed" ;;
		*)     echo "   -> btrfs-overlayfs is not applicable here; it must not be listed" ;;
	esac

	echo
	echo "Effective HOOKS"
	echo "   $HOOKS"

	echo
	echo "Hook audit"
	if [ -z "$MISSING" ]; then
		echo "   all listed hooks have install scripts - mkinitcpio will build"
	else
		echo "   MISSING install scripts:$MISSING"
		echo "   mkinitcpio will ABORT with \"Hook '...' cannot be found\""
		for h in $MISSING; do
			if [ "$h" = btrfs-overlayfs ]; then
				case "$ROOTFS" in
					btrfs) echo "     btrfs-overlayfs -> install it: sudo pacman -S --needed limine-mkinitcpio-hook" ;;
					*)     echo "     btrfs-overlayfs -> not applicable on $ROOTFS; this script strips it" ;;
				esac
			else
				echo "     $h -> not handled automatically; investigate before removing"
			fi
		done
		echo "   listed in:"
		files_with_btrfs_hook | sed 's/^/     /'
	fi

	echo
	echo "Image freshness"
	if [ "$(id -u)" -ne 0 ] && ! [ -r /boot ]; then
		echo "   SKIP - /boot is root-only on this machine (dmask=0077); re-run with sudo"
	else
		found=0
		for img in /boot/EFI/Linux/*.efi /boot/initramfs-*.img; do
			[ -e "$img" ] || continue
			found=1
			printf '   %s  %s\n' "$(date -r "$img" '+%Y-%m-%d %H:%M' 2>/dev/null)" "$img"
		done
		[ "$found" = 1 ] || echo "   no UKIs or initramfs images found under /boot"
		for k in /boot/vmlinuz-*; do
			[ -e "$k" ] || continue
			printf '   %s  %s (kernel)\n' "$(date -r "$k" '+%Y-%m-%d %H:%M' 2>/dev/null)" "$k"
		done
		echo "   an image OLDER than its kernel means a build failed - rerun: sudo mkinitcpio -P"
	fi
	exit 0
fi

[ "$(id -u)" -eq 0 ] || die "must be run as root (sudo $0)"

# ---------------------------------------------------------------- revert mode
if [ "$MODE" = "--revert" ]; then
	shopt -s nullglob
	found=("$DROPDIR"/*.conf.bak.*)
	[ ${#found[@]} -gt 0 ] || die "nothing to revert - no $DROPDIR/*.conf.bak.* found"
	newest=${found[-1]}
	target=${newest%.bak.*}
	cp -a "$newest" "$target" || die "revert failed"
	info "restored $newest -> $target"
	info "rebuild to make it take effect: sudo mkinitcpio -P"
	exit 0
fi

# ---------------------------------------------------------------- apply
if [ -z "$MISSING" ]; then
	info "every listed hook has an install script - nothing to fix."
	info "root is $ROOTFS; effective HOOKS: $HOOKS"
	exit 0
fi

# btrfs root: the hook is correct and the fix is to INSTALL it. Removing it
# would break snapshot boot, which is the whole point on btrfs.
case "$ROOTFS" in
btrfs)
	if printf '%s\n' $MISSING | grep -qx btrfs-overlayfs; then
		info "root is btrfs, so btrfs-overlayfs BELONGS in HOOKS - not removing it."
		info "install the package that provides it instead:"
		info "    sudo pacman -S --needed limine-mkinitcpio-hook"
		info "then rebuild: sudo mkinitcpio -P"
		exit 1
	fi
	;;
esac

# Non-btrfs root: strip btrfs-overlayfs wherever it is listed.
stripped=0
if printf '%s\n' $MISSING | grep -qx btrfs-overlayfs; then
	for f in $(files_with_btrfs_hook); do
		cp -a "$f" "$f.bak.$STAMP" || die "could not back up $f"
		info "backup: $f.bak.$STAMP"
		# Remove the token plus exactly one adjacent space, leaving the list tidy.
		sed -i -E 's/(^[[:space:]]*HOOKS\+?=\(.*)[[:space:]]+btrfs-overlayfs/\1/; s/(^[[:space:]]*HOOKS\+?=\()btrfs-overlayfs[[:space:]]+/\1/; s/(^[[:space:]]*HOOKS\+?=\()btrfs-overlayfs(\))/\1\2/' "$f" \
			|| die "could not edit $f"
		info "stripped btrfs-overlayfs from $f (root is $ROOTFS)"
		stripped=1
	done
fi

# Re-audit so we never claim success we did not verify.
HOOKS=$(effective_hooks)
STILL=""
for h in $HOOKS; do
	hook_exists "$h" || STILL="$STILL $h"
done
STILL=${STILL# }

if [ -n "$STILL" ]; then
	echo "mkinitcpio-hooks-fix: still missing:$STILL" >&2
	echo "  These are not handled automatically - removing an unknown hook could" >&2
	echo "  break boot. Investigate each one before touching HOOKS." >&2
	exit 1
fi

[ "$stripped" = 1 ] && info "effective HOOKS now: $HOOKS"
info ""
info "Rebuild and CHECK IT SUCCEEDS - a clean exit is the only proof:"
info "    sudo mkinitcpio -P"
info ""
info "Expect '==> Initcpio image generation successful' for every kernel."
exit 0
