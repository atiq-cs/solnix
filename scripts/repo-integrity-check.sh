#!/usr/bin/env bash
# repo-integrity-check.sh - catch tracked files that are not what they claim to be.
#
# Exists because scripts/metadata-shim.sh sat in git HEAD for two weeks as 222
# lines of cargo build-log output (a redirect landed on the wrong path during
# unrelated work). Nothing noticed, because the machine that built images still
# had the real script in its working tree. A clean checkout would have installed a
# cargo log as /usr/lib/metadata and produced an AMI that never gets a DHCP lease.
#
# The checks are deliberately cheap and specific to accidents we have actually
# had, not a general linter:
#   1. a tracked shell script that contains build-log output (cargo/ninja/meson)
#   2. a tracked file that is empty
#   3. a shell script whose syntax does not parse
#
# Exit non-zero on any finding so CI or a pre-commit hook can gate on it.
set -u

cd "$(git rev-parse --show-toplevel 2>/dev/null || echo .)" || exit 2
fail=0

note() { printf '  %s\n' "$*"; }

# Only audit OUR files. artifacts/ holds extracted UPSTREAM source trees (git,
# glib, ...) whose helper scripts are legitimately not bash and are none of our
# business; auditing them produces pure noise.
ours() {
	# artifacts/sparc-xbuild/** and the *-ref/ mesa trees are EXTRACTED UPSTREAM
	# sources (git, glib, mesa, the BSD crib refs). Their helper scripts are
	# legitimately not bash and are not ours to police -- auditing them is pure
	# noise. Audit our own scripts/, modules/, pkgs/, lib/, src/ (minus refs).
	grep -vE '^artifacts/sparc-xbuild/|^artifacts/.*-xbuild/|^src/riscv/bsd-ref/|^src/drm-port/(netbsd-ref|powervr/powervr-mesa|amdgpu/|anv/|nvk/|ggml-vulkan/)|^\.infra/'
}

echo "== repo integrity =="

# 1. build-log content masquerading as a script.
#    'Locking N packages' / 'Adding <crate> v' / 'Updating git repository' are
#    cargo; 'ninja: build stopped' / '[NNN/NNN]' are ninja; 'The Meson build
#    system' is meson. Three or more hits means the file IS a log, not a script
#    that merely mentions one.
echo "-- build-log content in tracked scripts --"
while IFS= read -r f; do
	[ -f "$f" ] || continue
	# Skip self: this file necessarily contains the marker strings it searches
	# for, so it would always match its own pattern.
	[ "$f" = "scripts/repo-integrity-check.sh" ] && continue
	n=$(grep -acE 'Updating git repository|Locking [0-9]+ packages|Adding [a-z0-9_-]+ v[0-9]|^ *Compiling [a-z]|^ *Downloaded [a-z]|ninja: build stopped|The Meson build system' "$f" 2>/dev/null)
	if [ "${n:-0}" -ge 3 ]; then
		note "FAIL $f looks like build-log output ($n markers), not a script"
		fail=1
	fi
done < <(git ls-files '*.sh' 'scripts/*' 2>/dev/null | ours)

# 2. empty tracked files that should never be empty: source, patches, scripts,
#    nix. (Empty *.txt/*.log under artifacts/ are captured build output where
#    "no findings" legitimately means an empty file, so they are not policed.)
echo "-- empty source/patch/script files --"
while IFS= read -r f; do
	[ -f "$f" ] || continue
	if [ ! -s "$f" ]; then
		note "FAIL $f is empty"
		fail=1
	fi
done < <(git ls-files '*.c' '*.h' '*.S' '*.patch' '*.sh' '*.nix' '*.dts' '*.py' 2>/dev/null | ours)

# 3. shell scripts that do not parse. Only files with a sh/bash shebang: some
#    tracked fragments are meant to be sourced and legitimately have none. A
#    ksh93 script (the SMF methods solnix-builder.sh, solnix-cache-proxy.sh) is
#    parsed by a ksh93: bash rejects ksh93 syntax such as printf '%(%s)T'. With
#    no ksh93 here, the check fails: they are never skipped.
echo "-- shell syntax --"
_ksh=$(command -v ksh93 || command -v ksh || true) _noksh=0
while IFS= read -r f; do
	[ -f "$f" ] || continue
	_sb=$(head -1 "$f" 2>/dev/null)
	case "$_sb" in
	'#!'*ksh*) _sh=$_ksh ;;
	'#!'*sh*) _sh=bash ;;
	*) continue ;;
	esac
	if [ -z "$_sh" ]; then
		_noksh=$((_noksh + 1))
		fail=1
	elif ! "$_sh" -n "$f" 2>/dev/null; then
		note "FAIL $f does not parse"
		fail=1
	fi
