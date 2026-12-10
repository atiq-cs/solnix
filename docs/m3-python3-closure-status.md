# M3 status: the python3 closure through nixpkgs-on-solnix

Lane m3stdenv1, 2026-12-10.  Milestone M3 is "get a real nixpkgs package closure
(python3) to build end-to-end through nixpkgs-on-solnix".  This document records how
far M3 reached under the build-host constraint, the exact ready-to-build target, the
stdenv gaps fixed, and what remains.

## Headline

- **python3's full x86_64-solaris derivation graph EVALUATES clean** through
  nixpkgs-on-solnix: 206 .drv requisites, 80 real package derivations, every one
  instantiates.  This is the M3 eval milestone.
- **python3 did NOT build.**  There was no x86_64-solaris build host available this
  lane (see "Build-host reality").  M3-done (build + run + reproduce) is NOT claimed.
- **Both known store-purity gaps are fixed and proven by eval** (BASH-LIBTERMCAP in
  solnix-pkgs, LIBC-SLICE-GAP in solnix), both on python3's critical path.
- The value delivered: the evaluated closure, the exact `nix build` target ready to
  run the moment an x86_64-solaris host exists, two gap fixes, and the precise
  next-blocker list for the build lane.

## Build-host reality (why no build this lane)

- **lixu is SPARC.**  The brief named lixu as the build host.  lixu reports
  `SunOS 5.11 illumos-31d3d510d0 sun4u sparc SUNW,A70`; `isainfo -v` = sparcv9.  Its
  nix-daemon runs but the profile is empty and the only tools are nix 2.24.15.  A
  sparcv9 host cannot natively realise x86_64-solaris derivations, so it cannot build
  the python3 x86 closure.
- **taco EC2 expired 2026-12-10 20:18Z**; no working solnix burner account exists.
- **floki/werk are eval/sign-only** (project rule).
- Conclusion: there was no x86_64-solaris build host.  The orchestrator adjusted the
  deliverable mid-lane to the eval + gap-fix + ready-target work, which needs no build
  host.  The build itself queues behind "provision an x86_64-solaris host".

## The evaluated python3 closure

Eval harness (floki, x86_64-linux; no build, graph only):

```
cd <solnix wip/m3stdenv1 worktree>
nix eval --raw --impure --expr \
  '(import ./lib/nixpkgs-solnix.nix {
     nixpkgs = <patched src>;              # solnix-pkgs #lib.nixpkgsSrc
     config = { allowUnsupportedSystem = true; };
   }).python3.drvPath'
```

Result (with both gap fixes applied):
`/nix/store/6bjmvbmywz5g5p1pb7h59k3qzdrk3y3a-python3-3.14.6.drv`.

The patched nixpkgs source comes from the solnix-pkgs flake:
`nix build .#lib.nixpkgsSrc`  ->  `...-nixpkgs-solnix-patched`
(dw6kx2ji871k4af81v56csfk0mqybhvi with the bash fix in patch 0009).

### The 80 package derivations (all eval)

M2 already proved these BUILD (build + run + --check + leaf-gate), and they are in
python3's closure: coreutils, bash, gnugrep, gnused, gawk, gnutar, gnumake, perl,
stdenv-solnix, hello; plus their deps libxcrypt, ncurses, pkg-config/pkgconf, openssl,
xz, gmp (gmp-with-cxx), zlib, bzip2, diffutils, findutils, gzip, gnum4, gettext,
libiconv, libtool, autoconf, automake, gnupatch.

New to the python3 closure (eval-clean; NOT yet build-verified, carry build-time risk
only a real build can settle): libffi-3.7.0, sqlite-3.53.3, gdbm-1.26, mpdecimal-4.0.1,
expat-2.8.2, readline-8.3p3, tcl-8.6.16, expect-5.45.4, dejagnu-1.6.3, file-5.48,
libxml2-2.15.4, nss-3.98, nspr-4.40, pcre2-10.47, zstd-1.5.7, unzip-6.0,
cmake-minimal-4.3.4, curl-8.23.0, autoconf-archive-2024.10.16, patchutils-0.3.3,
mailcap-2.1.54, tzdata-2026b, cacert, Python-3.14.6 itself, and the toolchain slices
(solnix-cc/bintools, stdenv-solnix, libc, ld).

Every one of libffi, sqlite, gdbm, mpdecimal, expat, readline, ncurses, openssl, zlib,
bzip2, libxcrypt, tzdata (the python module backends) was eval-checked individually and
resolves to a drv.

