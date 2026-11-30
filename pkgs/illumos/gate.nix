# pkgs.illumos.gate — the illumos-gate proto area, BUILT from pinned source
# inside a Nix derivation on illumos.
#
# GATE A of docs/design-gate-derivation.md §1, the real BUILD variant. This
# replaces the previous PROTO-INGEST (which imported an already-built
# /code/illumos-gate/proto/root_i386 via builtins.path). The ingest proved the
# proto-as-store-path model but left the kernel and core userland outside Nix.
# docs/image-nixification-gap.md measured the consequence: an installer image of
# 1,368 hand-copied ELF binaries with /nix EMPTY, because `df`, `useradd`,
# `zpool`, `svcadm` and the kernel were not derivations. They become derivations
# here, which is what makes `storeContents = [ toplevel ]` reachable at all.
#
# WHAT THIS RUNS: the recipe scripts/oi-gate-build.sh proved green —
#   usr/src/tools/env/illumos.sh -> solnix.sh, EMPTY the gcc-14 shadow compilers,
#   unset ON_CLOSED_BINS, PERL_VERSION=5.42 / PERL_VARIANT=-thread-multi,
#   MAKE=<gate>/wrapmake (dmake -m serial), then `nightly solnix.sh || true`.
# Serial, so hours rather than minutes — one-time, then cached.
#
# WHY `|| true` IS CORRECT, AND WHY THE ASSERTIONS ARE THEREFORE MANDATORY:
# nightly EXITS NON-ZERO WHILE STILL PRODUCING A GOOD KERNEL. Measured: without
# /usr/ast/bin/msgcc every libast `.mso` target dies Error 127 and the CHECK
# phase fails, while uts/ has ALREADY staged a working unix + genunix into the
# proto. The exit code is therefore not a verdict on the proto. This derivation
# INSPECTS THE PROTO instead: unix, genunix and libc must exist AND be
# ELFCLASS64/EM_AMD64, and usr/include must exist, or the build FAILS.
# That assertion has a runnable negative control — scripts/gatefod-assert-proto.sh
# holds the identical logic plus a selftest that fabricates empty / partial /
# wrong-arch / zero-byte-stub protos and requires each to be REJECTED (and a
# complete one to be ACCEPTED, so it cannot "pass" by rejecting everything).
#
# FOD (fixed-output) vs plain derivation — see docs/gate-fod-findings.md.
# An outputHash is only meaningful if the output is byte-reproducible, and a WRONG
# outputHash is worse than none: it fails at DOWNLOAD time with a confusing hash
# mismatch instead of failing loudly at build time. So outputHash is OPT-IN here
# (default null -> a plain derivation, content-addressed by its own NAR as usual).
# Set it only from a measured two-build comparison. The gate embeds build
# timestamps, the build host's name and $SRC paths (design §6 risk #2), so the
# honest default is the non-FOD form.
#
# Build inputs are HOST-IMPURE by design for Phase 1 (design §1.3): /opt/onbld
# (nightly, dmake, ctfconvert/ctfmerge), the primary gcc and the JDK come from the
# host, which is legal under sandbox=false. The builder ASSERTS each exists and
# NEVER installs anything (a derivation must not mutate the host). Host prep is
# scripts/oi-build-host-setup.sh; the non-obvious prereqs are listed below.

