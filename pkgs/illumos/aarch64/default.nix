# solnix aarch64 illumos world — standalone Nix expression for the illumos build
# host. MIRRORS pkgs/illumos/default.nix (the x86_64 world slices) for the
# richlowe/arm64-gate aarch64 proto (A3). Build on an illumos host with Nix
# 2.3.16 (currentSystem x86_64-solaris; the slices are aarch64 ELF but the
# slicing/relocation runs on the amd64 host — cross, per design §3.5):
#   nix-build pkgs/illumos/aarch64/default.nix -A gate
#   nix-build pkgs/illumos/aarch64/default.nix -A libc
#   nix-build pkgs/illumos/aarch64/default.nix -A rtld
#   nix-build pkgs/illumos/aarch64/default.nix -A ld
#   nix-build pkgs/illumos/aarch64/default.nix -A sys
#   nix-build pkgs/illumos/aarch64/default.nix -A systemPath
#
# KEY DIFFERENCES FROM x86_64 (docs/design-aarch64-bootstrap.md §3):
#   - proto = proto/root_aarch64 (LP64-only, NO amd64/ ISA subdir). Libs and crt
#     live directly in lib/ and usr/lib/; `lib/64 -> .` + `usr/lib/64 -> .`
#     compat symlinks. So $ORIGIN parts collapse to just [ "$ORIGIN" ] and lib
#     dirs are lib/ + usr/lib/ (no lib/amd64).
#   - kernel: platform/armv8/kernel/aarch64/unix + kernel/aarch64/genunix
#     (NOT platform/i86pc/.../amd64/unix).
#   - libm soname is libm.so.0 (aarch64), not libm.so.1/.2.
#   - elfedit/elfdump are aarch64-native in the proto (only RUN on aarch64), so
#     the RELOCATION still uses the HOST (amd64) /usr/bin/elfedit — same as
#     x86_64: the mechanism is arch-independent, the host tool edits the aarch64
#     ELF's DT_RUNPATH string in place. (mk-illumos-component default elfedit.)