done < <(git ls-files '*.sh' 'scripts/*' 2>/dev/null | ours)
[ "$_noksh" = 0 ] || note "FAIL $_noksh ksh93 scripts not parsed: no ksh93 on PATH (nix shell nixpkgs#ksh)"

if [ "$fail" -eq 0 ]; then
# --- a .nix header naming a DIFFERENT file is a TRAP ---------------------------
# A stale 267-line copy of tranche-entry-224.nix sat beside the real 1221-line
# entry point, named "...-node-FIXED.nix" and with a header still calling itself
# "tranche-entry-224.nix". Both signals pointed the wrong way, nothing imported it,
# and an agent built against it, hit the H26 failure the live file already fixes,
# and concluded the fix was missing from the tree. Warn (do not fail) so variants
# stay allowed but must be labelled.
mismatch=0
while IFS= read -r nf; do
	claim=$(head -6 "$nf" 2>/dev/null | grep -oE '#[[:space:]]*[A-Za-z0-9._-]+\.nix' | head -1 |
	    grep -oE '[A-Za-z0-9._-]+\.nix')
	[ -n "$claim" ] || continue
	[ "$claim" = "$(basename "$nf")" ] && continue
	grep -q 'SUPERSEDED\|UNREFERENCED VARIANT' "$nf" 2>/dev/null && continue
	# Only a hazard if NOTHING imports it. A live file whose header names its
	# generic base (openblas.nix -> openblas-solaris.nix, mesa-softpipe.nix ->
	# mesa.nix) is a legitimate cross-reference, and warning on those produced 7
	# findings of which 5 were noise -- a guard that cries wolf gets ignored,
	# which is worse than no guard.
	stem=$(basename "$nf" .nix)
	refs=$(grep -rIl --exclude-dir=.git -F "$stem" ./pkgs ../solnix-pkgs/pkgs 2>/dev/null |
	    grep -vc "/$stem.nix\$" || true)
	[ "${refs:-0}" -gt 0 ] && continue
	echo "repo-integrity: WARN -- $nf header names '$claim' (label it, or fix the header)"
	mismatch=$((mismatch+1))
done <<EOF
$(find ./pkgs ../solnix-pkgs/pkgs -name '*.nix' -not -path '*/.git/*' 2>/dev/null)
EOF
[ "$mismatch" -gt 0 ] && echo "repo-integrity: $mismatch .nix file(s) whose header names another file"

# --- a .patch file with no diff hunks is a TRAP -------------------------------
# Scoped to OUR patch dirs, deliberately excluding artifacts/ -- that tree holds
# extracted upstream sources (e.g. gawk's own vms/vax/*.patch) whose contents are
# not ours to judge; flagging them would be noise that trains people to ignore
# this check.
#
# Five files under rust-patches/ were prose notes wearing a .patch extension. A
# derivation that globs *.patch either fails on them or -- far worse -- SILENTLY
# NO-OPS and ships an unpatched binary that looks correct. Prose belongs in
# .notes.md; .patch must mean appliable.
hunkless=0
while IFS= read -r pf; do
	if ! grep -qE '^@@ ' "$pf" 2>/dev/null; then
		echo "repo-integrity: FAIL -- $pf is a .patch with ZERO diff hunks (rename to .notes.md)"
		hunkless=$((hunkless+1))
	fi
done <<EOF
$(find . -name '*.patch' -not -path './.git/*' -not -path './artifacts/*' 2>/dev/null)
EOF
if [ "$hunkless" -gt 0 ]; then
	echo "repo-integrity: $hunkless hunkless .patch file(s) -- a silent no-op waiting to happen"
	exit 1
fi


	echo "repo-integrity: CLEAN"
else
	echo "repo-integrity: FINDINGS ABOVE"
fi