{ # Pinned source. `srcDir` = a local checkout, imported with builtins.path so the
  # store path IS the pin (content-addressed by NAR hash). `rev` + `srcHash` =
  # fetch the tarball instead (the standalone analog of fetchFromGitHub; this
  # expression uses plain `derivation`, not nixpkgs stdenv, to match the rest of
  # pkgs/illumos and to iterate against the host's Nix directly).
  rev ? "4a5822399e3fef44493aeafd9551614e8530b2e8"
, srcHash ? null          # sha256 of the source tarball. null => srcDir required,
                          # since an unpinned network fetch is not reproducible.
, srcDir ? null           # local illumos-gate checkout to build from

  # protoUrl/protoHash — a PREBUILT proto, fetched by pinned hash. This is the
  # only variant reachable from a PURE evaluation (`nix eval .#...`), which is
  # what an installer front-end runs. Measured, not assumed:
  #   * builtins.getEnv returns "" in pure mode, so SOLNIX_GATE_PROTO is INERT
  #     there -- it works only under --impure or on the host eval path;
  #   * builtins.storePath is a hard error in pure mode ("not allowed in pure
  #     evaluation mode"), so falling through to a published store path does NOT
  #     help a pure eval either, even once that path substitutes;
  #   * a fixed-output derivation IS pure-legal, and evaluating it downloads
  #     nothing (builtins.fetchTarball, used here before, fetched 679 MB at eval).
  # So a hash-pinned FOD of the already-built proto is the pure-eval path. It
  # differs from srcHash below in WHAT it fetches: srcHash fetches SOURCE and
  # then runs a ~2h nightly build, whereas this fetches the BUILT proto and runs
  # no build at all. protoUrl is the banked proto tarball, protoTarHash its flat
  # sha256, protoHash the NAR hash of the unpacked tree (fetch-tarball.nix, the
  # nixpkgs fetchzip shape).
, protoUrl ? "https://s3.solnix.io/solnix-cache/proto/x86_64-gate-4a5822399e-w13-20261129/proto-root_i386-gate-4a5822399e-w13.tar.gz"   # 4a5822399e + the 24 patches below (w13); URL proposed to infra, not yet served (the URL is not in any out path)
, protoTarHash ? "71833f3fc0e24f0cbed3fa9b28f48cfcf4910888fcbcf2567430c47bfb49f904"
, protoHash ? "1fndh12yb1k26yrir1j9rzpnik0gmz5r93imha3rzfqjb4zjpsq6"
  # patches: applied to the pinned source (patch -p1 --fuzz=0) by the BUILD variant only; the prebuilt proto above was
  # built from exactly this list: kernel-nd.nix's (0001..0016, no 0004/0013), 0011 (libld, userland), 0017, 0019, 0020, and
  # the libumem series 0024..0027 (userland, plus 0026's uts hunk, which kernel-nd takes on its own), and 0034 (sed).
  # 0017 is userland (lx_brand.so.1, lxinit, libc's private hooks, the zone tools), and it needs 0015's kernel headers
  # (sys/zone.h, sys/brand.h) under it, and 0016's Makefile rows beside it. 0019 and 0020 are userland too (libc and the
  # libraries that open helper modules; ld.so.1), so kernel-nd does not take them.  0032 and 0033 (usbvc poll and V4L2
  # frame enumeration) are kernel patches that kernel-nd takes too; the proto takes them for 0033's sys/videodev2.h,
  # which userland V4L2 software (PipeWire, GStreamer) builds against.
  # 0037 (libdladm, simnet, sys/mac_wifi.h: dladm show-wifi ac/ax and ifspeed) is listed for the BUILD variant only;
  # the w13 proto above predates it, and the next world wave's proto build takes it (HOLD-next-wave.md, wifi2).
, patches ? [ ../../scripts/patches/0001-tscc_pit-default-pit_is_broken.patch
              ../../scripts/patches/0002-tzmon-thinkpad-hkey-enable.patch
              ../../scripts/patches/0003-usbecm-usb-pipe-xopen.patch
              ../../scripts/patches/0005-tzmon-thinkpad-dgpu-off.patch
              ../../scripts/patches/0006-xhci-ss-warm-reset.patch
              ../../scripts/patches/0007-usbecm-link-state-on-disconnect.patch
              ../../scripts/patches/0008-xhci-readdress-after-port-reset.patch
              ../../scripts/patches/0009-zfs-seek-hole-flush-mmap.patch
              ../../scripts/patches/0010-opteron-pcbe-probe-perfevtsel.patch
              ../../scripts/patches/0011-libld-reloc-sort-symndx.patch
              ../../scripts/patches/0012-poll-nested-wake.patch
              ../../scripts/patches/0014-blkdev-trim-wait-18615.patch
              ../../scripts/patches/0015-lx-kernel-support.patch
              ../../scripts/patches/0016-lx-brand-modules.patch
              ../../scripts/patches/0017-lx-userland.patch
              ../../scripts/patches/0019-store-relative-module-paths.patch
              ../../scripts/patches/0020-rtld-one-libc-per-link-map.patch
              ../../scripts/patches/0024-libumem-x86-guard-ptc.patch
              ../../scripts/patches/0025-umem-free-null.patch
              ../../scripts/patches/0026-vmem-create-shift.patch
              ../../scripts/patches/0027-libumem-small-magazines.patch
              ../../scripts/patches/0032-usbvc-chpoll.patch
              ../../scripts/patches/0033-usbvc-v4l2-frame-enum.patch
              ../../scripts/patches/0034-sed-inplace-s_isreg.patch
              ../../scripts/patches/0037-dladm-show-wifi-ac-ax-and-ifspeed.patch ]
, onbld ? "/opt/onbld"
, gcc ? "/usr/gcc/10"     # primary compiler (the gate's own default at this rev)
, javac ? "/usr/java/bin/javac"
, perlVersion ? "5.42"    # gate default is 5.10.0; OI Hipster ships 5.42
, perlVariant ? "-thread-multi"
, outputHash ? null       # set ONLY from a measured reproducible build; see above
, keepLog ? true          # copy the nightly logs to $out/.nightly-log; they are
                          # small next to a ~1 GB proto and every failure so far
                          # was diagnosed from them
, buildRoot ? "/var/tmp"  # where the writable build copy lives. NOT /tmp: illumos
                          # /tmp is tmpfs (RAM) and the tree grows tens of GB.
}:

# THE ASSERTION STAYS, and it still throws rather than yielding a silently empty
# world -- it has just moved down one rung. protoUrl+protoHash is a THIRD way to
# have a gate, so it joins the disjunction; with all three absent this fails
# exactly as before, at eval time, naming the cause.
assert srcDir != null || srcHash != null || (protoUrl != null && protoHash != null);

let
  src =
    if srcDir != null
    then builtins.path { path = srcDir; name = "illumos-gate-${builtins.substring 0 10 rev}"; }
    else builtins.fetchTarball {
      url = "https://github.com/illumos/illumos-gate/archive/${rev}.tar.gz";
      sha256 = srcHash;
    };

  # Host tools the build needs, and what breaks without each. Every one of these
  # was found by a build FAILING, not by reading documentation.
  hostPrereqs = [
    { path = "${onbld}/bin/nightly";         why = "the build driver itself"; }
    { path = "${onbld}/bin/i386/dmake";      why = "MAKE=wrapmake execs it with -m serial"; }
    { path = "${onbld}/bin/i386/ctfconvert"; why = "CTF for the kernel objects (mdb/dtrace)"; }
    { path = "${onbld}/bin/i386/ctfmerge";   why = "CTF merge into genunix"; }
    { path = "${gcc}/bin/gcc";               why = "primary compiler"; }
    { path = javac;                           why = "gate build tools (nightly probes this exact path)"; }
  ];

  # Soft prereqs: absent ones do not stop the kernel from building, but they DO
  # make nightly report FAILED — exactly the trap the proto assertions exist for.
  # Warn loudly so the log names which one was missing.
  softPrereqs = [
    { path = "/usr/ast/bin/msgcc";     why = "libast .mso targets; absent => Error 127 storm + CHECK FAILED, kernel still fine"; }
    { path = "/usr/bin/makeinfo";      why = "texinfo doc targets"; }
    { path = "/usr/include/idn/api.h"; why = "libc iconv/idnkit headers"; }
    { path = "/usr/bin/git";           why = "some gate tools probe it for version stamps"; }
  ];

  prereqCheck = pfx: fatal: ps:
    builtins.concatStringsSep "\n" (map (p: ''
      if [ ! -e "${p.path}" ]; then
        echo "${pfx}: missing ${p.path} -- ${p.why}" >&2
        ${if fatal then ''exit 1'' else ":"}
      fi
    '') ps);
  # PREBUILT path: the already-built proto as a fixed-output derivation. No gate
  # build runs and eval downloads nothing. The output path is
  # /nix/store/s7zkx8nx...-illumos-gate-proto (name + NAR hash): Nix substitutes
  # it from a cache that has it, else downloads and unpacks the tarball. This is
  # the branch a pure eval takes.
  # name: fetchTarball's default store name is "source", which gives the same
  # bytes a different store path from the host's `nix store add-path` copy
  # (...-illumos-gate-proto). MEASURED: identical NAR hash
  # (sha256-Hdk/8nbe..., 679,840,760 B) at /nix/store/swgg9jyp...-source on the
  # dev box and /nix/store/wn8w5j1p...-illumos-gate-proto on bhost, so EVERY
  # derivation hash differed between a flake eval and a host build, and a
  # `--flake` install would rebuild the whole chain (gcc included) instead of
  # reusing it. Naming it makes both evaluations agree.
  prebuiltProto = import ./fetch-tarball.nix {
    url = protoUrl; sha256 = protoTarHash; narHash = protoHash; name = "illumos-gate-proto";
  };
