#!/bin/bash
#
# hyprlock lock-screen crash mitigation for MacBookPro13,3 (Radeon Pro 45x/460,
# Polaris/Baffin) on Arch.
#
# Problem:  locking the screen kills hyprlock and takes the session with it.
# Cause:    hyprlock's multi-pass blur triggers an amdgpu VM fault; the kernel
#           times out the gfx ring and revokes the GL context; Mesa's amdgpu
#           winsys then calls abort() BY DESIGN, because hyprlock did not ask
#           for a robust context. Fix the VM fault and the abort goes away.
# Fix:      cut the GPU work - lower blur_passes.
#
# Config-only and fully reversible. hyprlock reads its config at launch, so
# there is nothing to restart; the next lock picks it up. See README.md.
#
# Runs as your normal user - it edits YOUR config. Do NOT run it with sudo, or
# you will edit root's config instead.
#
# Usage: ./hyprlock-blur-fix.sh              set blur_passes to 1
#        ./hyprlock-blur-fix.sh --check      read-only
#        ./hyprlock-blur-fix.sh --revert     restore the newest backup
#        ./hyprlock-blur-fix.sh --passes N   set an explicit value (0 disables blur)

set -u

CONF=${HYPRLOCK_CONF:-$HOME/.config/hypr/hyprlock.conf}
STAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || echo backup)
WANT=1

die()  { echo "hyprlock-blur-fix: $*" >&2; exit 1; }
info() { echo "hyprlock-blur-fix: $*"; }

MODE=apply
case "${1:-}" in
	"")        ;;
	--check)   MODE=check ;;
	--revert)  MODE=revert ;;
	--passes)  WANT=${2:-} ; [ -n "$WANT" ] || die "--passes needs a number" ;;
	*)         die "unknown argument '$1' (want: --check | --revert | --passes N)" ;;
esac

case "$WANT" in
	''|*[!0-9]*) die "--passes must be a non-negative integer, got '$WANT'" ;;
esac

if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ]; then
	die "do not run this with sudo - it edits your user config.
    Run it as yourself: ./$(basename "$0")"
fi

[ -f "$CONF" ] || die "no hyprlock config at $CONF
    Set HYPRLOCK_CONF=/path/to/hyprlock.conf if yours lives elsewhere."

current=$(grep -E '^[[:space:]]*blur_passes[[:space:]]*=' "$CONF" 2>/dev/null \
          | head -1 | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')

# ---------------------------------------------------------------- check mode
if [ "$MODE" = check ]; then
	echo "Config"
	echo "   $CONF"
	echo "   blur_passes = ${current:-<unset - hyprlock default is 2>}"

	echo
	echo "Wallpaper vs panel"
	bg=$(grep -E '^[[:space:]]*path[[:space:]]*=' "$CONF" 2>/dev/null | head -1 | sed 's/.*=[[:space:]]*//')
	bg=${bg/#\~/$HOME}
	if [ -n "$bg" ] && [ -e "$bg" ]; then
		if command -v identify >/dev/null 2>&1; then
			dim=$(identify -format '%wx%h' "$bg" 2>/dev/null)
			echo "   wallpaper: $dim  ($(readlink -f "$bg"))"
		else
			echo "   wallpaper: $(readlink -f "$bg")  (install imagemagick for dimensions)"
		fi
	else
		echo "   wallpaper: not found (${bg:-no path set})"
	fi
	# Read the panel from sysfs, not from hyprctl: this has to work from a TTY,
	# from a different session, or while the compositor is not running at all.
	for m in /sys/class/drm/card*-eDP-*/modes; do
		[ -e "$m" ] || continue
		conn=$(basename "$(dirname "$m")")
		echo "   panel:     $(head -1 "$m" 2>/dev/null)  ($conn)"
		break
	done
	echo "   blur cost scales with pixel count - a wallpaper larger than the panel is wasted work"

	echo
	echo "Crash history"
	n_core=$(coredumpctl list --no-pager 2>/dev/null | grep -c hyprlock)
	n_fault=$(journalctl --no-pager 2>/dev/null | grep -c "GPU fault detected")
	echo "   hyprlock coredumps:      ${n_core:-0}"
	echo "   amdgpu 'GPU fault detected': ${n_fault:-0}"
	if [ "${n_core:-0}" -gt 0 ]; then
		echo "   most recent:"
		coredumpctl list --no-pager 2>/dev/null | grep hyprlock | tail -3 | sed 's/^/     /'
	fi

	echo
	echo "Record these counts, lock/unlock 5+ times, then re-run --check."
	echo "Unchanged counts = the mitigation is holding."
	exit 0
fi

# ---------------------------------------------------------------- revert mode
if [ "$MODE" = revert ]; then
	shopt -s nullglob
	found=("$CONF".bak.*)
	[ ${#found[@]} -gt 0 ] || die "nothing to revert - no $CONF.bak.* found"
	newest=${found[-1]}
	cp -a "$CONF" "$CONF.prerevert.$STAMP"
	cp -a "$newest" "$CONF" || die "revert failed"
	info "restored $newest -> $CONF"
	info "(the pre-revert state was kept at $CONF.prerevert.$STAMP)"
	info "takes effect on the next lock - nothing to restart"
	exit 0
fi

# ---------------------------------------------------------------- apply
if [ -z "$current" ]; then
	die "no 'blur_passes' line in $CONF.
    hyprlock's default is 2. Add one inside the background { } block:
        blur_passes = $WANT"
fi

if [ "$current" = "$WANT" ]; then
	info "blur_passes is already $WANT - nothing to do."
	exit 0
fi

cp -a "$CONF" "$CONF.bak.$STAMP" || die "could not back up $CONF"
info "backup: $CONF.bak.$STAMP"

sed -i -E "s/^([[:space:]]*)blur_passes[[:space:]]*=.*/\1blur_passes = $WANT/" "$CONF" \
	|| die "could not edit $CONF"

new=$(grep -E '^[[:space:]]*blur_passes[[:space:]]*=' "$CONF" | head -1 | sed 's/.*=[[:space:]]*//' | tr -d '[:space:]')
[ "$new" = "$WANT" ] || die "edit did not take - $CONF still reads blur_passes = $new"

info "blur_passes: $current -> $WANT"
info ""
info "No restart needed - hyprlock reads its config at launch."
info ""
info "Verify by LOCKING, not by reading config. Baseline first:"
info "    coredumpctl list --no-pager | grep -c hyprlock"
info "    journalctl --no-pager | grep -c 'GPU fault detected'"
info "then lock/unlock 5+ times and check both counts are unchanged."
info ""
info "WARNING: Touch ID does not work on this machine (see ../05-touchid/) - your"
info "         password is the only way back in. Keep a TTY logged in (Ctrl+Alt+F2)."
info ""
info "Still crashing? The wallpaper is the other lever - see README.md."
exit 0