# A gate that references "$RDROOT" AFTER the ramdisk is unmounted is dead code: the
# mountpoint is an empty directory, so any [ -x "$RDROOT/..." ] guard is always
# false and any die() inside it can never fire. This shipped twice -- once as a nix
# runnability gate, once as a which(1) check -- and both read like protection while
# testing nothing.
_lc=scripts/oi-make-livecd.sh
if [ -f "$_lc" ]; then
  _u=$(grep -n 'umount "$RDROOT" || die' "$_lc" 2>/dev/null | head -1 | cut -d: -f1)
  if [ -n "$_u" ]; then
    _bad=$(awk -v u="$_u" 'NR>u && /\$RDROOT\// && (/\[ -x/ || /\[ -f/ || /\[ -s/) {print NR": "$0}' "$_lc" | head -3)
    if [ -n "$_bad" ]; then
      echo "repo-integrity: FAIL -- post-umount \$RDROOT test(s) in $_lc are dead code:" >&2
      echo "$_bad" >&2
      exit 1
    fi
  fi
fi


# A flashable kernel image in git is worse than none: someone flashes a stale
# binary and debugs the wrong code on real hardware. .gitignore says exactly this
# for unix-k1.Image, and unix-k3.Image was nevertheless committed by accident at
# 90f0ac680d. Enforce the rule mechanically rather than by remembering it.
_img=$(git ls-files 'src/riscv/uts/*.Image' 'src/riscv/uts/*.dtb' 2>/dev/null | head -5)
if [ -n "$_img" ]; then
  echo "repo-integrity: FAIL -- flashable kernel image / generated dtb is TRACKED:" >&2
  echo "$_img" | sed 's/^/  /' >&2
  echo "  These are build outputs of build-k{1,3}-payload.sh. Untrack with" >&2
  echo "  git rm --cached, and keep the .gitignore entry." >&2
  exit 1
fi


# Regenerable image build-output must never be tracked. Ten solnix-iso-tree.tar.gz
# files (~150 MB each) reached history and grew the pack to 3.19 GiB, which is what
# started breaking pushes. Same class as the committed unix-k3.Image, 10x the size.
_big=$(git ls-files 'artifacts/install-media/**/solnix-iso-tree.tar.gz' \
                    'artifacts/install-media/**/*.iso' \
                    'artifacts/install-media/**/*.img' 2>/dev/null | head -5)
if [ -n "$_big" ]; then
  echo "repo-integrity: FAIL -- regenerable image artifact(s) TRACKED:" >&2
  echo "$_big" | sed 's/^/  /' >&2
  echo "  Untrack with git rm --cached; they are rebuilt by make-iso-usb.sh." >&2
  exit 1
fi