in
# Prefer a real BUILD when the caller pinned source (srcDir/srcHash); otherwise
# use the hash-pinned prebuilt proto. The assertion above guarantees at least one
# of the three exists, so there is no silent-empty-world branch here.
if srcDir == null && srcHash == null then prebuiltProto else
derivation ({
  name = "illumos-gate-proto";
  system = builtins.currentSystem; # x86_64-solaris; BUILDS only on illumos.
  builder = "/usr/bin/bash";
  PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin:/sbin";

  inherit src rev onbld gcc javac perlVersion perlVariant buildRoot;
  keepLog = if keepLog then "1" else "";
  patches = builtins.concatStringsSep " " (map (p: "${p}") patches);

  args = [ "-c" ''
    set -eu

    # NIX'S BUILDER HAS NO LOGNAME/USER, AND THE GATE REQUIRES THEM.
    # Measured on this host, not assumed: a probe derivation's `env` prints exactly
    # HOME=/homeless-shelter, NIX_BUILD_CORES, NIX_BUILD_TOP, NIX_LOG_FD, NIX_STORE,
    # PATH, PWD, SHLVL, TEMP*, TERM, TMP*, builder, name, out, system -- no LOGNAME
    # and no USER. usr/src/tools/env/illumos.sh does `export STAFFER="$LOGNAME"`, and
    # nightly's staffer() runs `eval su $STAFFER -c '...'` whenever it is root
    # (ISUSER -eq 0). With STAFFER empty that expands to `su -c <cmd>`, where illumos
    # su reads -c as the USERNAME and prints "Usage: su [-] [ username [ arg ... ] ]";
    # nightly then dies before it ever creates proto/. THIS IS THE FIRST REAL
    # NIX-VS-NIGHTLY INCOMPATIBILITY, and it is a missing environment variable -- not
    # a sandbox restriction and not the absent SYS_spawn. Setting LOGNAME/USER fixes
    # it: staffer() becomes a well-formed `su root -c`.
    export LOGNAME="''${LOGNAME:-root}"
    export USER="''${USER:-$LOGNAME}"

    echo "=== host prereqs (impure by design, Phase 1; design §1.3) ==="
    ${prereqCheck "FATAL" true hostPrereqs}
    ${prereqCheck "WARN" false softPrereqs}

    # The gate build WRITES into its source tree (proto/, log/, objects), so the
    # read-only store src must be copied out first.
    # ⚠️ THE BUILD PATH MUST BE FIXED, NOT RANDOM. This was `mktemp -d
    # "$buildRoot/gate-build.XXXXXX"`, and the measured cost was the single largest
    # source of irreproducibility: 125 of 152 differing files in the two-build
    # comparison differed ONLY because the random directory name is embedded in their
    # DWARF/comment sections. Verified by dumping the bytes -- run A carried
    # "/var/tmp/gate-build.VPWgKb/illumos-gate/usr/src/common/avl/..." where run B
    # carried "/var/tmp/gate-build.mPafJD/...", same length, same everything else.
    # A fixed path makes those 125 files reproducible for free. It also means two
    # concurrent builds on one host would collide, which is why the lock is explicit.
    GATE="$buildRoot/solnix-gate-build/illumos-gate"
    WORK="$buildRoot/solnix-gate-build"
    if [ -e "$WORK/.lock" ]; then
      echo "FATAL: $WORK/.lock exists -- another gate build is using the fixed build" >&2
      echo "       path. Wait for it, or remove the lock if it is stale." >&2
      exit 1
    fi
    # A previous run's tree would make this build incremental (and its staleness has
    # caused bogus link failures before), so start clean. find -delete, never a
    # recursive force remove.
    if [ -d "$WORK" ]; then
      find "$WORK" -mindepth 1 -delete 2>/dev/null || true
    fi
    mkdir -p "$WORK"
    : > "$WORK/.lock"
    # HOME=/homeless-shelter does not exist, and gate build tools write dot-files
    # into $HOME. Point it at a real writable dir inside the build tree (fixed path,
    # so it cannot leak a random name into anything either).
    export HOME="$WORK/home"
    mkdir -p "$GATE" "$HOME"
    echo "=== copy pinned source -> $GATE ==="
    cp -a "$src/." "$GATE/"
    chmod -R u+w "$GATE"
    cd "$GATE"
    for p in $patches; do echo "=== patch $p"; patch -p1 --fuzz=0 < "$p"; done
    # the lx userland (0017): lx_brand.so.1's source and libc's zone_get_nroot(). Bare 4a5822399e fails both.
    case " $patches " in *-lx-userland.patch*)
      [ -f usr/src/lib/brand/lx/lx_brand/common/lx_brand.c ] && grep -q '^zone_get_nroot()' usr/src/lib/libc/port/sys/zone.c \
        || { echo "FATAL: lx userland (0017) not applied" >&2; exit 1; } ;;
    esac
    # 0019/0020: modules relative to the library that opens them, and one libc per link-map list.
    case " $patches " in *-store-relative-module-paths.patch*)
      grep -q 'selfpath_resolve' usr/src/lib/libc/port/gen/iconv.c \
        || { echo "FATAL: store-relative module paths (0019) not applied" >&2; exit 1; } ;;
    esac
    case " $patches " in *-usbvc-v4l2-frame-enum.patch*)
      grep -q 'VIDIOC_ENUM_FRAMESIZES' usr/src/uts/common/sys/videodev2.h \
        || { echo "FATAL: videodev2.h frame enumeration (0033) not applied" >&2; exit 1; } ;;
    esac
    case " $patches " in *-rtld-one-libc-per-link-map.patch*)
      grep -q 'A process has one libc per link-map list' usr/src/cmd/sgs/rtld/common/analyze.c \
        || { echo "FATAL: one libc per link-map (0020) not applied" >&2; exit 1; } ;;
    esac
    # 0024..0027: the libumem series (the _x86 guard, umem_free(NULL, size), the vmem_create shift, cr magazines).
    case " $patches " in *-libumem-small-magazines.patch*)
      grep -q '^#if !defined(__x86)' usr/src/lib/libumem/common/malloc.c \
        && grep -q '^	if (buf == NULL)$' usr/src/lib/libumem/common/umem.c \
        && grep -q 'VMEM_FREELISTS) ? 1UL << i : 0;' usr/src/lib/libumem/common/vmem.c \
        && grep -q '{ 3,	16,	1024,	32768	}' usr/src/lib/libumem/common/umem.c \
        || { echo "FATAL: libumem series (0024..0027) not applied" >&2; exit 1; } ;;
    esac
    # 0034: sed -i refuses a symbolic link (S_ISREG, not the S_IFREG bit).
    case " $patches " in *-sed-inplace-s_isreg.patch*)
      grep -q 'if (!S_ISREG(sb.st_mode))' usr/src/cmd/sed/main.c \
        || { echo "FATAL: sed in-place S_ISREG patch (0034) not applied" >&2; exit 1; } ;;
    esac
    # 0037: dladm show-wifi reads MAC_PROP_MEDIA (ac, ax) and the ifspeed kstat (rates above 63.5 Mb/s).
    case " $patches " in *-dladm-show-wifi-ac-ax-and-ifspeed.patch*)
      grep -q 'WIFI_MEDIA_80211AC' usr/src/uts/common/sys/mac_wifi.h \
        && grep -q '^do_get_ifspeed(' usr/src/lib/libdladm/common/libdlwlan.c \
        || { echo "FATAL: dladm show-wifi ac/ax + ifspeed (0037) not applied" >&2; exit 1; } ;;
    esac

    echo "=== env file: solnix.sh (the oi-gate-build.sh recipe) ==="
    cp usr/src/tools/env/illumos.sh solnix.sh
    # gcc-14 shadow compilers are not installed; an EMPTY shadow is fine, a
    # missing one is a hard failure.
    sed -i '/^export SHADOW_CCS=gcc14/d; /^export SHADOW_CCCS=gcc14/d' solnix.sh
    printf 'export SHADOW_CCS=\nexport SHADOW_CCCS=\n' >> solnix.sh
    # fully-open gate: nightly errors if ON_CLOSED_BINS is set but the dir is absent.
    sed -i '/^export ON_CLOSED_BINS=/d' solnix.sh
    echo 'unset ON_CLOSED_BINS' >> solnix.sh
    # without this, every cmd/perl/contrib module dies
    # "/usr/perl5/5.10.0/bin/.../perl: not found" and packaging silently skips.
    printf 'export PERL_VERSION=%s\nexport PERL_VARIANT=%s\n' "$perlVersion" "$perlVariant" >> solnix.sh
    # nightly hardcodes DMAKE_MODE=parallel, under which libc's target-specific
    # conditional CPPFLAGS leak between object variants that share a source file
    # (-D_C89_INTMAX32, meant for vsprintf_c89.o, lands on pics/vsprintf.o) and
    # libc.so.1 fails to link with `_sprintf_c89 multiply-defined`. DMAKE_MAX_JOBS=1
    # is NOT enough -- it only limits jobs inside the parallel engine. Pointing
    # $MAKE at a wrapper running `dmake -m serial` disables that engine for every
    # recursive make.
    cat > "$GATE/wrapmake" <<WRAP
    #!/bin/sh
    exec $onbld/bin/i386/dmake -m serial "\$@"
    WRAP
    chmod +x "$GATE/wrapmake"
    echo "export MAKE=$GATE/wrapmake" >> solnix.sh
    # nightly writes proto/ and log/ under CODEMGR_WS. The template derives it from
    # `git rev-parse --show-toplevel`, which cannot work here (the store copy carries
    # no .git), so pin it at our writable copy.
    sed -i "s,^export CODEMGR_WS=.*,export CODEMGR_WS=\"$GATE\"," solnix.sh
    # STAFFER defaults to $LOGNAME (absent under Nix, see the top of this builder).
    # Pin it explicitly so `su $STAFFER -c` stays well-formed regardless, and point
    # MAILTO at the same name -- the sendmail notification cannot work on this image
    # ("mailwrapper: cannot exec /usr/lib/smtp/sendmail/sendmail") but that is
    # cosmetic, affecting only the completion mail.
    printf 'export STAFFER=%s\nexport MAILTO=%s\n' "$LOGNAME" "$LOGNAME" >> solnix.sh
    # VERSION: nightly does `git -C $CODEMGR_WS describe --long --all --dirty` and
    # fatal_error "Error: VERSION not set" if that comes back empty. It DOES come back
    # empty here, and the reason is not a missing .git -- measured: the build copy has
    # one. `git describe` only considers refs that are ANCESTORS of HEAD, and a pinned
    # historical rev has none (refs/heads/master is a DESCENDANT), so it prints
    # "fatal: No tags can describe 'ac45d71...'". Pinning VERSION explicitly fixes it
    # and is strictly BETTER for reproducibility than letting git derive it: a
    # describe-derived version carries --dirty state and whatever refs the local clone
    # happens to have, which is per-machine. This string lands in `uname -v`.
    printf 'export VERSION=solnix-%s\n' "$(echo "$rev" | cut -c1-12)" >> solnix.sh
    # `dtrace -G` records the BUILD HOST's uname(2) (nodename solnix-builder-build, `uname -v`) in every USDT object's DOF
    # (libdtrace dt_open.c uname(&dt_uts); dt_dof.c adds DOF_SECT_UTSNAME + DOF_SECT_COMMENTS unless DTRACE_D_STRIP), and libc,
    # libzpool, mountd, nfsmapid, isnsd, libfksmbsrv ship it. solnix.io policy: no build-host facts in a NAR (exception E1).
    # -xstrip drops only those two unloadable sections; probes register and fire the same (measured, pii1 dofx.sh on the OI build host).
    sed -i 's@^DTRACE=\([[:space:]]*\)/usr/sbin/dtrace -xnolibs$@DTRACE=\1/usr/sbin/dtrace -xnolibs -xstrip@' usr/src/Makefile.master
    grep -q '^DTRACE=.*/usr/sbin/dtrace -xnolibs -xstrip$' usr/src/Makefile.master || { echo "FATAL: DTRACE -xstrip not applied" >&2; exit 1; }
    # No `git clean`: the store src is pristine by construction (that is what
    # pinning it buys), so the interrupted-run reset the imperative script needs
    # is moot here.

    echo "=== nightly. Its EXIT CODE IS NOT THE VERDICT -- see the header. ==="
    "$onbld/bin/nightly" solnix.sh \
      || echo "nightly exited non-zero (expected; the proto assertions decide)"

    PROTO="$GATE/proto/root_i386"
    echo "=== assert the proto is REAL (negative control: scripts/gatefod-assert-proto.sh selftest) ==="
    [ -d "$PROTO" ] || { echo "FATAL: no proto dir at $PROTO -- the build produced nothing" >&2; exit 1; }

    # POSIX-only ELF check: illumos has no stat(1) (not even gstat) and no
    # readlink(1), and both have SILENTLY broken checks in this project before (a
    # `stat -c %s` gate that was always false; a `$(readlink)` that expanded empty
    # so `ln -sf ""` no-oped and a ramdisk shipped 0 of 13 /dev nodes). od(1) and
    # wc(1) ship on every illumos.
    # ELFCLASS64 = e_ident[EI_CLASS] (offset 4) == 2; EM_AMD64 = e_machine (18) == 62.
    # The numbers are compared with -eq, NOT with `=`: illumos od ZERO-PADS numeric
    # output and GNU od does not, so the same byte reads "2" under GNU od and "002"
    # under illumos od (e_machine: "62" vs "00062"). A string compare passed on Linux
    # and FAILED on illumos, which is where this actually runs. Arithmetic comparison
    # is padding-agnostic.
    elf64_amd64() {
      [ -f "$1" ] || return 1
      magic=$(od -An -tx1 -N4 "$1" | tr -d ' \n')
      [ "$magic" = "7f454c46" ] || return 1
      cls=$(od -An -tu1 -j4 -N1 "$1" | tr -d ' \n')
      [ "$cls" -eq 2 ] 2>/dev/null || return 1
      mach=$(od -An -tu2 -j18 -N2 "$1" | tr -d ' \n')
      [ "$mach" -eq 62 ] 2>/dev/null || return 1
      return 0
    }

    fail=0
    check_elf() {  # $1 = proto-relative path, $2 = what it is
      f="$PROTO/$1"
      if [ ! -f "$f" ]; then
        echo "FATAL: proto missing $1 ($2)" >&2; fail=1; return
      fi
      if elf64_amd64 "$f"; then
        echo "OK   $1 -- ELFCLASS64/EM_AMD64 ($(wc -c < "$f" | tr -d ' ') bytes)"
      else
        echo "FATAL: $1 is not ELFCLASS64/EM_AMD64 ($2)" >&2; fail=1
      fi
    }
    check_elf platform/i86pc/kernel/amd64/unix "the kernel"
    check_elf kernel/amd64/genunix            "the generic kernel module"
    check_elf lib/amd64/libc.so.1             "libc"
    case " $patches " in *-lx-userland.patch*)
      check_elf usr/lib/amd64/lx_brand.so.1   "the lx brand library (0017)"
      check_elf usr/lib/brand/lx/amd64/lx_vdso.so.1 "the lx vDSO (0017)"
      [ -x "$PROTO/usr/lib/brand/lx/lxinit" ] || { echo "FATAL: proto missing usr/lib/brand/lx/lxinit (0017)" >&2; fail=1; } ;;
    esac
    [ -d "$PROTO/usr/include" ] || { echo "FATAL: proto has no usr/include (headers)" >&2; fail=1; }
    [ "$fail" = 0 ] || { echo "FATAL: proto assertions FAILED -- refusing to install a broken proto" >&2; exit 1; }

    echo "=== install: proto -> \$out ==="
    mkdir -p "$out"
    # cp -a preserves symlinks (usr/lib/amd64/*.so -> ../../../lib/amd64/*.so.N),
    # perms, and -- critically -- the CTF sections in the kernel objects. No strip
    # and no fixup: this is illumos ELF and Linux ELF fixup would corrupt it.
    cp -a "$PROTO/." "$out/"

    # the nightly log records `uname -a`, the build host's name and /root dot-files: kept in the build log, never in $out.
    if [ -n "$keepLog" ] && [ -d "$GATE/log" ]; then
      cat "$GATE/log/latest/nightly.log" >&2 2>/dev/null || true
    fi

    echo "=== gate proto installed: $(find "$out" -type f | wc -l | tr -d ' ') files ==="

    # Reclaim the build tree and release the lock. The tree is tens of GB and
    # $buildRoot is a real filesystem, so leaving it behind fills the disk after a few
    # builds (and the determinism measurement deliberately builds twice). find -delete,
    # never a recursive force remove. Only on SUCCESS: a failed build's tree is the
    # evidence, and its .lock deliberately stays so the failure is noticed.
    find "$WORK" -mindepth 1 -delete 2>/dev/null || true
    rmdir "$WORK" 2>/dev/null || true
  '' ];
}
// (if outputHash == null then { } else {
  # FOD form, reachable only when a caller passes a hash it MEASURED.
  outputHashMode = "recursive";
  outputHashAlgo = "sha256";
  inherit outputHash;
}))