# gate: an already-built aarch64 proto store path (pass it; the default ingests the build
# host's proto dir). system: aarch64-solaris when built ON aarch64 (aa64nix, native);
# the old cross default (the x86 host's currentSystem) is kept for the slices-on-x86 path.
# stage: "final" = every recipe store-only (a64h; ./tools.nix: store PATH + path gate), its tools from the "seed" instance, which is
# this same set built the stage0 way (/usr/gnu, /opt/ooce, /opt/nixboot). NixOS's stdenv bootstrap in two stages; the seed's outs
# are the served aarch64 rows. gate/libc/ld/rtld are shared bootstrap tools (one drv in both stages); gcc and sys are not, so
# ./seed-main/README.md's "same drvs" check holds for those four only.  The seed gcc 14 is main's frozen one.  The world gcc
# 14 (./gcc-src.nix) is built BY the seed gcc (stage0 = the boot instance's cc-store-names), as x86's gcc 15 is by the seed gcc 14 wrapper,
# so rebuilding it needs no host compiler (docs/design-aarch64-bootstrap.md section 15).  The world sys carries the
# kernelObjects RUNPATH fix (../mk-illumos-component.nix), which the seed copy predates.
{ gate ? null, protoDir ? null, system ? builtins.currentSystem, stage ? "final" }:
let
  gate' = if gate != null then gate
          else import ./gate.nix ({ inherit system; } // (if protoDir == null then { } else { inherit protoDir; }));

  mkIllumosComponent = args: import ../mk-illumos-component.nix ({ gate = gate'; inherit system; } // args);

  # aarch64 libc lib dir (single ABI, no amd64). Baked as a cross-component
  # RUNPATH entry for consumers (rtld/ld). lib/64 -> . so "${libc}/lib" covers 64.
  libcLibDirs = [ "${libc}/lib" ];

  # GATE B: libc slice — LP64 only. All siblings live inside this component in
  # lib/, so intra-component resolution is $ORIGIN. crt + values + headers in
  # usr/lib + usr/include. No amd64 subdir anywhere.
  libc = mkIllumosComponent {
    name = "libc";
    originParts = [ "$ORIGIN" ]; # LP64-only; no lib/amd64 to reach.
    files = [
      # --- runtime libc + historically-split siblings (all in lib/) ---
      "lib/libc.so.1"
      "lib/libm.so.0"
      "lib/libsocket.so.1"
      "lib/libnsl.so.1"
      "lib/libresolv.so.2"
      "lib/libelf.so.1"
      "lib/libpthread.so.1"
      "lib/librt.so.1"
      "lib/libdl.so.1"
      "lib/libmd.so.1"
      # libc-adjacent siblings the coreutils/SMF pull
      "lib/libmp.so.2"
      "lib/libcustr.so.1"
      "lib/libofmt.so.1"
      "lib/libumem.so.1"
      # --- crt + values startup objects (usr/lib, no amd64) ---
      "usr/lib/crt1.o"
      "usr/lib/crti.o"
      "usr/lib/crtn.o"
      "usr/lib/values-Xa.o"
      "usr/lib/values-Xc.o"
      "usr/lib/values-Xs.o"
      "usr/lib/values-Xt.o"
      "usr/lib/values-xpg4.o"
      "usr/lib/values-xpg6.o"
      # link-editor .so -> .so.N symlinks
      "usr/lib/libc.so"
      "usr/lib/libm.so"
      "usr/lib/libsocket.so"
      "usr/lib/libnsl.so"
      "usr/lib/libresolv.so"
      "usr/lib/libelf.so"
      "lib/libc.so"
      "lib/libm.so"
      "lib/libsocket.so"
      "lib/libnsl.so"
      "lib/libresolv.so"
      "lib/libelf.so"
      # full system header tree
      "usr/include"
    ];
  };

  # rtld — ld.so.1 (the .interp target) + the libs it NEEDs (librtld/libld/
  # liblddbg in lib/). Its NEEDED libld/liblddbg also NEED libc/libelf -> libc
  # slice cross-dep. Single ABI, so $ORIGIN covers its siblings in lib/.
  rtld = mkIllumosComponent {
    name = "rtld";
    originParts = [ "$ORIGIN" ];
    files = [
      "lib/ld.so.1"          # aarch64 runtime linker (.interp target)
      "lib/librtld.so.1"     # NEEDED by ld.so.1
      "lib/libld.so.4"       # NEEDED by ld.so.1
      "lib/liblddbg.so.4"    # NEEDED by libld/ld.so.1
    ];
    depRunpaths = libcLibDirs; # librtld/libld -> libc/libelf from the libc slice
  };

  # ld — the Solaris link-editor. usr/bin/ld + the support libs it (and libld)
  # NEED: libld/liblddbg/libumem in lib/, libldstab (mapfile stabbing) in
  # usr/lib/. libelf + libc from the libc slice (cross-component RUNPATH).
  # usr/bin/ld reaches lib/ via $ORIGIN/../../lib; libldstab in usr/lib via
  # $out/usr/lib (selfLibDirs).
  ld = mkIllumosComponent {
    name = "ld";
    originParts = [ "$ORIGIN" "$ORIGIN/../../lib" ];
    files = [
      "usr/bin/ld"
      "lib/libld.so.4"
      "lib/liblddbg.so.4"
      "lib/libumem.so.1"
      "usr/lib/libldstab.so.1"
    ];
    selfLibDirs = [ "usr/lib" ]; # libldstab not reachable via $ORIGIN
    depRunpaths = libcLibDirs;   # libelf + libc from the libc slice
  };

  # sys — the kernel. armv8 platform unix + aarch64 genunix + the aarch64 kernel
  # module tree. Kernel modules carry NEEDED (their depends_on list) but must get
  # no RUNPATH: kernelObjects skips them in the relocation loop and checks the
  # result, and CTF survives cp -a verbatim.
  # unix IS at platform/armv8/kernel/aarch64/unix (confirmed in the restored
  # proto); genunix at kernel/aarch64/genunix.
  sys = mkIllumosComponent {
    name = "sys";
    originParts = [ "$ORIGIN" ]; # cosmetic: kernelObjects skips every object.
    kernelObjects = true;
    files = [
      "platform/armv8/kernel"   # unix + platform kernel modules
      "kernel"                  # genunix + shared kernel module tree
    ];
    # deps=[] : the kernel does not link userland libc. Nothing to relocate.
  };

  # systemPath — compose the world into one symlink-farm tree (design §4.2).
  # Plain derivation (no nixpkgs buildEnv) that symlink-merges the component
  # store paths with the runtime /usr,/lib,/sbin,/kernel,/platform layout.
  # aarch64 sanity paths (armv8 unix + aarch64 genunix, no amd64).
  # gcc FROM SOURCE on aarch64 (./gcc-src.nix): gcc.lib is the C++/unwind runtime.  The seed gcc builds it (NixOS stage chain), through
  # the boot instance's wrapper: the seed's own gccWrapper is written with the host's /usr/bin tools (drv-gate --closure, A1).
  # Store tools only (drv-gate A1, as x86 gcc15-src.nix): the seed's served tools, the proto's awk/nm (a64.illumosTools), and
  # the build tools gcc's own build runs that the seed lacks, from the boot instance below: perl and GNU c++filt (libstdc++'s
  # and libatomic's Sun symbol versioning, contrib/make_sunver.pl) and flex (gcc/gengtype-lex.cc).  Before, PATH reached the
  # build host's devroot perl, gc++filt and flex.  sh: libgcc's t-slibgcc-sld runs `sh move-if-change` by name (a64.shAlias,
  # the seed bash).  No objdump, as before: the plugin probe finds none and gcc builds without plugin support, as the A4 gcc.
  gcc = if stage == "boot" then seed.gcc else import ./gcc-src.nix { gate = gate'; libcSlice = libc; inherit ld system;
    stage0 = boot.cc-store-names; seedLib = seed.gcc.lib;
    tools = builtins.concatStringsSep ":" (map (p: "${p}/bin") [ seed.bash seed.gnumake seed.gnutar seed.gnugrep seed.gnused seed.gzip
      seed.xz seed.coreutils seed.findutils seed.diffutils seed.gnum4 a64.illumosTools a64.shAlias boot.homePkgs.perl ]);
    bash = seed.bash; m4 = "${seed.gnum4}/bin/m4"; flex = bootFlex; cxxfilt = "${boot.homePkgs.baseSet.binutils}/bin/gc++filt"; };
  # boot: this set with the frozen seed gcc as its compiler, for the build tools of the world gcc (NixOS's stdenv stages; x86's
  # gcc 15 takes its perl and binutils from the gcc 14 instance the same way).  Its recipes are this set's, store-only, so the
  # world gcc needs nothing from the build host but the fixed paths gcc-src.nix lists.  Only the world gcc uses it.
  boot = import ./. { gate = gate'; inherit system; stage = "boot"; };
  # flex 2.6.4, the version gcc_release generated gcc 14.3.0's gengtype-lex.cc with (its "flex 2.6.4" header; the same .l run
  # through nixpkgs' flex 2.6.4 gives the release file byte for byte, but for the #line path).  The tarball ships its own
  # generated scan.c and parse.c, so neither flex nor bison builds it.
  bootFlex = boot.srcPkgs.mkSrcPkg {
    pname = "flex"; version = "2.6.4";
    src = { url = "https://github.com/westes/flex/releases/download/v2.6.4/flex-2.6.4.tar.gz";
            sha256 = "e87aae032bf07c26f85ac0ed3250998c37621d95f8bd748b31f15b33c45ee995"; };
    deps = [ boot.homePkgs.world ]; nativeTools = [ boot.homePkgs.gnum4 ];   # GNU m4 (-P): the gate's m4 is SVR4
    build = ''
      MAKEINFO=true HELP2MAN=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-nls
      gmake -j8 MAKEINFO=true HELP2MAN=true; gmake install MAKEINFO=true HELP2MAN=true
      find "$out/share/doc" "$out/share/info" -delete 2>/dev/null || true
      "$out/bin/flex" --version | grep -qx 'flex 2\.6\.4' || { echo "FATAL: flex --version" >&2; exit 1; }
    '';
  };

  # nix 2.24.15 and its chain, from source with that gcc (./src.nix).
  # the seed is main's SERVED aarch64 seed, frozen (./seed-main/README.md; orchestrator decision (A), wave6x): wave6's recipe text does not
  # move it, so the store-only set builds from outs the cache serves (a fixed bootstrap, as nixpkgs' bootstrap-tools).
  seed = import ./seed-main/illumos/aarch64 { gate = gate'; inherit system; stage = "seed"; };
  # the perl build tool is this set's own store-only perl (homePkgs.perl), not the seed's: the seed perl reads the stage0 PATH, where
  # the aarch64 host's devroot /usr/bin/perl is, and perl 5.42.2's recipe rejects a host perl5 (FATAL on the aarch64 build host). tools.nix keeps perl off the tool
  # PATH of perl's own build closure (perl, gnupatch, zlib), so there is no cycle.
  a64 = if stage == "seed" then null else import ./tools.nix { gate = gate'; libcSlice = libc; inherit ld gcc seed system;
    perl = homePkgs.perl; } // {
    # per recipe: the build tools stage0 found in /usr/bin or /opt (dixa4 build logs: devroot bison, flex, autoconf-archive).
    perPkg = args: let p = ({
      boost = { nativeTools = [ final.bzip2-bin ]; };   # .tar.bz2
      tmux = { nativeTools = [ final.bison ]; };         # configure requires a yacc
      gdbm = { nativeTools = [ final.bison homePkgs.flex ]; };
      nix = { nativeTools = [ homePkgs.flex final.bison homePkgs.autoconf homePkgs.automake homePkgs.libtool ];
              aclocalDirs = map (p: "${p}/share/aclocal") [ final.autoconf-archive homePkgs.pkgconf homePkgs.libtool ]; };
      # configure bakes the absolute path of pr / m4 it found on PATH (the build-tools farm) into the ELF: name the store tool itself,
      # as nixpkgs does (diffutils PR_PROGRAM=coreutils/bin/pr; bison/flex run m4), so the reference is that tool, not the whole farm.
      diffutils = { build = "export PR_PROGRAM=${homePkgs.coreutils}/bin/pr\n" + args.build; };
      flex = { build = "export M4=${homePkgs.gnum4}/bin/m4\n" + args.build; };
      bison = { build = "export M4=${homePkgs.gnum4}/bin/m4\n" + args.build; };
      # xz's configure.ac forces POSIX_SHELL=/usr/xpg4/bin/sh on solaris* (for old Solaris' Bourne /bin/sh); on illumos /bin/sh is the
      # same ksh93 (both are links to it), and gate2 B9 rejects a /usr/xpg4 #! in the shipped xzgrep/xzdiff/xzless/xzmore.
      xz = { build = "export gl_cv_posix_shell=/bin/sh\n" + args.build + "\nhead -1 $out/bin/xzgrep | grep -qx '#!/bin/sh' || { echo 'FATAL: xzgrep #! is not /bin/sh' >&2; exit 1; }\n"; };
      # libgpg-error's configure.ac sets INSTALLSHELLPATH=/usr/xpg4/bin/sh for solaris* (no cache variable): gpgrt-config's #! (B9).
      libgpg-error = { build = args.build + "\nsed -i '1s|^#!/usr/xpg4/bin/sh$|#!/bin/sh|' $out/bin/gpgrt-config\n"
        + "head -1 $out/bin/gpgrt-config | grep -qx '#!/bin/sh' || { echo 'FATAL: gpgrt-config #! is not /bin/sh' >&2; exit 1; }\n"; };
      # git ships templates/hooks/fsmonitor-watchman.sample with a literal #!/usr/bin/perl (its Makefile rewrites only #!.../sh and @PERL_PATH@).
      # A sample hook, run only if a user enables it: /usr/bin/env perl (B9 allows env), so this NO_PERL git stays perl-free (nixpkgs: patchShebangs).
      git = { build = args.build + "\nf=$out/share/git-core/templates/hooks/fsmonitor-watchman.sample; chmod u+w $f\n"
        + "sed -i '1s|^#!/usr/bin/perl$|#!/usr/bin/env perl|' $f; head -1 $f | grep -qx '#!/usr/bin/env perl' || { echo 'FATAL: watchman sample #!' >&2; exit 1; }\n"; };
      # quilt runs awk at run time from --with-awk=${world}/usr/bin/nawk (x86: the whole userland); aarch64's world is gate libs only.
      quilt = { build = builtins.replaceStrings [ "${homePkgs.world}/usr/bin/nawk" ] [ "${a64.illumosTools}/bin/nawk" ] args.build; };
      # the aarch64 host's nix.conf has cores = 0 (all cores), so NIX_BUILD_CORES=0 and `gmake -j0` fails ("-j requires a positive integer"):
      # a fixed -j, as lp64Fix gives the other recipes (the job count does not reach the output). And mk-src-pkg deletes the .la FILES, which leaves libpng's lib/libpng.la -> libpng16.la link dangling (gate2 B6): drop it too.
      libpng = { build = let b = builtins.replaceStrings [ "-j\${NIX_BUILD_CORES:-8}" ] [ "-j24" ] args.build; in
        if b == args.build then throw "a64r libpng: -j anchor" else b + "\nrm -f \"$out/lib/libpng.la\"\n"; };
      # tzselect's #! is the Makefile's KSHELL (/bin/bash), which gate2 B9 rejects: /bin/sh, illumos' ksh93 (tzselect wants a POSIX
      # shell with ksh's select). NixOS patchShebangs it to the store bash instead; /bin/sh keeps tzdata reference-free.
      tzdata = { build = let b = builtins.replaceStrings [ "gmake -j8 CC=" ] [ "gmake -j8 KSHELL=/bin/sh CC=" ] args.build; in
        if b == args.build then throw "a64r tzdata: gmake anchor" else b + "\nhead -1 $out/bin/tzselect | grep -qx '#!/bin/sh' || { echo 'FATAL: tzselect #! is not /bin/sh' >&2; exit 1; }\n"; };
      # python3: imports during install and the in-build checks write timestamp-mode pyc (gate2 B10; --check differed on the aarch64 build host). Ship
      # none, as the served x86 python3 (0 pyc; wave6's 3.13.18 recipe also rm's them first), and write none while checking.
      # _sysconfigdata named $W (abs_builddir, RUNSHARED: 7 hits on the aarch64 build host): /no-such-path, as nixpkgs and wave6.
      # ac_cv_broken_nice=no: configure's AC_RUN probe calls nice(1) then nice(2) and says "broken" when both return the same, which
      # every build already at nice >= 18 gets (both hit the ceiling, 19). the aarch64 host builds niced 19: pyconfig.h and _sysconfigdata said
      # HAVE_BROKEN_NICE 1 there and undef on the a64rows host (nice 0), so the NarHash differed (a64rows2 nice.sh: niced 0..17, 1/3 .. 18/19;
      # 18 and 19: 19/19). illumos nice() returns the new priority: "no" is the answer for this libc, as at nice 0.
      python3 = { build = "export ac_cv_broken_nice=no\n" + (let a = ''      ln -sf python3 "$out/bin/python"''; b = builtins.replaceStrings [ a ]
          [ (''      find "$out" -type d -name __pycache__ -prune -exec rm -r {} +; export PYTHONDONTWRITEBYTECODE=1'' + "\n"
            # nixpkgs postInstall (and wave6's x86 3.13.18): the recorded build configuration must not name the build dir
            + ''      for f in "$out"/lib/python3.13/_sysconfigdata*.py "$out"/lib/python3.13/config-3.13*/Makefile; do chmod u+w "$f"; LC_ALL=C sed -i -e "s|$W|/no-such-path|g" "$f"; done''
            # check these two only: in the shipped (stripped) out they are the only files naming $W (measured, nav3ra6x); before
            # mk-src-pkg's strip, which runs after this, other files under lib/python3.13 still do (the first v4 build FAILed here).
            + "\n" + ''      ! grep -lF "$W" "$out"/lib/python3.13/_sysconfigdata*.py "$out"/lib/python3.13/config-3.13*/Makefile || { echo "FATAL: python3 sysconfig still names the build dir" >&2; exit 1; }'' + "\n" + a) ] args.build; in
        # no "ships pyc" check here: the shared recipe compiles checked-hash pyc (deterministic under --check) and checks them itself
        if b == args.build then throw "a64r python3: anchor" else b); };
      # meson's symbolextractor.py (shared-lib symbol lists, for relink avoidance) prepends the OI host's /usr/gnu/bin to PATH to find GNU
      # nm/readelf on SunOS (upstream text; gate2 B13). A solnix host has no /usr/gnu: drop the prefix, so it uses PATH as is (gnu_syms
      # falls back to dummy_syms when no GNU nm is found, which only costs relinks), as NixOS patches meson's host paths.
      # The shared recipe (gtk/tools.nix, graphics/tools.nix: 45e7fba7) now rewrites it in the source tree before the copy, so here
      # only the shipped file is checked (the old anchor for the unrewritten line FATALed at 1dc6881).
      meson = { build = let a = ''cp -r mesonbuild meson.py "$out/lib/meson/"''; b = builtins.replaceStrings [ a ] [ (a + "\n"
          + ''f="$out/lib/meson/mesonbuild/scripts/symbolextractor.py"; [ -f "$f" ] && ! grep -q /usr/gnu "$f" || { echo "FATAL: meson symbolextractor missing or names /usr/gnu" >&2; exit 1; }'') ] args.build; in
        if b == args.build then throw "a64r meson: anchor" else b; };
      # xkeyboard-config's rules/ needs python >= 3.11: x86 links the OI host's /usr/bin/python3.14; here the store python3 (3.13, b2)
      xkeyboard-config = { build = let a = "ln -sf /usr/bin/python3.14 "; b = builtins.replaceStrings [ a ] [ "ln -sf ${homePkgs.cliSet.python3}/bin/python3 " ] args.build; in
        if b == args.build then throw "a64r xkeyboard-config: anchor" else b; };
      # libxkbcommon's parser needs a yacc: x86 takes the OI host's /usr/bin/bison; here a64h's store bison (as tmux/gdbm/nix)
      libxkbcommon = { nativeTools = (args.nativeTools or [ ]) ++ [ final.bison ]; };
      # dbus's in-build check runs dbus-run-session, which execs `dbus-daemon` from PATH: on x86 that found the OI host's /usr/bin one
      # (the x86 builder PATH is the host's). On the store-only PATH there is none ("failed to execute ... dbus-daemon", the aarch64 host): name
      # the daemon just built, so the check tests this dbus and not the host's.
      dbus = { build = let a = ''"$out/bin/dbus-run-session" -- ''; b = builtins.replaceStrings [ a ] [ ''"$out/bin/dbus-run-session" --dbus-daemon="$out/bin/dbus-daemon" -- '' ] args.build; in
        if b == args.build then throw "a64r dbus: anchor" else b; };
      # openssh links base-src's own zlib + openssl (both ABIs, for x86's 32-bit PAM world): one of each per set on aarch64 (srcPkgs', served)
      # and `install -s` runs `strip` from PATH (x86: the world's illumos strip); the store-only PATH has none (the aarch64 host). --disable-strip, as
      # nixpkgs' openssh; mk-src-pkg's gstrip --strip-debug pass still runs.
      # and sshd links the proto's libpam + libcrypt (+ libcontract, PAM's NEEDs), which aarch64's gate-libs-home lacks (x86: the world):
      # a gate-libs set of those for openssh alone (as dbus' libbsm), so no other row moves.
      openssh = { deps = [ homePkgs.world sshWorld srcPkgs.zlib srcPkgs.openssl ]; build = let a = "--with-mantype=man --without-rpath";
          b = builtins.replaceStrings [ a ] [ (a + " --disable-strip") ] args.build; in if b == args.build then throw "a64r openssh: anchor" else b; };
      # neomutt's autosetup requires a `strip` on PATH (cc-check-tools ar ranlib strip) but never runs it (Makefile.autosetup has no
      # STRIP): the store `true`, so the check passes without a host tool.
      # Its hcache/hcachever.sh hashes struct text with `openssl md5 -r` (x86: the OI host's /usr/bin/openssl on PATH), else, on SunOS,
      # `digest -a md5` from PATH: neither is on the store PATH, so HCACHEVER came out "0x" (the aarch64 host). coreutils' md5sum (in the farm)
      # prints the same digest first, so the version constant is the same value.
      neomutt = { build = "export STRIP=true\n"
        + "grep -q 'prog=\"digest -a md5\"' hcache/hcachever.sh || { echo 'FATAL: neomutt md5prog anchor' >&2; exit 1; }\n"
        + "sed -i 's|if openssl=$(command -v openssl); then|if false; then|; s|prog=\"digest -a md5\"|prog=md5sum|' hcache/hcachever.sh\n" + args.build; };
        # smime_keys' #!/usr/bin/perl -w: cli/c-mail.nix rewrites it to /usr/bin/env perl + use warnings and checks that itself
      # lynx's `lynx -V` table (cfg_defs.h) is config.cache verbatim, so the absolute pkg-config and install paths configure cached (the
      # build-tools farm here) became runtime references of bin/lynx (measured: the farm in its closure). Bare names, as the recipe's
      # other ac_cv_path_* pins; the in-build check below fails a lynx that still names the farm.
      # The recipe's own `! strings ... | grep` seed-tools check cannot fail here: no strings(1) on the store PATH ("command not found",
      # the aarch64 host log), so the pipeline is always empty. grep -a on the binary instead, for the seed tools and the farm.
      lynx = { build = let a = ''! strings "$out/bin/lynx" | grep -qE "/nix/store/[a-z0-9]{32}-solnix-seed-build-tools" \''; b = builtins.replaceStrings [ a ]
          [ ''! grep -aqE "/nix/store/[a-z0-9]{32}-solnix-seed-build-tools" "$out/bin/lynx" \'' ] args.build; in
        # configure itself needs an absolute pkg-config ("expected a pathname"), so the cache entries are de-baked AFTER configure,
        # before make writes cfg_defs.h from config.cache (only the -V table reads them).
        if b == args.build then throw "a64r lynx: strings anchor" else
          let c = ''gmake -j8; gmake install sysconfdir="$out/etc"''; d = builtins.replaceStrings [ c ] [ (''sed -i "s@$(echo $PATH | tr ':' '\n' | grep -- -solnix-a64-build-tools/bin | head -1)/@@g" config.cache''
            + "\n" + ''! grep -q -- -solnix-a64-build-tools config.cache || { echo "FATAL: lynx config.cache names the farm" >&2; exit 1; }'' + "\n" + c) ] b; in
          if d == b then throw "a64r lynx: gmake anchor" else d
        + "\n! grep -aq -- '-solnix-a64-build-tools' \"$out/bin/lynx\" || { echo 'FATAL: lynx names the build-tools farm' >&2; exit 1; }\n"; };
      # screen links the proto's libcrypt + libutempter (x86: the world), which gate-libs-home lacks: its own gate-libs set, as openssh.
      screen = { deps = args.deps ++ [ screenWorld ]; };
      # base-src's libxml2 links base-src's own zlib, built for both ABIs (x86 SMF is 32-bit): on aarch64 one zlib per set (srcPkgs',
      # the served one) and LP64 only, as the set's other libraries.
      libxml2 = { deps = [ srcPkgs.zlib ]; abis = [ "64" ]; };
      # texinfo: the served x86 texinfo has no perl XS (0 .so; its configure found it unbuildable there). On aarch64 configure builds XS
      # with perl's ccflags, which miss the arm64-gate flags (TLSDESC relocs, the aarch64 host), and with no store RUNPATH (the closure gate saw
      # /lib/libc.so.1). --disable-perl-xs: the pure-perl texi2any, as x86 ships.
      texinfo = { build = let b = builtins.replaceStrings [ "./configure --prefix=\"$out\" --disable-nls" ]   # perPkg sees the recipe text (pre-lp64Fix)
          [ "./configure --prefix=\"$out\" --disable-nls --disable-perl-xs" ] args.build; in
        if b == args.build then throw "a64r texinfo: configure anchor" else b; };
      # lsof's dproc.c defines ARCH64B (the isalist word of a 64-bit kernel) for sparc and x86 only: aarch64's isalist says aarch64.
      # and it links the proto's libctf -> libdwarf, which NEEDs libz (x86: the world has it): zlib as a dep (link path + RUNPATH).
      lsof = { deps = args.deps ++ [ srcPkgs.zlib lsofWorld ]; build = "sed -i 's|^#    if defined(__i386) \\|\\| defined(__amd64)$|#    if defined(__aarch64__)\\n#        define ARCH64B \"aarch64\"\\n#    elif defined(__i386) \\|\\| defined(__amd64)|' lib/dialects/sun/dproc.c\n"
        + "grep -q 'define ARCH64B \"aarch64\"' lib/dialects/sun/dproc.c || { echo 'FATAL: lsof ARCH64B anchor' >&2; exit 1; }\n" + args.build; };
      # libgit2: cmake found the host's /usr/lib/libz.so + /usr/include ("Found ZLIB: /usr/lib/libz.so", gate L5; also /usr/lib/libpcre.so,
      # unused: REGEX_BACKEND=builtin). mk-src-pkg's env CMAKE_PREFIX_PATH is ';'-joined, which cmake splits on ':' on Unix, so it names
      # no dir and the default /usr prefix wins (measured on the aarch64 build host, cmake 4.1.2). Name the store zlib, as the recipe names openssl, and
      # ignore the host prefixes (/ too: else /lib/libz.so); the cache check fails a build that still found a host library.
      libgit2 = { build = let a = "-DUSE_BUNDLED_ZLIB=OFF "; b = builtins.replaceStrings [ a ] [ (a + "-DZLIB_INCLUDE_DIR:PATH=${srcPkgs.zlib}/include "
          + "-DZLIB_LIBRARY:FILEPATH=${srcPkgs.zlib}/lib/libz.so -DCMAKE_IGNORE_PREFIX_PATH='/;/usr;/usr/local;/opt' ") ] args.build; in
        if b == args.build then throw "a64s libgit2: zlib anchor" else b
          + "\ngrep -qx 'ZLIB_LIBRARY:FILEPATH=${srcPkgs.zlib}/lib/libz.so' CMakeCache.txt || { echo 'FATAL: libgit2 zlib is not the store zlib' >&2; exit 1; }\n"
          + "! grep -E '^[A-Za-z0-9_]+:(FILEPATH|PATH)=/(usr|lib|opt)/' CMakeCache.txt | grep -v '^CMAKE_INSTALL_' || { echo 'FATAL: libgit2 cmake found a host path' >&2; exit 1; }\n"; };   # CMAKE_INSTALL_OLDINCLUDEDIR=/usr/include is GNUInstallDirs' default, not a find
      # bdwgc: gcconfig.h has no illumos aarch64 (NOSYS): ./bdwgc-aarch64-illumos.patch (its header has the why and the measurement).
      # A GC that builds but loses roots is worse than none, so its own suite runs here, before install (nixpkgs' checkPhase:
      # doCheck = true): gctest, staticrootstest, threadleaktest and the rest, all 16 must PASS (also under --check).
      bdwgc = { build = let a = "gmake -j8; gmake install"; b = builtins.replaceStrings [ a ] [ ("gmake -j8\n"
          + "gmake -j8 check >&2 || { cat test-suite.log >&2; echo 'FATAL: bdwgc gmake check failed' >&2; exit 1; }\n"
          + "grep -Eq '^# PASS: +16$' test-suite.log && grep -Eq '^# (FAIL|ERROR|XPASS): +0$' test-suite.log && [ \"$(grep -Ec '^# (FAIL|ERROR|XPASS): +0$' test-suite.log)\" = 3 ] "
          + "|| { cat test-suite.log >&2; echo 'FATAL: bdwgc test count is not 16 PASS / 0 FAIL' >&2; exit 1; }\ngmake install") ] args.build; in
        if b == args.build then throw "a64s bdwgc: gmake anchor" else "patch -p1 < ${./bdwgc-aarch64-illumos.patch} >&2\n" + b; };
      # nspr: _solaris.h/_solaris.cfg have no aarch64 arm (./nspr-aarch64-illumos.patch), and _pth.h's fixed SOLARIS thread priority
      # range makes PR_CreateThread(PR_PRIORITY_HIGH) fail on illumos libc (../patches/nspr/0001-illumos-thread-priority-range.patch: arch-
      # independent; x86 takes it in wave6). LP64 only, and no --enable-64bit (it adds -m64, which the aarch64 gcc rejects). NSPR's own suite (pr/tests
      # runtests.sh, 101 programs; nixpkgs runs none) must pass: without the priority patch its `switch` test hangs (measured on the aarch64 build host).
      nspr = { abis = [ "64" ]; build = let a = "cd nspr\n"; b = builtins.replaceStrings [ "E=\"\"; [ \"$ABI\" = 64 ] && E=--enable-64bit\n" ] [ "E=\"\"\n" ] args.build; in
        if b == args.build then throw "a64s nspr: --enable-64bit anchor" else
          let c = builtins.replaceStrings [ a ] [ ("patch -p1 < ${./nspr-aarch64-illumos.patch} >&2\npatch -p1 < ${../patches/nspr/0001-illumos-thread-priority-range.patch} >&2\n" + a) ] b; in
          if c == b then throw "a64s nspr: cd anchor" else c + "\nr=0; ( cd pr/tests && gmake -j16 >&2 && TEST_TIMEOUT=300 sh ./runtests.sh ../../dist > $W/nspr-tests.out 2>&1 ) || r=$?\n"
            + "cat $W/nspr-tests.out >&2; n=$(grep -c 'Passed$' $W/nspr-tests.out || true); f=$(grep -c 'FAILED$' $W/nspr-tests.out || true)\n"
            + "[ $r = 0 ] && [ $f = 0 ] && [ $n -ge 100 ] || { echo \"FATAL: nspr tests rc=$r passed=$n failed=$f\" >&2; exit 1; }\n"; };
      # nss: coreconf/SunOS5.mk knows sparc and i86pc only (./nss-aarch64-illumos.patch: armv8 -> CPU_ARCH aarch64, no -m64); LP64
      # only; the set's zlib and an aarch64 libc-extra (base-src's is an x86 drv: lib + lib/amd64). freebl's own known-answer tests
      # (bltest -T over every line of tests/cipher/cipher.txt) and a certutil self-signed -V run in the build, as nixpkgs' nss
      # runs its test suite.
      nss = { abis = [ "64" ]; deps = map (d: if (d.name or "") == "illumos-libc-extra" then nssLibcExtra else if (d.pname or "") == "zlib" then srcPkgs.zlib else d) args.deps; build = let a = "sed -i \"s,^RPATH = -R '\\$\\$ORIGIN'$,RPATH =,\" nss/coreconf/SunOS5.mk\n";
          b0 = builtins.replaceStrings [ a ] [ ("patch -p1 < ${./nss-aarch64-illumos.patch} >&2\n" + a) ] args.build;
          # ZLIB_LIBS names base-src's own zlib (x86's, both ABIs): the set's one zlib instead (srcPkgs', served), as libxml2/openssh take
          # it by deps. The old path is dropped from the string context too (replaceStrings keeps it), so it is no input of nss.
          z = builtins.match ".*ZLIB_LIBS=\"-L(/nix/store/[a-z0-9]{32}-zlib-[^/]*)/.*" b0; old = builtins.head z;
          oldDrv = builtins.filter (k: builtins.match ".*-zlib-.*[.]drv" k != null && k != srcPkgs.zlib.drvPath) (builtins.attrNames (builtins.getContext b0));
          b = if z == null || builtins.length oldDrv != 1 then throw "a64s nss: ZLIB_LIBS anchor" else
            builtins.appendContext (builtins.replaceStrings [ old ] [ "${srcPkgs.zlib}" ] (builtins.unsafeDiscardStringContext b0))
              (builtins.removeAttrs (builtins.getContext b0) oldDrv // builtins.getContext "${srcPkgs.zlib}"); in
        if b0 == args.build then throw "a64s nss: RPATH anchor" else b + "\n" + ''
          export LD_LIBRARY_PATH=$PWD/$O/lib; T=$PWD/nss/cmd/bltest; p=0; f=0
          while read -r e m _; do case "$e" in ""|\#*) continue;; esac; m=$(echo $m | sed 's/_-/ -/g'); r=0
            "$O/bin/bltest" -T -m $m -d $T > $W/bltest.out 2>&1 || r=$?
            if [ "$r" = "$e" ]; then p=$((p+1)); else f=$((f+1)); echo "FAIL bltest -T -m $m: rc=$r want $e" >&2; tail -3 $W/bltest.out >&2; fi
          done < nss/tests/cipher/cipher.txt
          echo "bltest: $p PASS, $f FAIL" >&2; [ $f = 0 ] && [ $p -ge 50 ] || { echo "FATAL: nss bltest $p PASS $f FAIL" >&2; exit 1; }
          D=$W/certdb; mkdir -p $D; echo a64s > $W/pw; head -c 64 /dev/urandom > $W/noise
          "$out/bin/certutil" -N -d $D -f $W/pw && "$out/bin/certutil" -S -d $D -f $W/pw -z $W/noise -n a64s -s CN=a64s -x -t CT,, -v 1 >&2 \
            && "$out/bin/certutil" -V -d $D -n a64s -u V -f $W/pw > $W/cv.out 2>&1 || { cat $W/cv.out >&2; echo "FATAL: nss certutil" >&2; exit 1; }
          grep -q 'certificate is valid' $W/cv.out || { cat $W/cv.out >&2; echo "FATAL: nss certutil -V" >&2; exit 1; }
          unset LD_LIBRARY_PATH
        ''; };
      # gmp: the x86 text pins --build=x86_64-pc-solaris2.11 after lp64Fix's aarch64 --build (the last one wins): drop it.
      gmp6 = { build = let b = builtins.replaceStrings [ "--build=x86_64-pc-solaris2.11 " ] [ "" ] args.build; in
        if b == args.build then throw "a64r gmp6: --build anchor" else b; };
      # builtins/psize.sh times a pipe fill ('psize.aux | sleep 3') and falls back to 512 when that comes back empty: on the aarch64 build host 2 of 3
      # builds got 512, one 16384 (--check differs in bin/bash). Pin the fallback, which the served stage0 bash ships (safe for here-docs).
      bash = { build = "printf '#!/bin/sh\\necho \"#define PIPESIZE 512\"\\n' > builtins/psize.sh\n" + args.build; };
      # a64w (cli/c-qnew6.nix): its bison and autoconf-archive are cli/c-base.nix's, unrowed copies here; the set's (./a64h-pkgs.nix, rowed), as tmux/nix
      # and its CMakeLists.txt adds -m64 to CMAKE_C_FLAGS/CMAKE_LINKER_FLAGS for gcc on SunOS (x86/SPARC Solaris): the aarch64 gcc rejects
      # it, so every cmake probe failed (FindThreads first: "Could NOT find Threads"; the same probe without -m64 passes on the aarch64 build host)
      cyclonedds = { nativeTools = map a64Tool args.nativeTools; build = ''
        [ "$(grep -cx 'elseif(CMAKE_SYSTEM_NAME STREQUAL "SunOS")' CMakeLists.txt)" = 1 ] || { echo "FATAL: a64w cyclonedds SunOS -m64 anchor" >&2; exit 1; }
        sed -i 's/^elseif(CMAKE_SYSTEM_NAME STREQUAL "SunOS")$/elseif(FALSE)/' CMakeLists.txt
      '' + args.build; };
      libkate = { nativeTools = map a64Tool args.nativeTools; };
      libdatrie = { nativeTools = map a64Tool args.nativeTools; };
      # glib's meson looks up a test wrapper script and resolves its #!/bin/bash, a host program (gate L5), though the tests are off.
      # x86's patchShebangs settles such lines; the aarch64 path does not run it.  Both glib builds (./a64r-pkgs.nix) come through here.
      glib = { build = ''
        f=.gitlab-ci/thorough-test-wrapper.sh; head -1 $f | grep -qx '#!/bin/bash' || { echo "FATAL: glib test wrapper #!" >&2; exit 1; }
        sed -i '1s|.*|#!${a64.shell}|' $f
      '' + args.build; };
      # cmake's lib''${LIB_SUFFIX}: lp64Fix turns lib/amd64 into lib, not this suffix, so the library went to lib/amd64 and the check's -L missed it
      libuecc = { build = rep1 "libuecc" "-DLIB_SUFFIX=/amd64" "-DLIB_SUFFIX=" args.build; };
      # libtomcrypt 1.18.2's tomcrypt_cfg.h detects x86/PPC/SPARC/S390 but not aarch64, and its endianness fallback reads
      # `_BYTE_ORDER == _LITTLE_ENDIAN`, which does not parse on illumos (<sys/isa_defs.h>: `#define _LITTLE_ENDIAN`, empty): "#error Cannot
      # detect endianness", in the build and in every consumer of the installed header (the recipe's own check program, the aarch64 host). An aarch64
      # block before the fallback, as the amd64 one (no LTC_FAST: the header's note, unaligned access is the x86 assumption).
      libtomcrypt = { build = ''
        f=src/headers/tomcrypt_cfg.h; [ "$(grep -cx '/\* endianness fallback \*/' $f)" = 1 ] || { echo "FATAL: a64w libtomcrypt anchor" >&2; exit 1; }
        sed -i 's|^/\* endianness fallback \*/$|/* detect aarch64 (solnix) */\n#if defined(__aarch64__) \&\& !defined(__AARCH64EB__)\n   #define ENDIAN_LITTLE\n   #define ENDIAN_64BITWORD\n#endif\n\n&|' $f
        [ "$(grep -c '^#if defined(__aarch64__) && !defined(__AARCH64EB__)$' $f)" = 1 ] || { echo "FATAL: a64w libtomcrypt edit" >&2; exit 1; }
      '' + args.build; };
      # pkgdiff ships #!/usr/bin/perl (bin/.pkgdiff-wrapped) and #!/bin/bash (two Tools/*.sh), gate B9: x86 store-only rewrites them with
      # ../patch-shebangs.sh (NixOS patchShebangs), which the aarch64 path does not run; the same two rewrites here, to its deps' perl and bash
      pkgdiff = { build = args.build + ''
        for f in $(grep -rlE '^#! */(usr/bin/perl|bin/bash)' "$out"); do [ -x "$f" ] || continue; chmod u+w "$f"
          sed -i -e '1s|^#! */usr/bin/perl|#!${homePkgs.cliSet.perl}/bin/perl|' -e '1s|^#! */bin/bash|#!${srcPkgs.bash}/bin/bash|' "$f"; done
        ! grep -rlE '^#! */(usr/bin/perl|bin/bash)' "$out" | while read -r f; do [ -x "$f" ] && echo "$f"; done | grep -q . || { echo "FATAL: a64w pkgdiff host #!" >&2; exit 1; }
      ''; };
      # libiff's IFF_Byte is a plain char (ifftypes.h), unsigned on aarch64: byterun.c's `(int)(IFF_Byte)b` is never negative there, so
      # ILBM_unpackByteRun misreads every run (byterun-simple{,-padded}.sh FAIL, the aarch64 host). -fsigned-char: the meaning x86 and the source assume.
      libilbm = { build = rep1 "libilbm" ''./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static''
        ''./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static CFLAGS="-O2 -fsigned-char"'' args.build; };
      # wdiff's test suite runs `which` (x86: the world's); cli/c-recipes3.nix's store which (its own aarch64 job), as nixpkgs' nativeCheckInputs
      wdiff = { nativeTools = [ homePkgs.cliSet.which ] ++ args.nativeTools; };
      ecdsautils = { build = rep1 "ecdsautils" "-DLIB_SUFFIX=/amd64" "-DLIB_SUFFIX=" args.build; };
      # a64x: quut.com answers `Content-Encoding: identity`, which the builders' nix 2.24 builtin:fetchurl rejects ("No such filter
      # 'identity'", the aarch64 host). Fedora's lookaside copy, the same sha256: the same fixed-output path (name = the URL's base name).
      gsm = { src = args.src // { url = "https://src.fedoraproject.org/repo/pkgs/gsm/gsm-1.0.24.tar.gz/sha512/d9563a81f0911ac01c7dd2b9c33a18f57c2978d0f446f942d89718286c552fce353c2a2b38e5587d9c51d01c08f4f53fd4c2f8ebff99597dd8488a7c2c5c064f/gsm-1.0.24.tar.gz"; }; };
      game-music-emu = cmakePP;
      # opencl-headers' CMakeLists.txt runs find_package(Python3) (its tests' generator, BUILD_TESTING=OFF here), which found the stage0
      # devroot's /bin/python3.13 (gate L5, the aarch64 host; x86's host has none). Off: the headers do not need it.
      opencl-headers = { build = rep1 "opencl-headers" "-DBUILD_TESTING=OFF" "-DBUILD_TESTING=OFF -DCMAKE_DISABLE_FIND_PACKAGE_Python3=ON" args.build; };
      # a64x: git.openldap.org answered HTTP 429 to every builder fetch (the aarch64 host and a second host, 11-14). Gentoo's distfiles copy has the
      # same sha256 and base name: the same fixed-output path.
      lmdb = { src = args.src // { url = "https://distfiles.gentoo.org/distfiles/f2/openldap-LMDB_0.9.36.tar.gz"; }; };
      # a64x: libvpx's configure has no arm64-solaris target; x86_64-solaris-gcc adds -m64 and x86 asm (configure: "Unable to invoke
      # compiler", the aarch64 host). generic-gnu: the plain C build, as nixpkgs picks for targets libvpx does not know.
      libvpx = { build = rep1 "libvpx" "--target=x86_64-solaris-gcc" "--target=generic-gnu" args.build; };
      # a64x: gsl's -mno-fma is an x86 flag (aarch64 gcc rejects it); nixpkgs sets it on x86_64 only, so none here. configure picks
      # fp-solaris.c for *-solaris*, whose <ieeefp.h> FP_X_* trap macros illumos has on x86/sparc only: the generic interface (fp.c's
      # fallback), as on a host gsl does not know (gsl_ieee_set_mode reports unsupported; GSL_IEEE_MODE unset is the default).
      gsl = { build = rep1 "gsl" "CFLAGS=\"-O2 -g -mno-fma\"" "CFLAGS=\"-O2 -g\" ac_cv_c_ieee_interface=unknown" args.build; };
      # a64x: libhwy's in-build check asks for SSE2, x86's baseline target. aarch64's is NEON_WITHOUT_AES (NEON proper needs AES
      # detected): either NEON target (the aarch64 host: "ok 1 0" for SSE2 and for NEON alone).
      libhwy = { build = rep1 "libhwy" "(hwy::SupportedTargets() & HWY_SSE2) != 0" "(hwy::SupportedTargets() & (HWY_NEON | HWY_NEON_WITHOUT_AES)) != 0" args.build; };
      # a64x: libssh's cmake runs find_package(Python) for the optional abimap symbol-map tool (not installed, so unused): it found the
      # stage0 devroot's /bin/python3.13 (gate L5, the a64x host), as opencl-headers. Off; plus cmakePP's export (store deps).
      libssh = { build = "export CMAKE_PREFIX_PATH=\"\${CMAKE_PREFIX_PATH//;/:}\"\n" + rep1 "libssh" "-DUNIT_TESTING=OFF" "-DUNIT_TESTING=OFF -DCMAKE_DISABLE_FIND_PACKAGE_Python=ON" args.build; };
      # a64x: libz's hand-written configure finds its archiver with `which`, which the store-only PATH lacks ("no library archiver",
      # the a64x host): the store which, as wdiff.
      libz = { nativeTools = [ homePkgs.cliSet.which ] ++ args.nativeTools; };
      # a64x: rhash's hand-written configure rejects the autoconf --build lp64Fix adds to every `./configure --prefix=` ("unknown
      # option", the a64x host): --libdir first escapes that rewrite; it detects the host by uname, as on x86.
      rhash = { build = rep1 "rhash" "./configure --prefix=\"$out\" --libdir=\"$out/lib/amd64\" --mandir" "./configure --libdir=\"$out/lib/amd64\" --prefix=\"$out\" --mandir" args.build; };
      # a64x: discount's SONAME check runs a bare elfdump, which the store-only PATH lacks: /usr/bin/elfdump, as the other checks here.
      discount = { build = rep1 "discount" "( elfdump -d \"$out/lib/amd64/libmarkdown.so" "( /usr/bin/elfdump -d \"$out/lib/amd64/libmarkdown.so" args.build; };
      # a64x: libopus' run-time CPU detection has no illumos aarch64 method (armcpu.c #error, the a64x host); NEON is the aarch64
      # baseline, so the intrinsics build without it (nixpkgs: intrinsics on aarch64; rtcd only picks among them).
      libopus = { build = rep1 "libopus" "-Drtcd=enabled" "-Drtcd=disabled" args.build; };
      # a64x: tk's libtk8.6.so and wish NEED libz (via freetype's link line); x86's world provides it, aarch64's has none, so it bound
      # the host /lib/libz.so.1 (closure gate, the a64x host): the set's zlib as a dep (link path + RUNPATH), as lsof.
      tk = { deps = args.deps ++ [ srcPkgs.zlib ]; };
      fastfetch = cmakePP // { deps = args.deps ++ [ fastfetchWorld srcPkgs.zlib ]; };
      iperf3 = { deps = args.deps ++ [ iperfWorld ]; };
      # a64w11: optipng's hand-written configure rejects the autoconf --build lp64Fix adds to "./configure --prefix=": an option
      # first escapes that rewrite, as rhash.
      optipng = { build = rep1 "optipng" "./configure --prefix=\"$out\" --with-system-zlib" "./configure --with-system-zlib --prefix=\"$out\"" args.build; };
      redir = { deps = args.deps ++ [ redirWorld ]; };   # a64w11: the host libwrap (closure gate)
      # arch1: vim's sample csh scripts (tools/vim132) get their #! from the world's csh on x86; aarch64 has no world csh, so the
      # #!/bin/csh stayed (publish-gate B9, the aarch64 host): non-executable data, as the recipe treats the other missing shells.
      vim = { build = rep1 "vim" "\"#!/bin/dash\"*|" "\"#!/bin/csh\"*|\"#!/bin/dash\"*|" args.build; };
      # arch2: the recipe checks SYS_BASHRC with strings(1), which the store-only PATH lacks ("strings: command not found", the aarch64
      # host): the same line match on the binary's NUL-split strings, with coreutils' tr.
      bashNonInteractive = { build = rep1 "bashNonInteractive" ''strings -a "$out/bin/bash" | grep -qx /etc/bashrc''
        ''tr '\000' '\n' < "$out/bin/bash" | grep -qx /etc/bashrc'' args.build; };
      # arch2: solx_devfs.c picks the PCI tool's byte order for __sparc and __x86 only (#error otherwise): aarch64 illumos is little-
      # endian, as x86. Its pci.ids is the x86 world's; aarch64 has no world, so the proto's own copy, in a slice of its own.
      # It links libdevinfo (-> libnvpair, libsec, libgen, ...), which the aarch64 world lacks (closure gate): its own gate-lib set.
      libpciaccess = { deps = args.deps ++ [ pciIds pciWorld ]; build = ''
        f=src/solx_devfs.c; [ "$(grep -cx '#elif defined(__x86)' $f)" = 1 ] || { echo "FATAL: arch2 libpciaccess endian anchor" >&2; exit 1; }
        sed -i 's/^#elif defined(__x86)$/#elif defined(__x86) || defined(__aarch64__)/' $f
      '' + rep1 "libpciaccess" "-Dpci-ids=${homePkgs.world}/usr/share/hwdata" "-Dpci-ids=${pciIds}/usr/share/hwdata" args.build; };
      # arch2: meson 1.10 names illumos aarch64's cpu family "arm" (the aarch64 host: "Host machine cpu family: arm"; a native file
      # does not override it), so dav1d assembled its 32-bit src/arm sources (gas: unknown pseudo-op .syntax). Its two meson.build files
      # ask cpu_family() 42 + 9 times: each answers aarch64, so the NEON asm builds; config.h must then say ARCH_AARCH64.
      dav1d = { build = ''
        [ "$(grep -c 'host_machine.cpu_family()' meson.build) $(grep -c 'host_machine.cpu_family()' src/meson.build)" = "42 9" ] \
          || { echo "FATAL: arch2 dav1d cpu_family anchor" >&2; exit 1; }
        sed -i "s/host_machine\.cpu_family()/'aarch64'/g" meson.build src/meson.build
      '' + args.build + "\ngrep -qx '#define ARCH_AARCH64 1' _b/config.h || { echo 'FATAL: arch2 dav1d is not an aarch64 build' >&2; exit 1; }\n"; };
      # arch3: ruby's crypt extension and erb/escape link the proto's libcrypt (x86: the world), which gate-libs-home lacks (closure
      # gate): its own gate-lib set, as screen. Its configure.ac (AC_PATH_TOOL LD, solaris*) searches /usr/ccs/bin ahead of PATH,
      # so it found the host's ld (publish-gate L1, the aarch64 host): its cache variable names the store PATH's ld instead.
      ruby = { deps = args.deps ++ [ rubyWorld ]; build = "export ac_cv_path_LD=ld\n" + args.build; };
      # arch3: svt-av1's x86 check asks for nasm objects; on aarch64 its SIMD is the NEON C sources (Source/Lib/ASM_NEON), so the same
      # check asks for those instead.
      svt-av1 = { build = rep1 "svt-av1" "find _b -name '*.asm.o'" "find _b -name '*_neon.c.o'" args.build; };
      # a64w11: doxygen's Release build sets CMAKE_INTERPROCEDURAL_OPTIMIZATION (gcc -flto -ffat-lto-objects); the aarch64 gcc has no
      # LTO linker plugin for illumos ld ("supported only with linker plugin", the aarch64 host): no IPO. Plus cmakePP's export.
      doxygen = { build = "export CMAKE_PREFIX_PATH=\"\${CMAKE_PREFIX_PATH//;/:}\"\n" + ''
        [ "$(grep -c '^    set(CMAKE_INTERPROCEDURAL_OPTIMIZATION TRUE)$' CMakeLists.txt)" = 1 ] || { echo "FATAL: a64w11 doxygen IPO anchor" >&2; exit 1; }
        sed -i 's/^    set(CMAKE_INTERPROCEDURAL_OPTIMIZATION TRUE)$/    set(CMAKE_INTERPROCEDURAL_OPTIMIZATION FALSE)/' CMakeLists.txt
      '' + args.build; };
      # a64w11: pfetch's check names the OS it runs on; the aarch64 build host carries the stage0 dev root, whose /etc/release
      # says OmniOS. That is the host, not the package: OmniOS joins the accepted names.
      pfetch = { build = rep1 "pfetch" "SunOS|illumos|OpenIndiana|solnix" "SunOS|illumos|OpenIndiana|OmniOS|solnix" args.build; };
      # a64w11: conduit's cmake finds the dev root's /bin/git for its version stamp (gate L5, the aarch64 host): off, as c-recipes4's
      # cmake recipes do.
      conduit = { build = rep1 "conduit" "-DENABLE_TESTS=OFF" "-DENABLE_TESTS=OFF -DCMAKE_DISABLE_FIND_PACKAGE_Git=TRUE" args.build; };
      # a64w11: flamegraph's .awk tools say #!/usr/bin/awk -f; x86's patchShebangs finds the world's awk on PATH, the aarch64 path runs
      # none (gate B9, as pkgdiff): the .pl to the deps' perl, the .awk to the store illumos tools' awk.
      # cfitsio (+ cmakePP), heatshrink: CMakeLists.txt's find_library(m) takes the gcc sysroot's libm (the aarch64 gate proto, $gate/usr/lib/libm.so),
      # and the exported <p>Targets.cmake then names the proto, so the served outs referenced it (a64x 4plaq66w; arch5). libm is the libc
      # slice's: the bare name -lm, as x86's world libm. Typed STRING: an untyped -DM_LIB=m on a find_library (FILEPATH) cache entry
      # becomes <srcdir>/m. mk-src-pkg's guard fails a build whose out names the gate proto in any file.
      cfitsio = { build = rep1 "cfitsio" "-DUSE_BZIP2=ON" "-DUSE_BZIP2=ON -DM_LIB:STRING=m" cmakePP.build; };
      heatshrink = { build = rep1 "heatshrink" "-DCMAKE_SKIP_RPATH=ON" "-DCMAKE_SKIP_RPATH=ON -DMATH_LIBRARY:STRING=m" args.build; };
      flamegraph = { build = args.build + ''
        for f in "$out"/bin/*.pl "$out"/bin/*.awk; do chmod u+w "$f"
          sed -i -e '1s|^#! */usr/bin/perl|#!${homePkgs.cliSet.perl}/bin/perl|' -e '1s|^#! */usr/bin/awk|#!${a64.illumosTools}/bin/awk|' "$f"; done
        ! grep -lE '^#! */usr/bin/(perl|awk)' "$out"/bin/* | grep -q . || { echo "FATAL: a64w11 flamegraph host #!" >&2; exit 1; }
      ''; };
    } // builtins.listToAttrs (map (n: { name = n; value = cmakePP; })   # a64x: the new cmake attrs with store deps (cmakePP below)
      [ "aws-c-compression" "aws-c-sdkutils" "aws-checksums" "gflags" "libzip" "plutosvg" "taglib" "uriparser"
        "aws-c-cal" "uvwasi" "rtrlib" "lunasvg" "primecount" "capnproto" "msgpack-cxx"
        "miniupnpc" "protobuf" "srt" "hdrhistogram_c" "woff2" "libebml" "libwebp" "libtiff" ])
    ).${args.pname} or { };
      # a64x: the a64h path exports CMAKE_PREFIX_PATH ';'-joined, which cmake splits on ':' on Unix, so find_package sees no store dep
      # (game-music-emu: "ZLib library not found", the aarch64 host). x86's cmakeX joins with ':'; per recipe here, so no served aarch64 drv moves.
      cmakePP = { build = "export CMAKE_PREFIX_PATH=\"\${CMAKE_PREFIX_PATH//;/:}\"\n" + args.build; };
      a64Tool = t: if (t.pname or "") == "bison" then final.bison else if (t.pname or "") == "autoconf-archive" then final.autoconf-archive else t;
      rep1 = what: a: b: s: let r = builtins.replaceStrings [ a ] [ b ] s; in if r == s then throw "a64w ${what}: anchor not found: ${a}" else r;
      # a64t: the security/version bumps (./bumps.nix), on top of the fixes above (they see the recipe as fixed here)
      v = (import ./bumps.nix { tcl = homePkgs.cliSet.tcl; } (args // p)).${args.pname} or { };
    in p // v;
  };
  final = import ./a64h-pkgs.nix { inherit (srcPkgs) mkSrcPkg; };
  sshWorld = srcPkgs.mkGateLibs "illumos-gate-libs-ssh" "libpam.so.1 libcrypt.so.1 libcontract.so.1";   # openssh's gate libs (perPkg)
  # nss links -lthread -lkstat -lposix4 (coreconf OS_LIBS): base-src's libcExtra (x86, lib + lib/amd64) for aarch64, LP64 lib/ only.
  # libthread is a filter on libc and libposix4 is librt (the libc slice has it): one copy of each per process, as on x86.
  nssLibcExtra = derivation (a64.plain {
    name = "illumos-libc-extra"; inherit system; gate = gate'; libc = libc;
    builder = "/usr/bin/bash";
    args = [ "-c" ''
      set -eu; export PATH=/usr/gnu/bin:/usr/bin
      mkdir -p $out/lib
      for l in libthread.so.1 libkstat.so.1; do cp $gate/lib/$l $out/lib/; done
      ln -s libthread.so.1 $out/lib/libthread.so; ln -s libkstat.so.1 $out/lib/libkstat.so
      ln -s $libc/lib/librt.so.1 $out/lib/libposix4.so
      for f in $out/lib/*.so.1; do [ -L "$f" ] && continue; chmod u+w "$f"; /usr/bin/elfedit -e "dyn:runpath $libc/lib" "$f"; done
    '' ];
  });
  screenWorld = srcPkgs.mkGateLibs "illumos-gate-libs-screen" "libcrypt.so.1 libutempter.so.1";   # screen's (perPkg)
  # a64w11: fastfetch's SunOS link line (-lsocket -lkstat -lproc -ldevinfo) and iperf3's libsctp: gate libs the aarch64 world
  # lacks, so both bound the host's (closure gate, the aarch64 host). Their own sets, as screen's; perPkg passes each to its recipe.
  fastfetchWorld = srcPkgs.mkGateLibs "illumos-gate-libs-fastfetch" "libsocket.so.1 libkstat.so.1 libproc.so.1 libdevinfo.so.1";
  iperfWorld = srcPkgs.mkGateLibs "illumos-gate-libs-iperf3" "libsctp.so.1 libsocket.so.1 libnsl.so.1";
  redirWorld = srcPkgs.mkGateLibs "illumos-gate-libs-redir" "libwrap.so.1 libsocket.so.1 libnsl.so.1";
  # arch1: lsof's libkvm and libctf (-> libdwarf, libavl), which the aarch64 world lacks, so it bound the host's (closure gate).
  lsofWorld = srcPkgs.mkGateLibs "illumos-gate-libs-lsof" "libkvm.so.1 libctf.so.1";
  rubyWorld = srcPkgs.mkGateLibs "illumos-gate-libs-ruby" "libcrypt.so.1";   # arch3: ruby's (perPkg)
  pciWorld = srcPkgs.mkGateLibs "illumos-gate-libs-pciaccess" "libdevinfo.so.1";   # arch2: libpciaccess' (perPkg)
  # arch2: the proto's PCI ID database (x86 libpciaccess reads the world's), for libpciaccess' -Dpci-ids (perPkg)
  pciIds = derivation (a64.plain { name = "illumos-gate-hwdata"; inherit system; gate = gate'; builder = "/usr/bin/bash";
    args = [ "-c" "set -eu; mkdir -p $out/usr/share/hwdata; cp $gate/usr/share/hwdata/pci.ids $out/usr/share/hwdata/" ]; });
  # one ncurses/readline/libiconv/less/sqlite per set, as NixOS has (the seed keeps its served duplicates): base-src's and cli's
  # copies are srcPkgs', and nixChain links the set's sqlite 3.50.4 (homePkgs.sqlite) instead of its own 3.46.1.
  shared = if stage == "seed" then { } else { inherit (srcPkgs) ncurses readline libiconv less; };
  srcPkgs = import ./src.nix { gate = gate'; libcSlice = libc; inherit gcc system a64;
    sharedChain = if stage == "seed" then { } else { inherit (homePkgs) sqlite; }; };

  # what a home needs (lib/home-manager-pkgs.nix + the headless C tier), from the x86 recipes (./home.nix).
  homePkgs = import ./home.nix { gate = gate'; libcSlice = libc; inherit gcc srcPkgs system shared; };

  systemPath = derivation {
    name = "system-path";
    inherit system;
    builder = "/usr/bin/bash";
    PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin";
    paths = [ sys rtld libc ld ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      for p in $paths; do
        (cd "$p" && find . -type d) | while read -r d; do mkdir -p "$out/$d"; done
        (cd "$p" && find . \( -type f -o -type l \)) | while read -r f; do
          rel="''${f#./}"
          ln -sf "$p/$rel" "$out/$rel"
        done
      done
      [ -e "$out/lib/libc.so.1" ]                          || { echo "FATAL: no libc in systemPath" >&2; exit 1; }
      [ -e "$out/lib/ld.so.1" ]                            || { echo "FATAL: no rtld in systemPath" >&2; exit 1; }
      [ -e "$out/usr/bin/ld" ]                             || { echo "FATAL: no ld in systemPath" >&2; exit 1; }
      [ -e "$out/platform/armv8/kernel/aarch64/unix" ]     || { echo "FATAL: no unix in systemPath" >&2; exit 1; }
      [ -e "$out/kernel/aarch64/genunix" ]                 || { echo "FATAL: no genunix in systemPath" >&2; exit 1; }
    '' ];
  };
  # The system slices a module-system toplevel needs (./system-slices.nix): world, early, stock, worldMan, drivers, kernel.
  # They read the finished set (its zlib, libxml2, nspr, nss), so they are added to it last.  Not in the seed stage.
  withSlices = self: if stage == "seed" then self else self // import ./system-slices.nix {
    pkgs = self; gate = gate'; inherit libc rtld gcc system; libcExtra = nssLibcExtra; };
in
withSlices (homePkgs // (if stage == "seed" then { } else final // {
  # the build-only tools under their pnames (solnix-builder.sh drv_for finds an attr by pname, _ or camelCase)
  illumos-build-tools = a64.illumosTools; cc-store-names = a64.ccNames; sh-store = a64.shAlias; solnix-a64-build-tools = a64.buildToolsFarm;
  illumos-libc-extra = nssLibcExtra;   # nss's -lthread -lkstat -lposix4 (a64s b4), its own row
  illumos-gate-libs-fastfetch = fastfetchWorld; illumos-gate-libs-iperf3 = iperfWorld; illumos-gate-libs-redir = redirWorld;
  illumos-gate-libs-lsof = lsofWorld; illumos-gate-hwdata = pciIds; illumos-gate-libs-pciaccess = pciWorld;
  illumos-gate-libs-ruby = rubyWorld; }   # a64w11, arch1, arch2, arch3
  # x86-served recipes on the store-only aarch64 set (a64r): the same recipe files (./a64r-pkgs.nix)
  // import ./a64r-pkgs.nix { inherit srcPkgs homePkgs a64 final system sshWorld screenWorld; }) // {
  gate = gate';
  inherit libc rtld ld sys systemPath gcc srcPkgs;
  inherit (srcPkgs) zlib openssl nixChain git tree ncurses less nano nvi htop top wget gateLibs bsdfetch gccWrapper readline bash;
  # OpenNTPD, exposed as the x86 world does (pkgs/illumos/default.nix): cloud-ec2-aarch64
  # enables modules/config/ntp.nix, which reads pkgs.solnix.openntpd.
  inherit (srcPkgs) openntpd;
  nix = srcPkgs.nixChain.nix;
  nixSrc = srcPkgs.nixChain.nix;
  inherit (srcPkgs.nixChain) curl xz;
  vi = srcPkgs.nvi;
  inherit homePkgs;
  # solnix-rebuild-ng: the Python nixos-rebuild-ng port (../solnix-rebuild-ng.nix),
  # which modules/system/activation/default.nix puts on every toplevel's PATH.  The
  # x86 set defines it the same way; the aarch64 module-system toplevel
  # (solnixConfigurations.cloud-ec2-aarch64) needs it too, wired to this set's
  # python3, gnupatch, coreutils, gnugrep and gnused.  Pure stdlib at runtime, so the native
  # 3.13 runs it.
  solnix-rebuild-ng = import ../solnix-rebuild-ng.nix {
    inherit (homePkgs.cliSet) python3;
    inherit (homePkgs) gnupatch coreutils gnugrep gnused;
    inherit system;
  };
  # minimal /run/current-system for the aarch64 image (./system.nix; not the module toplevel).
  systemToplevel = import ./system.nix { pkgs = { inherit (srcPkgs) nixChain; nix = srcPkgs.nixChain.nix; };
                                         extraPaths = [ srcPkgs.nixChain.curl srcPkgs.git srcPkgs.tree srcPkgs.less srcPkgs.nano srcPkgs.nvi srcPkgs.htop srcPkgs.top srcPkgs.wget srcPkgs.bsdfetch srcPkgs.bash ]; inherit system; };
})