## The ready-to-build target

The moment an x86_64-solaris host with a working nix-daemon exists, the build is:

```
# on the x86_64-solaris host, with the solnix wip/m3stdenv1 tree and the
# solnix-pkgs wip/m3stdenv1-pkgs patched nixpkgs src present:
nix build --impure --expr \
  '(import ./lib/nixpkgs-solnix.nix {
     nixpkgs = <patched src>;
     config = { allowUnsupportedSystem = true; };
   }).python3'
```

M3-done check once it builds (per the brief):

```
./result/bin/python3 -c 'import ssl, zlib, ctypes; print("ok")'   # runs
nix build ... --rebuild   # reproduces (--check SAME)
```

Build serially (M2's hard lesson: parallel keep-going nix-build jobs OOM'd a 64 GB
host into a kernel panic).  The closure is ~80 package builds; openssl's QUIC tests are
already excluded (M2 fix 5), gnumake's aclocal is already nudged (M2 fix 6).

## Stdenv gaps fixed this lane (both on python3's critical path)

### 1. BASH-LIBTERMCAP (nixpkgs-side, solnix-pkgs patch 0009)

M2's nixpkgs-built bash carried a direct NEEDED `libtermcap.so.1` that resolved to the
host `/lib/64/libtermcap.so.1` and failed the publish closure gate.  illumos has no
store libtermcap; readline already links the store ncurses, which provides the termcap
functions.  Fix: `bash_cv_termcap_lib=libncurses` in bash's configureFlags for isSunOS,
so configure uses the store ncurses instead of probing for `-ltermcap`.

- solnix-pkgs commit **9b4ca91** (wip/m3stdenv1-pkgs), extends patch 0009.
- Proven: `bash.configureFlags` carries the flag; python3 re-evals clean with it.
- Critical path: bash is the stdenv shell in python3's build closure.

### 2. LIBC-SLICE-GAP (solnix-side, pkgs/illumos/default.nix)

The served libc slice shipped libc and its historically-split siblings but not the
ACL/xattr library libsec.so.1, the nvlist library libnvpair.so.1, or libsec's own
NEEDED libavl.so.1 and libidmap.so.1.  A nixpkgs-built coreutils, tar, find or any
ZFS/nvlist-touching tool carried a NEEDED libsec.so.1 the runtime resolved to host
/lib/64, which the closure gate correctly refuses.

Fix: add the four libraries, both ABIs.  Ground truth checked on lixu (a real illumos
host): libsec, libnvpair, libavl ship under `/lib` (slice `lib/` + `lib/amd64/`);
**libidmap ships under `/usr/lib`, not `/lib`** (the gap doc said lib/amd64; corrected
to usr/lib + usr/lib/amd64).  Added the usr/lib `.so` dev symlinks too, so a build
passing `-lsec`/`-lnvpair` links the store library.  NEEDED closure verified
self-contained: libsec -> libavl, libidmap; libnvpair -> libnsl (already present);
libidmap -> libavl, libnsl; libavl -> libc.

- solnix commit **7cdefef1** (wip/m3stdenv1), rebases to **77ef9b73** on main.
- Proven: libc slice drv changed (40j46cy0 -> new) and evals; python3 re-evals clean.
- Critical path: coreutils/gnutar/gnused are stdenv tools in python3's build closure.
- **LANDING NOTE: this is a world-wave REPLACE.**  The libc slice is the foundation of
  the whole x86 world; lane-push-check shows 2011 of 2020 x86 attrs move and 1960
  served packages republish (same name-version, so a REPLACE wave with dangle/afterstate
  recompute, not an APPEND).  aarch64: 0 moved (the aarch64 slice is a separate file,
  untouched; this fix is x86-only, matching the x86_64-solaris python3 target).

## Gaps NOT fixed (the next build lane's list)

These cannot be settled by eval; only a real build reveals them.  Ordered by expected
likelihood, from M2's measured fix-rate and the illumos C surface:

1. **libffi 3.7.0** (python ctypes): the classic illumos risk is ffi closures and
   trampolines (mmap of an executable page, SELinux-free but illumos has its own
   mprotect/membar semantics).  The expression uses `platforms.all` and no SunOS
   branch, so it falls to the generic path; if it fails it is a per-package SunOS
   fix (closure allocation), not a stdenv gap.  M2 named this the next likely illumos
   fix.  python3's ctypes module needs it.