# No machine name in text a system or image ships (maintainer, 2026-11-21: "the image should not name my machines").
# The image identity gate rejected main 600aa649's installer media for three comments in solnix-install and
# install-be.sh; this catches the same thing at commit time. Shipped means the solnix-channel copy
# (modules/config/nix-channel.nix: default.nix, lib/, pkgs/, and the scripts/ entries in its keepScripts) and
# what the modules lay into a generation (modules/, plus every scripts/ file a module names). Each name in
# image-bytes-scan.py's CHANNEL_NAMES counts as a whole word in any case, so the two lists cannot drift. No allowlist.
# pkgs/illumos/aarch64/seed-main is the frozen aarch64 seed and stays out of scope.
_names=$(PYTHONDONTWRITEBYTECODE=1 python3 -c 'import importlib.util as u
s = u.spec_from_file_location("ibs", "scripts/image-bytes-scan.py"); m = u.module_from_spec(s); s.loader.exec_module(m)
print("|".join(n.decode() for n in m.CHANNEL_NAMES))' 2>/dev/null)
if [ -z "$_names" ]; then
  echo "repo-integrity: FAIL -- cannot read CHANNEL_NAMES from scripts/image-bytes-scan.py" >&2
  fail=1
else
  _modscripts=$(git grep -h -o -E '(\.\./)+scripts/[A-Za-z0-9._/-]+' -- modules | sed -E 's,^(\.\./)+,,' | sort -u)
  _shipped=$(git ls-files -- default.nix lib pkgs modules scripts/patches scripts/oi-cc-wrapper.sh scripts/oi-closure.sh \
               scripts/oi-gate-slices.sh scripts/oi-smf-gates.sh scripts/oi-world-slices.sh scripts/gate-c-hello.sh \
               $_modscripts | grep -v '^pkgs/illumos/aarch64/seed-main/')
  _hn=$(printf '%s\n' "$_shipped" | xargs grep -n -i -w -E "$_names" 2>/dev/null | head -10)
  if [ -n "$_hn" ]; then
    echo "repo-integrity: FAIL -- a machine name in a file a system or image ships:" >&2
    printf '%s\n' "$_hn" | cut -c1-160 | sed 's/^/  /' >&2
    echo "  Describe the machine instead (\"a 32 GB laptop\"); the image identity gate rejects these." >&2
    fail=1
  fi
fi


# Stray sockets/FIFOs break `nix flake` eval for the WHOLE repo with
# "file '...' has an unsupported type" -- Nix copies the tree and cannot handle
# them. Three leftover QEMU monitor sockets under artifacts/ami-build/install/ did
# exactly this, and the error names the file but not the cause.
_sock=$(find . -path ./.git -prune -o \( -type s -o -type p \) -print 2>/dev/null | head -5)
if [ -n "$_sock" ]; then
  echo "repo-integrity: FAIL -- socket/FIFO in the tree breaks nix flake eval:" >&2
  echo "$_sock" | sed 's/^/  /' >&2
  echo "  These are runtime leftovers (e.g. QEMU monitor sockets). Delete them." >&2
  exit 1
fi


# ⚠️ filter-repo / checkout / restore RESET THE WORKTREE. This destroyed a
# subagent's uncommitted rewrite of pkgs/illumos/gate.nix: filter-repo does not
# only rewrite history, it resets tracked files to the rewritten HEAD, so every
# tracked-and-uncommitted change vanished with zero dangling blobs to recover from.
# UNTRACKED files survived. Warn when tracked modifications are sitting
# uncommitted, so the next person is not one worktree operation from losing them.
_dirty=$(git diff --name-only 2>/dev/null | head -5)
if [ -n "$_dirty" ]; then
  echo "repo-integrity: NOTE -- uncommitted tracked changes present:" >&2
  echo "$_dirty" | sed 's/^/  /' >&2
  echo "  These are destroyed by filter-repo/checkout/restore. Commit before any" >&2
  echo "  history operation, or keep a copy outside the repo." >&2
fi


# Hardware-console PHOTOS must never be tracked (maintainer instruction): transcribe
# to text instead, because a pushed blob stays reachable in history. .gitignore has
# the patterns, but artifacts/install-media/x1-memmap-photo.jpg was committed BEFORE
# they existed and gitignore never applies retroactively -- the same trap as the
# .iso/.img pair from usb-image-20260909. Check the tracked set, not the ignore file.
_pho=$(git ls-files 'docs/**/*.jpg' 'docs/**/*.jpeg' 'docs/**/*.heic' \
                    'artifacts/install-media/**/*.jpg' \
                    'artifacts/install-media/**/*.jpeg' \
                    'artifacts/install-media/**/*.heic' 2>/dev/null | head -5)
if [ -n "$_pho" ]; then
  echo "repo-integrity: FAIL -- hardware photo(s) TRACKED:" >&2
  echo "$_pho" | sed 's/^/  /' >&2
  echo "  Transcribe to text and untrack: a pushed blob stays in history forever." >&2
  exit 1
fi


# ⚠️ illumos cp REJECTS -L/-H/-P unless -r/-R is also given. usr/src/cmd/mv/mv.c:271
# sets errflg when (Hflg||Lflg||Pflg) && !(Rflg||rflg), falling through to usage()
# and exiting 2 WITHOUT creating the file. Usage string (mv.c:1339):
#   cp [-r|-R [-H|-L|-P]] [-afinp@/] source... target
# This shipped in switch-to-configuration: `beadm activate` SUCCEEDED, making a BE the
# boot default, while its activate method was never staged -- bootable-but-broken, and
# silent because the cp had `|| true`. Bare cp already dereferences a source symlink,
# so -L is usually not needed at all; -RL is the legal spelling when it is.
_cpl=$(grep -rnE 'cp +-[a-zA-Z]*L' --include='*.nix' --include='*.sh' . 2>/dev/null \
       | grep -vE '^\./\.git|cp +-[a-zA-Z]*[rR][a-zA-Z]*L|cp +-[a-zA-Z]*L[a-zA-Z]*[rR]|^[^:]*:[0-9]+: *#' \
       | head -5)
if [ -n "$_cpl" ]; then
  echo "repo-integrity: WARN -- 'cp -L' without -r/-R is invalid on illumos (mv.c:271):" >&2
  echo "$_cpl" | sed 's/^/  /' >&2
  echo "  Bare cp dereferences a source symlink already; use -RL if recursion is wanted." >&2
fi

exit "$fail"