2. **sqlite / gdbm / mpdecimal / expat** (python's _sqlite3/_gdbm/_decimal/pyexpat):
   generic-path builds, each with `doCheck = true` (test-phase risk, likely XFAIL/
   exclude, not a build fix).  gdbm builds a libgdbm_compat/ndbm shim that can trip on
   illumos's own ndbm.
3. **readline 8.3p3**: links the store ncurses (M2-verified for bash's readline), so
   the libtermcap class should not recur; confirm bin/python3 carries no host
   libtermcap after the bash fix generalises.
4. **tcl / expect / dejagnu**: pulled as build/test deps; tcl's configure has a long
   history of SunOS branches upstream, usually fine; expect may need a pty/SunOS nit.
5. **python3 itself (cpython 3.14.6)**: no SunOS handling in the expression; falls to
   the generic non-Darwin path.  Two spots to watch at build time: `LIBS = -lcrypt`
   (resolves to the store libxcrypt, which M2 built, so fine) and the setup.py module
   detection that greps for system libs (may miss a store lib path; the generic
   LDFLAGS/CPPFLAGS env block should cover it).  Its `meta.platforms` excludes solaris
   (hence `allowUnsupportedSystem`); adding `lib.platforms.illumos` to cpython's
   platforms is a clean one-line polish (recommended, not blocking).
6. **The autotools/aclocal/pkg.m4 ordering class** (M2's gnumake blocker): any closure
   member whose autoreconf needs a third-party .m4 may need the ACLOCAL_PATH nudge
   until the root cause in autoreconfHook is fixed once.

None of these is known to block; they are the ordered watch-list for the build pass.
M2's lesson holds: once the stdenv is right, leaf tools need zero per-package fixes, so
the residual is likely 0-3 small per-package SunOS fixes across these, not a port each.

## M3 estimate update

nixpkgs2 (M2) estimated **4-7 weeks per lane** for M3, dominated by the python3 closure
(~80 drvs, 3-6 expected illumos fixes), the one-time libc-slice + aclocal fixes, and
build wall-time at scale.

This lane refines that:

- **The eval half of python3's closure is DONE** (all 206 drvs instantiate; the 80
  packages resolve).  That removes the "does the graph even close for x86_64-solaris"
  risk, which was non-trivial (M2 had python3 not evaluating cleanly).
- **Two of the one-time gaps are fixed** (libc-slice, bash-libtermcap), both proven by
  eval, both on the critical path.  The libc-slice fix was the single highest-leverage
  one-time item (it clears a whole class and is a prerequisite for coreutils/tar/find
  in the stdenv closure).
- **What remains is build wall-time + the per-package build-time residual**, which is
  exactly the part that needs an x86_64-solaris host and cannot be shortened by eval.
  With a host, the first python3 build is days (serial, ~80 builds, a few fix-rebuild
  cycles), not weeks; the 4-7 week figure was the whole-M3 (top-500) estimate, of which
  python3 is the anchor.
- **Net:** python3-closure-builds is now gated ONLY on provisioning an x86_64-solaris
  build host.  The eval + gap work is off the critical path.  Estimate for
  python3-builds, given a host: **3-7 days** of serial build + fix cycles.  The broader
  M3 (top-500 reachable) stays at **4-7 weeks** behind python3, dominated by rust and
  ghc (M4-class toolchain bootstraps) and build wall-time.

## Branches (signed iq8+ on floki)

- solnix-pkgs **wip/m3stdenv1-pkgs = 9b4ca91** (on wip/nixpkgs2 900b8898): patch 0009
  gains the bash SunOS termcap hunk.
- solnix **wip/m3stdenv1 = 7cdefef1** (on wip/nixpkgs2-solnix 7fff94d1; rebases clean to
  77ef9b73 on main): libc slice carries libsec/libnvpair/libavl/libidmap.
- Both depend on M2's branches landing first (wip/nixpkgs2, wip/nixpkgs2-solnix).

## Honest bottom line

M3 for python3 is NOT done: python3 did not build, because no x86_64-solaris build host
existed this lane.  What is done: the closure evaluates clean, the exact build target is
ready, and the two known store-purity gaps on its critical path are fixed and proven.
The next lane needs one thing to finish M3-for-python3: an x86_64-solaris host.  Then it
runs the one `nix build` above, works the ordered per-package residual list, and checks
run + reproduce.
