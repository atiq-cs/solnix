# solnix illumos world — standalone Nix expression for the illumos build host.
#
# GATES A/B/C + the core world slices of docs/design-gate-derivation.md,
# self-contained (no nixpkgs). Build on the host with Nix 2.3.16:
#   nix-build /var/tmp/solnix-nix/default.nix -A gate
#   nix-build /var/tmp/solnix-nix/default.nix -A libc
#   nix-build /var/tmp/solnix-nix/default.nix -A rtld
#   nix-build /var/tmp/solnix-nix/default.nix -A ld
#   nix-build /var/tmp/solnix-nix/default.nix -A sys
#   nix-build /var/tmp/solnix-nix/default.nix -A base-tools
#   nix-build /var/tmp/solnix-nix/default.nix -A systemPath
#
# Fork mapping: `gate` -> pkgs/os-specific/illumos/pkgs/gate.nix (as FOD),
# `libc`/`rtld`/`ld`/`sys`/`base-tools` -> mkIllumosComponent calls in
# default.nix's rec block; `systemPath` -> buildEnv (design §4.2).

# THE GATE IS INJECTABLE, and it has to be. `import ./gate.nix { }` ALWAYS fails:
# gate.nix:68 asserts `srcDir != null || srcHash != null` and both default to null,
# deliberately (an unpinned network fetch is not reproducible). So every attr that
# touches `gate` -- libc, rtld, base-tools, systemPath, every slice -- was
# unevaluatable through a plain `import ./pkgs/illumos`, which is why NO toplevel
# in this repo has ever built: modules/system/activation reads pkgs.solnix.systemPath.
#
# Nix's laziness hid this: `builtins.attrNames (import ./pkgs/illumos)` lists all 21
# attrs happily, because forcing the NAMES does not force the VALUES. The failure
# only appears when something forces systemPath, and then it surfaces one layer up
# as `attribute 'systemPath' missing` from the overlay -- naming the consumer rather
# than the cause.
#
#   gate      -- pass a store path / builtins.path of an ALREADY-BUILT proto (what
#                the illumos host does: /var/tmp/proto-unpack/<hash>-illumos-gate-proto)
#   gateArgs  -- or pass gate.nix's own args (srcDir/srcHash/rev) to BUILD it
# Default: null/{} -> the old behaviour, which throws on use rather than silently
# yielding an empty world.
{
  gate ? null,
  gateArgs ? { },
  # buildTools: store paths whose bin/ go first on every from-source builder
  # PATH (store gmake/gnutar/gzip/xz/bzip2/gnugrep/gnused/gstrip). Default []
  # keeps the OI buildhost path (/usr/gnu + host decompressors), so NO hash
  # changes for a bhost build beyond the sha256sum->digest + guard-grep fix.
  # A solnix system (a solnix host, EC2) injects the store set so it can build with no
  # /usr/gnu, no host sha256sum/gstrip/gzip. See docs/pending/builders-need-store-tools.md.
  buildTools ? [ ],
  # seedTools: world-FREE store tools for the recipes the world itself depends on (nss: libldap/kmf_nss link it), from the seed instance
  # (lib/host-pkgs.nix seedPkgs: perl coreutils findutils + the seed world). [] (the bhost/seed path) keeps the old PATH.
  seedTools ? [ ],
  # stdenvGcc: "15" (default) = every from-source package builds with gcc15, which the "14" instance (the gcc 14 chain:
  # gcc-src.nix from the IPS seed, its wrapper, binutils, the seed tools) builds as its own gcc15 (NixOS stage chain:
  # stage N's compiler comes from stage N-1). "14" is that boot instance; nothing else should pass it.
  stdenvGcc ? "15",
  # gcc15From: the stdenv gcc15 from the caller's stage chain (lib/host-pkgs.nix passes the seed instance's: stdenvGcc = "14",
  # buildTools = [ ]). null = the same, imported here (flake.nix's worldOverlay, a bare import), so every instance has one gcc15.
  gcc15From ? null,
}:

let
  # GATE A: the gate proto as a store path. Injected if given, else built from
  # gateArgs (which must carry srcDir or srcHash -- see the note above).
  gate' = if gate != null then gate else import ./gate.nix gateArgs;

  # buildEnv — the symlink-farm merge, factored out of `systemPath` (below) into
  # lib/build-env.nix so the declarative userland (modules/config/system-path.nix)
  # composes its profile the same way. systemPath now CALLS it (design §B).
  buildEnv0 = import ../../lib/build-env.nix { };
  # store-only buildEnv (wave6): the seed farm (seedBuildTools') stays on buildEnv0, a bootstrap-set member; every other farm
  # in an instance with store build tools merges with store coreutils + findutils. The seed instance keeps the old PATH.
  buildEnv = args: buildEnv0 (args // (if buildTools == [ ] then { } else {
    storeTools = "${srcPkgs.coreutils}/bin:${srcPkgs.findutils}/bin"; pathGate = ./path-gate.sh; }));

  mkIllumosComponent = args: import ./mk-illumos-component.nix ({ gate = gate'; pname = args.name; } // args);

  # store libdirs of the libc slice, for cross-component RUNPATH baking. Both
  # ABIs: 64-bit libs in lib/amd64, 32-bit in lib. The loader is ABI-aware (a
  # 32-bit binary won't load a 64-bit .so), so a consumer can safely carry BOTH
  # in its RUNPATH — it resolves the matching-class lib. This is what lets the
  # 32-bit SMF stack AND the 64-bit tools share one libc slice (design §2.2).
  # Interpolating the derivation forces its realisation and yields the concrete
  # /nix/store/...-libc path.
  libcLibDirs = [ "${libc}/lib/amd64" "${libc}/lib" ];
  # the usr/lib/iconv entries of illumos's system/library/iconv/utf-8 package (the world's default set).
  iconvUtf8 = builtins.filter (l: l != "" && builtins.substring 0 1 l != "#")
    (builtins.filter builtins.isString (builtins.split "\n" (builtins.readFile ./data/iconv-utf-8.list)));

  # GATE B: libc slice — ABI-complete (64-bit in lib/amd64, 32-bit in lib).
  # illumos ships SMF (svc.startd/svcs/init) as 32-bit ONLY, so base-tools needs
  # the 32-bit libc; the 64-bit tools (ld, amd64/ls, ksh93) need the 64-bit one.
  # All siblings live inside this component, so intra-component resolution is
  # $ORIGIN (no deps, no selfLibDirs).
  libc = mkIllumosComponent {
    name = "libc";
    files = [
      # --- 64-bit runtime libc + historically-split siblings ---
      "lib/amd64/libc.so.1"
      "lib/amd64/libm.so.1"
      "lib/amd64/libm.so.2"
      "lib/amd64/libsocket.so.1"
      "lib/amd64/libnsl.so.1"
      "lib/amd64/libresolv.so.2"
      "lib/amd64/libelf.so.1"
      "lib/amd64/libpthread.so.1"
      "lib/amd64/librt.so.1"
      "lib/amd64/libdl.so.1"
      # libmd: libnsl/libresolv NEED it, so it belongs in the libc slice to keep
      # the slice self-contained ($ORIGIN-resolvable, no host /lib fallback).
      "lib/amd64/libmd.so.1"
      # --- 32-bit runtime libc + siblings (SMF and the 32-bit coreutils) ---
      "lib/libc.so.1"
      "lib/libm.so.1"
      "lib/libm.so.2"
      "lib/libsocket.so.1"
      "lib/libnsl.so.1"
      "lib/libresolv.so.2"
      "lib/libelf.so.1"
      "lib/libpthread.so.1"
      "lib/librt.so.1"
      "lib/libdl.so.1"
      "lib/libmd.so.1"
      # extra 32-bit libc-adjacent siblings the coreutils pull (libmp/libcustr/
      # libofmt live beside libc; they are part of the core C runtime surface).
      "lib/libmp.so.2"
      "lib/amd64/libmp.so.2"
      "lib/libcustr.so.1"
      "lib/amd64/libcustr.so.1"
      "lib/libofmt.so.1"
      "lib/amd64/libofmt.so.1"
      # --- 64-bit crt + values startup objects ---
      "usr/lib/amd64/crt1.o"
      "usr/lib/amd64/crti.o"
      "usr/lib/amd64/crtn.o"
      "usr/lib/amd64/values-Xa.o"
      "usr/lib/amd64/values-Xc.o"
      "usr/lib/amd64/values-Xs.o"
      "usr/lib/amd64/values-Xt.o"
      "usr/lib/amd64/values-xpg4.o"
      "usr/lib/amd64/values-xpg6.o"
      # --- 32-bit crt + values startup objects ---
      "usr/lib/crt1.o"
      "usr/lib/crti.o"
      "usr/lib/crtn.o"
      "usr/lib/values-Xa.o"
      "usr/lib/values-Xc.o"
      "usr/lib/values-Xs.o"
      "usr/lib/values-Xt.o"
      "usr/lib/values-xpg4.o"
      "usr/lib/values-xpg6.o"
      # link-editor symlinks (.so -> ../../../lib/amd64/.so.N and ../../lib/.so.N)
      "usr/lib/amd64/libc.so"
      "usr/lib/amd64/libm.so"
      "usr/lib/amd64/libsocket.so"
      "usr/lib/amd64/libnsl.so"
      "usr/lib/amd64/libresolv.so"
      "usr/lib/amd64/libelf.so"
      "usr/lib/libc.so"
      "usr/lib/libm.so"
      "usr/lib/libsocket.so"
      "usr/lib/libnsl.so"
      "usr/lib/libresolv.so"
      "usr/lib/libelf.so"
      # full system header tree
      "usr/include"
      # --- the modules libc itself opens (0019: libc looks for them under its own root first, so a libc that is
      # not the booted system's never loads the booted system's copies, which link another libc). The world's
      # usr/lib/iconv and usr/lib/security entries for these become links here (mk-proto-world), so the bytes
      # ship once. iconv: illumos's system/library/iconv/utf-8 set (the world's default) + the geniconvtbl engine.
      "usr/lib/iconv/geniconvtbl.so"
      "usr/lib/iconv/amd64/geniconvtbl.so"
      "usr/lib/security/crypt_bsdbf.so.1" "usr/lib/security/crypt_bsdmd5.so.1" "usr/lib/security/crypt_sha256.so.1"
      "usr/lib/security/crypt_sha512.so.1" "usr/lib/security/crypt_sunmd5.so.1"
      "usr/lib/security/amd64/crypt_bsdbf.so.1" "usr/lib/security/amd64/crypt_bsdmd5.so.1"
      "usr/lib/security/amd64/crypt_sha256.so.1" "usr/lib/security/amd64/crypt_sha512.so.1"
      "usr/lib/security/amd64/crypt_sunmd5.so.1"
      "usr/lib/security/64"   # -> amd64: crypt(3C) and libpam name the 64-bit dir /usr/lib/security/64/
      # nss backends: libc dlopens nss_<source>.so.1 by simple name, which its $ORIGIN RUNPATH finds here.
      "lib/nss_compat.so.1" "lib/nss_dns.so.1" "lib/nss_files.so.1" "lib/nss_nis.so.1" "lib/nss_user.so.1"
      "lib/amd64/nss_compat.so.1" "lib/amd64/nss_dns.so.1" "lib/amd64/nss_files.so.1" "lib/amd64/nss_nis.so.1"
      "lib/amd64/nss_user.so.1"
    ] ++ map (f: "usr/lib/iconv/${f}") iconvUtf8;
    # $ORIGIN parts for the module dirs too: usr/lib/{iconv,security} (32-bit) and usr/lib/{iconv,security}/amd64.
    originParts = [ "$ORIGIN" "$ORIGIN/../lib/amd64" "$ORIGIN/../../lib/amd64" "$ORIGIN/../../../lib"
                    "$ORIGIN/../../../../lib/amd64" ];
    # passthru-equivalent (consumed by cc-wrapper later): incdir=/usr/include,
    # libdir=/usr/lib/amd64. Plain derivation has no passthru; the fork sets it.
  };

  # rtld — the runtime linker (ld.so.1) + the libs IT NEEDs (librtld/libld/
  # liblddbg live in lib/amd64). ld.so.1 IS the interpreter (.interp points here);
  # its own RUNPATH is $ORIGIN and covers its siblings inside lib/amd64. Its NEEDED
  # libld/liblddbg also NEED libc/libelf, so add the libc slice as a cross-dep.
  # Consumers point -I at ${rtld}/lib/amd64/ld.so.1 (design §2.4).
  rtld = mkIllumosComponent {
    name = "rtld";
    files = [
      "lib/amd64/ld.so.1"       # 64-bit runtime linker (.interp target)
      "lib/ld.so.1"             # 32-bit runtime linker
      "lib/amd64/librtld.so.1"  # NEEDED by ld.so.1
      "lib/amd64/libld.so.4"    # NEEDED by ld.so.1
      "lib/amd64/liblddbg.so.4" # NEEDED by libld/ld.so.1
      "lib/librtld.so.1"
      "lib/libld.so.4"
      "lib/liblddbg.so.4"
    ];
    depRunpaths = libcLibDirs; # librtld/libld -> libc/libelf from the libc slice
  };

  # ld — the Solaris link-editor. usr/bin/ld + its 64-bit alias symlink, plus the
  # support libs it (and libld) NEED: libld/liblddbg/libumem in lib/amd64, and
  # libldstab (mapfile stabbing, loaded on demand) in usr/lib/amd64. libelf + libc
  # come from the libc slice (CROSS-component RUNPATH — the first real store-path
  # cross-dep test; grow-in-place verified OK on this bigger binary).
  # usr/bin/ld reaches lib/amd64 via $ORIGIN/../../lib/amd64 (originParts);
  # libldstab in usr/lib/amd64 is reached via $out/usr/lib/amd64 (selfLibDirs).
  ldGate = mkIllumosComponent {
    name = "ld";
    files = [
      "usr/bin/ld"
      "usr/bin/amd64/ld"          # symlink -> ../../bin/ld
      "lib/amd64/libld.so.4"
      "lib/amd64/liblddbg.so.4"
      "lib/amd64/libumem.so.1"
      "usr/lib/amd64/libldstab.so.1"
    ];
    selfLibDirs = [ "usr/lib/amd64" ]; # libldstab isn't reachable via $ORIGIN
    depRunpaths = libcLibDirs;         # libelf + libc from the libc slice
  };
  # The link-editor every from-source build uses is the gate's.  Every proto from wave11 on carries scripts/patches/0011
  # (libld sorts the output relocations on the output symbol index, not on the heap address of ld's symbol descriptors,
  # so a link is the same on every host), so the proto's own libld.so.4 is the fixed one.  ldRelocOrder checks that once.
  ldRelocOrder = derivation {
    name = "ld-reloc-order"; pname = "ld-reloc-order"; system = "x86_64-solaris";
    builder = "/usr/bin/bash"; args = [ ./ld-reloc-order.sh ];
    gate = gate'; ld = ldGate; inherit (srcPkgs) binutils;
  };
  ld = ldGate;

  # sys — the kernel. i86pc platform unix + amd64 genunix + the amd64 kernel
  # module tree. Kernel modules carry NEEDED (their depends_on list) but must get
  # no RUNPATH: kernelObjects skips them in the relocation loop and checks the
  # result, and CTF (.SUNW_ctf) survives cp -a verbatim.
  # PREMISE CORRECTION: `unix` IS in this proto, at platform/i86pc/kernel/amd64/
  # unix (the platform-specific location; it is NOT under kernel/). The task said
  # unix was missing — that was wrong for this proto. Sliced here.
  sys = mkIllumosComponent {
    name = "sys";
    files = [
      "platform/i86pc/kernel"     # unix + platform kernel modules (mach, drv, ...)
      "kernel"                    # genunix + shared kernel module tree
    ];
    kernelObjects = true;
    # deps=[] : the kernel does not link userland libc. Nothing to relocate.
  };

  # base-tools — MINIMAL userland toward multi-user, ALL 32-bit. illumos ships
  # SMF (svc.startd/svcs/svcadm/init) as 32-bit ONLY, and keeping the whole
  # component single-ABI means ONE RUNPATH string (≤ the .dynstr grow limit,
  # design risk #1) resolves every ELF. The picked tools have a COMPLETE,
  # proto-satisfiable NEEDED closure (svccfg/svc.configd EXCLUDED: external
  # libxml2 / libsqlite-sys; ksh93 EXCLUDED: 64-bit, would overflow .dynstr).
  # The closure spans lib + usr/lib + lib/fm + usr/lib/fm (all 32-bit). $ORIGIN
  # can't bridge those subdirs, so selfLibDirs bakes each as an $out-absolute
  # RUNPATH entry; libc (both ABIs) comes from the libc slice.
  base-tools = mkIllumosComponent {
    name = "base-tools";
    files = baseToolBins ++ baseToolLibs;
    # base-tools is 32-bit ONLY, so the amd64 $ORIGIN parts are dead weight and
    # the 64-bit libc dir is never consulted. Drop both to save RUNPATH chars.
    originParts = [ "$ORIGIN" ];
    # its libs sprawl across lib/usr/lib/lib/fm/usr/lib/fm — four $out-absolute
    # entries blew the .dynstr ceiling once externalLibs joined the RUNPATH
    # (616 chars, correction #6). Flatten them into ONE dir so the RUNPATH is
    # $ORIGIN + libc/lib + externalLibs/usr/lib + $out/lib-all (~230 chars).
    flattenLibsInto = "lib-all";
    depRunpaths = [ "${libc}/lib" "${srcPkgs.zlib}/lib" "${srcPkgs.libxml2}/lib" ];
  };

  # picked binaries: SMF core (minus svccfg/svc.configd), the 32-bit shell, and
  # a coreutils-equiv set. ALL 32-bit — illumos ships SMF 32-bit only, and this
  # keeps base-tools single-ABI so one RUNPATH string fits every ELF's .dynstr
  # (see the ksh93 note below). ksh93 (the only 64-bit tool) is DROPPED: its
  # 64-bit closure would push the shared RUNPATH past the .dynstr grow limit
  # (design risk #1). No sbin/sh here: the proto's sbin/sh is a link to that ksh93, so it dangled in base-tools (gate B6, wave6w).
  baseToolBins = [
    "usr/bin/svcs"
    "usr/sbin/svcadm"
    "lib/svc/bin/svc.startd"
    "lib/svc/bin/svc.configd"
    "sbin/init"
    "usr/bin/ls"
    "usr/bin/cp"
    "usr/bin/mv"
    "usr/bin/cat"
    "usr/bin/rm"
    "usr/bin/mkdir"
    "usr/bin/ln"
  ];

  # transitive, ABI-AWARE non-libc NEEDED closure of baseToolBins, computed on
  # the host with scripts/oi-closure.sh (BFS over elfdump NEEDED, tracking each
  # object's ELF class, minus the libc-slice sonames). base-tools is 32-bit-only
  # now, so all libs resolve from lib/ + usr/lib/ (+ the fm/ variants). Re-run
  # that script if the tool set changes; paste the result here.
  baseToolLibs = [
    "lib/fm/libfmevent.so.1"
    "lib/libadm.so.1"
    "lib/libavl.so.1"
    "lib/libbsm.so.1"
    "lib/libcmdutils.so.1"
    "lib/libcontract.so.1"
    "lib/libcryptoutil.so.1"
    "lib/libctf.so.1"
    "lib/libcurses.so.1"
    "lib/libdevid.so.1"
    "lib/libdevinfo.so.1"
    "lib/libdladm.so.1"
    "lib/libdlpi.so.1"
    "lib/libdwarf.so.1"
    "lib/libefi.so.1"
    "lib/libgen.so.1"
    "lib/libinetutil.so.1"
    "lib/libkstat.so.1"
    "lib/libmd5.so.1"
    "lib/libnvpair.so.1"
    "lib/libpam.so.1"
    "lib/libproc.so.1"
    "lib/librcm.so.1"
    "lib/librestart.so.1"
    "lib/librtld_db.so.1"
    "lib/libscf.so.1"
    "lib/libsec.so.1"
    "lib/libsecdb.so.1"
    "lib/libsysevent.so.1"
    "lib/libtsol.so.2"
    "lib/libumem.so.1"
    "lib/libuuid.so.1"
    "lib/libuutil.so.1"
    "lib/libvarpd.so.1"
    "lib/libzfs.so.1"
    "lib/libzfs_core.so.1"
    "lib/libzutil.so.1"
    "usr/lib/fm/libtopo.so.1"
    "usr/lib/libast.so.1"
    "usr/lib/libbe.so.1"
    "usr/lib/libbrand.so.1"
    "usr/lib/libcmd.so.1"
    "usr/lib/libdll.so.1"
    "usr/lib/libexacct.so.1"
    "usr/lib/libficl-sys.so.4.1.0"
    "usr/lib/libidmap.so.1"
    "usr/lib/libidspace.so.1"
    "usr/lib/libinstzones.so.1"
    "usr/lib/libipmi.so.1"
    "usr/lib/libpcidb.so.1"
    "usr/lib/libpkcs11.so.1"
    "usr/lib/libpool.so.1"
    "usr/lib/libproject.so.1"
    "usr/lib/librename.so.1"
    "usr/lib/libshell.so.1"
    "usr/lib/libsmbios.so.1"
    "usr/lib/libsum.so.1"
    "usr/lib/libzfsbootenv.so.1"
    "usr/lib/libzonecfg.so.1"
    # svc.configd's private sqlite (proto-shipped, 32-bit, NEEDs only libc)
    "lib/libsqlite-sys.so.2.8.15"
  ];

  # systemPath — compose the minimal world into one symlink-farm tree (design
  # §4.2), now via the factored-out buildEnv (design §B: reuse, don't duplicate).
  # pathsToLink=null links the FULL runtime /usr,/lib,/sbin,/kernel,/platform
  # layout the image expects (a pathsToLink filter would drop the kernel). SMF
  # manifests come from smf.nix (T1.11), merged by the image builder, not here.
  systemPath = buildEnv {
    name = "system-path";
    paths = [ sys rtld libc ld base-tools srcPkgs.zlib srcPkgs.libxml2 ];
    pathsToLink = null;      # link everything (kernel/platform/lib/usr/...).
    ignoreCollisions = true; # slices are disjoint by design; last wins on clash.
  };

  # ---------------------------------------------------------------------------
  # PROTO SLICES with a COMPUTED library closure (./slices.nix + ./mk-proto-slice.nix).
  #
  # These are the illumos CORE-OS components that docs/image-nixification-gap.md
  # measured as "NOT available as derivations": df, useradd/passwd,
  # reboot/halt/poweroff, zpool/zfs, svcadm/svccfg, and the kernel. Each is a real
  # derivation now.
  #
  # ⚠️ HOW THESE DIFFER FROM base-tools ABOVE, which is the whole point: base-tools
  # uses mkIllumosComponent with `baseToolLibs`, a list of 60 sonames PASTED IN BY
  # HAND from a scripts/oi-closure.sh run (its own comment says "Re-run that script
  # if the tool set changes; paste the result here"). The slices below name only
  # BINARIES; mk-proto-slice walks DT_NEEDED transitively IN THE BUILDER and FAILS
  # on any soname it cannot resolve. Adding a binary pulls its libraries in
  # automatically. That removes the "a human forgot a list entry" class which caused
  # every image failure this campaign.
  # The NON-DEBUG kernel, built from illumos-gate source (./kernel-nd.nix). The
  # gate proto's own kernel is DEBUG (nightly -F) and panics in DEBUG-only checks.
  kernelNd = import ./kernel-nd.nix kernelNdArgs;
  # kernel-nd.nix's build tools, all store paths (kstore2): the illumos make, ksh93 and commands of the world, gcc 10,
  # perl, python3, and the native tools' libraries (the tools proto links zlib, sqlite and libxml2; illumos-gate takes
  # them from the host's usr, its NATIVE_ADJUNCT).
  kernelNdArgs = { gate = gate'; tools = kmodPath; inherit world gcc10; inherit (srcPkgs) bash; inherit (cliBase) perl python3;
    nativeAdjunct = [ srcPkgs.zlib cliBase.sqlite srcPkgs.libxml2 ];
    trousersSrc = import ./fetch-tarball.nix { name = "trousers-0.3.15-source"; tools = kmodPath;
      url = "https://sourceforge.net/projects/trousers/files/trousers/0.3.15/trousers-0.3.15.tar.gz/download";
      sha256 = "1e5be93e518372acf1d92d2f567d01a46fdb0b730487e544e6fb896c59cac77f";
      narHash = "1ipzg3gi6gmx9nr4sqnzvy3fl5bzdn4pkbiym0sa78402gyffkxp"; }; };
  # kernelNd's source with kernelNd's patches applied (./kernel-src-patched.nix): the headers every out-of-tree
  # module compiles against.  kernelNd.src alone is the bare tarball, whose structs (vnode_t, proc_t, ...) are not
  # the running kernel's.
  kernelNdSrcPatched = import ./kernel-src-patched.nix {
    inherit kernelNd kmodPath; inherit (srcPkgs) zlib; gate = gate'; gcc = gcc15Wrapper; };
  # The same kernel plus scripts/patches/0018-audiohd-sof-dmic.patch (audiohd's DSP
  # microphone path, off unless audiohd.conf sets sof-enable=1). Opt-in until it has
  # recorded on the test laptop, so kernelNd's drv, and every BE, stays as it is.
  kernelNdSof = import ./kernel-nd.nix (kernelNdArgs // {
    extraPatches = [ ../../scripts/patches/0018-audiohd-sof-dmic.patch ];
  });

  slices = import ./slices.nix {
    kernelTree = kernelNd;
    # from-source zlib + libxml2 (./base-src.nix) satisfy the SMF stack's
    # libxml2.so.16 / libz.so.1 edges that host copies used to fill.
    externalLibs = [ srcPkgs.zlib srcPkgs.libxml2 ];
    gate = gate';
    libcSlice = libc;
    rtldSlice = rtld;
    kernelTools = if kmodPath == null then { } else {
      path = kmodPath; elfdump = "${world}/usr/bin/elfdump"; elfedit = "${world}/usr/bin/elfedit"; };
  };

  # gcc built FROM SOURCE (./gcc-src.nix): the NixOS bootstrap step. The host's
  # IPS gcc-14 is only the stage0 seed that compiles it; gcc.lib (libstdc++,
  # libgcc_s) is the C++/unwind runtime every shipped C++ binary links.
  gcc14 = import ./gcc-src.nix { gate = gate'; libcSlice = libc; inherit ld; inherit (srcPkgs) libcExtra; };
  # the stdenv compiler (wave6 W0): gcc15 built by the gcc 14 instance, so gcc15's own inputs (stage0 = the gcc 14 wrapper,
  # binutils, perl, coreutils...) are the gcc 14 builds and nothing here depends on itself.
  stdGcc15 = if gcc15From != null then gcc15From
    else (import ./. { gate = gate'; inherit gateArgs; stdenvGcc = "14"; }).gcc15;
  gcc = if stdenvGcc == "14" then gcc14 else stdGcc15;
  # GCC 15.3.0 + the illumos patch series (./gcc15-src.nix, gcc1 fd815b3 as is), built in the gcc 14 instance.
  gcc15 = if stdenvGcc != "14" then stdGcc15 else import ./gcc15-src.nix { gate = gate'; libcSlice = libc; inherit world; inherit (srcPkgs) libcExtra binutils bash;
    inherit ld;
    stage0 = srcPkgs.gccWrapper;   # the gcc 14 stdenv compiler builds the next one (NixOS stage chain)
    # store-only PATH; perl: libssp/libatomic make_sunver.pl. cliBase, not cli: no go/cargo in gcc15's closure.
    tools = builtins.concatStringsSep ":" (map (p: "${p}/bin") [ seedBuildTools srcPkgs.coreutils srcPkgs.findutils cliBase.gnupatch cliBase.perl ]); };
  # GCC 10.5.0 + OpenIndiana's gcc-10 series (./gcc10-src.nix): the illumos kernel's compiler (illumos-gate's GNUC_ROOT),
  # built like gcc15 by the same stage0 (the seed instance's gcc 14 wrapper), with this instance's store tools, so every
  # input is a served out.  kernel-nd.nix's compiler.
  gcc10 = import ./gcc10-src.nix { gate = gate'; libcSlice = libc; inherit world ld;
    inherit (srcPkgs) libcExtra binutils bash;
    stage0 = stdGcc15.stage0;
    tools = builtins.concatStringsSep ":" (map (p: "${p}/bin") [ seedBuildTools srcPkgs.coreutils srcPkgs.findutils cliBase.gnupatch cliBase.perl ]); };
  # its wrapper: srcPkgs.gccWrapper's recipe (gas via -B, -R to the runtime) on gcc15.
  gcc15Wrapper = if stdenvGcc != "14" then srcPkgs.gccWrapper
    else derivation (srcPkgs.gccWrapper.drvAttrs // { name = "gcc-wrapper-15.3.0"; gcc = gcc15; gccLib = gcc15.lib; });

  # Rust FROM SOURCE (./rust-src.nix), the N-1 chain of docs/rust-illumos-bootstrap.md.
  # stage0 is the OI 1.97.1 seed tree, fetched by its NarHash from the cache (the
  # same store path, c821qgb6, as a fixed-output derivation, so pure eval works).
  rustSeedStage = import <nix/fetchurl.nix> {
    name = "rust-seed-stage";
    url = "https://cache.solnix.io/nar/1pl9c29vgwsknlaz7nqmfk2dxkhn3lni31z7yrszxv0nag9g1bw1.nar.xz";
    sha256 = "01cwvndhz2lm2wkjpsrvmna36msjnirbffb1s2s5c9nqbvw6jsir";
    unpack = true;
  };
  mkRust = args: import ./rust-src.nix ({
    inherit gcc libc world; gate = gate'; inherit (srcPkgs) openssl zlib;
    tools = hostfixTools; inherit (cliBase) python3;
  } // args);
  rust198 = mkRust { version = "1.98.0"; stage0 = rustSeedStage; seedStage0 = true;
    sha256 = "271fa73d8174f53d713c46a8310da7bf7cfdcfb8b7cfd1c2b74b84a83ae9fb1e"; };
  # The chain: upstream's 1.98.0 binary stage0 (rustBin198) -> 1.99.0 -> 1.99.1, as nixpkgs (rustc from rustc-bootstrap, never from a
  # source-built previous stage). rust1990 is build-only: nothing ships it. 1.99.1: infra's solnix-host trial (sha256 = static.rust-lang.org's).
  rust1990 = mkRust { version = "1.99.0"; binStage0 = rustBin198;
    sha256 = "cc41916a8c84f5d9ec4f55561b44e39f43b647b133f8a6f51be9ea13c83f7036"; };
  # upstream's 1.98.0 stage0 for x86_64-unknown-illumos (static.rust-lang.org dist 2026-08-20), as nixpkgs' rustc-bootstrap: fixed-output
  # inputs, judged by their hash. rust1990 builds from it. The source-built rust198 (stage0 = the OI 1.97.1 seed) DIFFERS under --check
  # 4/4 (wave5 2, wave6w 2), so it is no longer a rung of the chain (kept as an attr: the served rows name it); 1.99.0 from this binary
  # stage0 is --check SAME (wave6w, the OI build host 2026-11-05).
  rustBin198 = let f = c: sha256: import <nix/fetchurl.nix> { url = "https://static.rust-lang.org/dist/${c}-1.98.0-x86_64-unknown-illumos.tar.xz"; inherit sha256; }; in {
    rustc = f "rustc" "ea27c7d6a1b5fdef87e5839628fb598b5391397394f909481807a9864b2a1251";
    std = f "rust-std" "78c631b51555e5e7e6300058c31da1940707c6e55f482a4e21ce2dfa41181b3a";
    cargo = f "cargo" "d43d67e33057c16c6aa9ac884c36676aa9d6bbbe2afa6344889f55518dce9d3e";
  };
  rust199 = mkRust { version = "1.99.1"; stage0 = rust1990;
    sha256 = "6451598a99e77f07571960f6b21d577399d3a30f33e80cbd2e3a4aae6535d265"; };
  # The toolchain solnix offers to users (rustc, cargo, rustfmt, clippy, rust-analyzer, std and its source), from upstream's 1.99.0 binary stage0 (its src/stage0 hashes), as nixpkgs'
  # rustc-bootstrap.  The packages stay on rust199 until a wave that rebuilds them anyway.
  rust1100 = mkRust { version = "1.100.1"; full = true;
    binStage0 = let f = c: sha256: import <nix/fetchurl.nix> { url = "https://static.rust-lang.org/dist/${c}-1.99.0-x86_64-unknown-illumos.tar.xz"; inherit sha256; }; in {
      rustc = f "rustc" "1233e4c4fc9e12002c98c9cf00d007252b65aa074cee886387d1cd7426baf8e0";
      std = f "rust-std" "d70571bc6953b203454904c6aa226ac0c6527be8fc2e2b1e837f15686029f906";
      cargo = f "cargo" "191c552ff09e46fea4a6083b7384859e2555cbe178f6003ef187f09e651e9d7e";
    };
    sha256 = "0478d9d8c0e462dfc51bc277c77dab80de8f93d83a39ad8f258bf92e6678a5ad"; };

  # From-source packages the gate does not provide (./base-src.nix). zlib and
  # libxml2 replace the host-copied externalLibs; world is built on top of them.
  srcPkgs = import ./base-src.nix { gate = gate'; libcSlice = libc; inherit world gcc buildTools seedTools; perl = if buildTools == [ ] then null else cliBase.perl;
    nixChainTools = if buildTools == [ ] then { } else { inherit (cliBase) cmake; bzip2Bin = cliBase.bzip2-bin; sqliteShared = cliBase.sqlite;
      nixBuildTools = with cliBase; [ autoconf automake libtool autoconf-archive gnum4 bison flex gnupatch srcPkgs.pkgconf ]; }; };
  # The Wayland + Mesa userland (./graphics), built like srcPkgs.
  graphics = import ./graphics { inherit (srcPkgs) mkSrcPkg pkgconf zlib hostTools; inherit world; inherit (cliBase) perl;
    python3 = if buildTools == [ ] then null else cliBase.python3; gnupatch = if buildTools == [ ] then null else cliBase.gnupatch;   # perl: libffi's make_sunver.pl
    bison = if buildTools == [ ] then null else cliBase.bison;   # libxkbcommon's meson YACC (store bison on a solnix host; /usr/bin/bison on the OI bhost)
    flex = if buildTools == [ ] then null else cliBase.flex;   # mesa's meson needs flex (lexer, meson.build:1955); store flex on a solnix host, /usr/bin/flex on the OI bhost
    gnum4 = if buildTools == [ ] then null else cliBase.gnum4;   # flex invokes m4 -P (GNU); the world's illumos m4 rejects -P. store gnum4 on a solnix host
    bash = if buildTools == [ ] then null else srcPkgs.bash; cmake = if buildTools == [ ] then null else cliBase.cmake; }
    // { inherit (mesaSet) mesa; };   # mesa is ./mesa's (26.3.1); every recipe takes it as graphics.mesa
  # libdrm's modetest (./libdrm-tests.nix), outside ./graphics so COSMIC's builds keep their source.
  libdrm-tests = import ./libdrm-tests.nix { inherit (srcPkgs) mkSrcPkg pkgconf; inherit (graphics) meson samurai;
    gnupatch = if buildTools == [ ] then null else cliBase.gnupatch; };
  # drm_info (./drm-info.nix): a read-only DRM topology dumper, next to modetest for reading the dGPU's
  # connectors and EDID without a modeset (docs/lixi-dgpu-hdmi-probe.md).
  drm_info = import ./drm-info.nix { inherit (srcPkgs) mkSrcPkg pkgconf; inherit (graphics) meson samurai libdrm;
    inherit (cli) json_c; python3 = cliBase.python3; };
  # The maintainer's headless CLI set (the maintainer's home.packages), from source (./cli).
  # Generic Rust packages on rust199 (./cargo.nix: vendorOf FOD + cargoPkg).
  cargo = import ./cargo.nix {
    rust = rust199; inherit gcc libc world; gate = gate'; gccLib = gcc.lib;
    inherit (srcPkgs.nixChain) cacert; tools = hostfixTools; inherit (cliBase) python3;
  };
  # hostfix: the store tools the cargo builders put first on PATH (NixOS: stdenv's tools are store paths), so a
  # solnix host (no /usr/gnu, no python3, no patch) rebuilds them. cliBase = the cli set without go/cargo (no cycle).
  cliBase = import ./cli { base = srcPkgs; inherit world graphics; goChain = null; cargoPkg = null; };
  hostfixTools = buildEnv { name = "solnix-hostfix-tools"; pathsToLink = [ "/bin" ];
    # bash: rust's `x install` runs install.sh as bare "bash" from PATH (P0 run n: rust-1.98 failed there); NixOS's PATH always has it
    paths = [ seedBuildTools srcPkgs.coreutils srcPkgs.findutils cliBase.gnupatch cliBase.cmake srcPkgs.pkgconf srcPkgs.bash ]; };   # pkgconf: -sys crates' pkg-config
  # GHC 9.10.3 from source, by pkgsrc's 9.8.2 solaris2 bootkit as the seed (./haskell/ghc-9.10.3.nix).
  ghc = import ./haskell/ghc-9.10.3.nix { inherit (srcPkgs) gccWrapper binutils libiconv ncurses bash; inherit world;
    tools = hostfixTools; inherit (cliBase) python3; gmp = cliBase.gmp6; inherit (graphics) libffi;
    autotools = with cliBase; [ autoconf automake libtool gnum4 perl ]; };
  # Hackage packages on ghc (./haskell/haskell-pkg.nix, nixpkgs' generic-builder reduced); versions + hashes as nixpkgs'
  # hackage-packages.nix at the pin. The first leaves of haskellPackages: happy, alex, hscolour.
  hsPkg = import ./haskell/haskell-pkg.nix { inherit ghc world; inherit (srcPkgs) gccWrapper binutils; tools = hostfixTools;
    storeGate = ./store-gate.sh; tsErrnoGate = ./ts-errno-gate.sh; zeroChecksum = ./zero-checksum.sh; pathGate = ./path-gate.sh;
    illumosBin = ./illumos-bin.sh; outHostRefs = ./out-host-refs.sh; };
  # haskell-pkg-dd1.nix's hsPkg, as the shellcheck line below builds it (the same drvs), for ./haskell/hs-tools2.nix
  hsPkgDd1 = import ./haskell/haskell-pkg-dd1.nix { inherit ghc world; inherit (srcPkgs) gccWrapper binutils; tools = hostfixTools;
    storeGate = ./store-gate.sh; tsErrnoGate = ./ts-errno-gate.sh; zeroChecksum = ./zero-checksum.sh; pathGate = ./path-gate.sh;
    illumosBin = ./illumos-bin.sh; outHostRefs = ./out-host-refs.sh; };
  haskellLeaves = rec {
    happy-lib = hsPkg { pname = "happy-lib"; version = "2.1.7"; sha256 = "0sgj004khhy95xlw514s7pl8vk02fmssh3sn7kxgmdgjlg2b49gn";
      check = ''ls "$out"/lib/ghc-*/lib/package.conf.d/happy-lib-2.1.7-*.conf''; };
    happy = hsPkg { pname = "happy"; version = "2.1.7"; sha256 = "0aky5m9r3420h88ghq0qf9ck09g8ysr1aqlgb531vlc2n050yfcy";
      hsDeps = [ happy-lib ]; check = ''"$out/bin/happy" --version | grep -q "Happy Version 2.1.7"''; };
    alex = hsPkg { pname = "alex"; version = "3.5.4.2"; sha256 = "06248zzh03ijyaj98a54p1rqgvyl3w1kawsz74q9mig2c34isj6z";
      toolDeps = [ happy ]; check = ''"$out/bin/alex" --version | grep -q "Alex version 3.5.4.2"''; };
    hscolour = hsPkg { pname = "hscolour"; version = "1.25"; sha256 = "0z679khnmb6as1zcdb44n9qjk7in32jpm4ldscpqg7jrapd31kjl";
      check = ''printf 'main = print 1\n' | "$out/bin/HsColour" -tty | grep -q main''; };
  };
  # Go from source: go1.4 (C) -> 1.17 -> 1.20 -> 1.22 -> 1.24 -> 1.26 (./go.nix).
  goChain = import ./go.nix { inherit gcc world; gate = gate'; gccLib = gcc.lib; inherit (srcPkgs.nixChain) cacert;
    tools = hostfixTools; inherit (cliBase) python3; };
  # gtkMeson: desktop/gtk's store meson/samurai/nasm (+ freetype, noto-sans) for cli/c-recipes4.nix's meson recipes (gtk takes cli's
  # python3/cmake/gnupatch, which are outside c-recipes4, so there is no cycle)
  cli = import ./cli { base = srcPkgs; inherit world graphics goChain; inherit (cargo) cargoPkg; inherit (mesaSet) tinymesa;
    gtkMeson = { inherit (gtk) nasm freetype fontconfig gtkTools harfbuzz fribidi glib pcre2 gperf libpng libjpeg-turbo; ftPriv = [ srcPkgs.zlib gtk.libpng srcPkgs.nixChain.brotli srcPkgs.nixChain.bzip2 ]; meson = gtk.meson_1_10; samurai = graphics.samurai; inherit (cosmicData) noto-sans; }; };
  nix234Deps = import ./nix234-deps.nix { inherit (srcPkgs) mkSrcPkg zlib openssl hostTools; inherit (cli) cmake;
    bzip2Bin = cli.bzip2-bin; };
  nix234 = import ./nix234.nix { inherit (srcPkgs) mkSrcPkg nixChain zlib openssl pkgconf hostTools; deps234 = nix234Deps; inherit (cli) cmake gnupatch
    bison flex gtest; meson = gtk.meson_1_10; inherit (graphics) samurai; inherit (gtk) gtkTools; };
  nixd234 = import ./nixd.nix { inherit (srcPkgs) mkSrcPkg pkgconf hostTools nixChain openssl zlib; nix = nix234; deps234 = nix234Deps;
    inherit (srcPkgs.nixChain) nlohmann_json; inherit (cli) cmake gtest python3; meson = gtk.meson_1_10; inherit (graphics) samurai;
    inherit (gtk) gtkTools; llvm = llvmSets.llvmSupportRtti_21; };
  # libtorrent-rasterbar + solnix-torrent, the community seeder's BitTorrent client (./solnix-torrent.nix).
  torrent = import ./solnix-torrent.nix {
    inherit (srcPkgs) mkSrcPkg openssl pkgconf gccWrapper binutils hostTools; inherit (srcPkgs.nixChain) boost; inherit (cli) cmake;
    inherit gcc libc; gate = gate';
  };
  # Desktop apps outside graphics/ (pop-launcher, cosmic-wallpapers): ./desktop, so the COSMIC outs do not move.
  desktop = import ./desktop { inherit (cargo) cargoPkg; inherit graphics; inherit (cli) fd file;
    inherit (srcPkgs) mkSrcPkg bash coreutils gnugrep gnused hostname jq hostTools; inherit hostfixTools world; inherit (cliBase) python3; };
  # The GTK 3 / Wayland stack for Firefox (./desktop/gtk): its own dir, so neither COSMIC nor desktop/ outs move.
  gtk = import ./desktop/gtk { base = srcPkgs; inherit graphics cli; inherit (cosmicData) noto-sans; inherit (cargo) cargoPkg; rust = rust199; inherit world;
    inherit (audio) libpulseaudio; };
  # The desktop applications from the maintainer's nix-config (./apps): Xwayland and the X/Wayland utilities. Its own dir, so no
  # graphics/, cli/ or desktop/gtk/ out moves.
  apps = import ./apps { base = srcPkgs; inherit world graphics cli gtk inputStack; };
  # WebKitGTK 6.0 and the network, image and text libraries under it (./web): its own dir, so no other out moves.
  web = import ./web { base = srcPkgs; inherit world graphics cli gtk apps desktop media; inherit (cargo) cargoPkg; };
  # The ungoogled-chromium port, stage 1 (./desktop/chromium): gn and the pinned sources. Its own dir, so nothing else moves.
  chromium = import ./desktop/chromium { inherit (gtk) ninja; inherit (cli) python3 cmake gnupatch;
    clang-wrapper = llvmPackages_23.clang-wrapper;
    mkSrcPkg = a: srcPkgs.mkSrcPkg (a // { nativeTools = a.nativeTools ++ [ gtk.gtkTools ] ++ srcPkgs.hostTools; });
    browserInputs = let g = graphics; in rec {
      inherit (goChain) goPkg; go = goChain.go_1_26; inherit (cargo) vendorOf;
      inherit (gtk) nodejs gperf nasm; rust = rust199; inherit (mesaSet) bindgen-cli;
      inherit (llvmPackages_23) clang llvm;
      inherit (srcPkgs) coreutils nss gnutar gzip pkgconf; inherit (srcPkgs.nixChain) xz;
      # What chrome links (elfdump NEEDED, measured on the host build) plus gtk3, which ui/gtk loads; pkg-config reads the
      # same set and the build-only ones (wayland-protocols, the headers-only libraries under cairo/pango/harfbuzz).
      deps = [ gtk.glib srcPkgs.nss srcPkgs.nspr gtk.at-spi2-core g.dbus gtk.fontconfig gtk.freetype g.libdrm g.libxkbcommon
        audio.libpulseaudio g.libffi g.mesa gtk.cairo gtk.harfbuzz gtk.pango gtk.gtk3 gtk.gdk-pixbuf g.wayland world ];
      linkDeps = [ g.wayland-protocols g.expat gtk.fribidi gtk.libpng g.pixman gtk.pcre2 srcPkgs.zlib
        srcPkgs.nixChain.bzip2 srcPkgs.nixChain.brotli gtk.libepoxy gtk.libjpeg-turbo ];
      pcPkgs = deps ++ linkDeps; }; };
  # PipeWire + the illumos OSS SPA backend (./audio): its own dir, so no graphics/ or desktop/gtk/ out moves.
  audio = import ./audio { inherit (srcPkgs) mkSrcPkg pkgconf hostTools; inherit world; inherit (graphics) dbus samurai;
    inherit (cli) python3 gnupatch lua5_4 gnum4; inherit (srcPkgs) gettext; inherit (gtk) gtkTools glib; meson = gtk.meson_1_10;
    pcPriv = [ gtk.pcre2 graphics.libffi srcPkgs.zlib ]; libudev = inputStack.libudev-solnix;
    gst = { deps = [ media.gstreamer media.gst-plugins-base gtk.glib ];
      linkDeps = [ gtk.pcre2 graphics.libffi srcPkgs.zlib media.orc graphics.libdrm ]; }; };
  # orc, FFmpeg and GStreamer (./media): its own dir, so no graphics/, cli/, desktop/gtk/, apps/ or audio/ out moves.
  media = import ./media { base = srcPkgs; inherit world graphics cli gtk apps audio web solnix-sandbox; };
  # Snapshot (GNOME's camera) with glycin and gtk4paintablesink (./media/camera.nix): a new file, so no served drv moves.
  camera = import ./media/camera.nix { base = srcPkgs; inherit world graphics cli gtk apps web media audio;
    inherit (cargo) cargoPkg vendorOf; rust = rust199; inherit (srcPkgs) mkSrcPkg;
    mesonTools = [ gtk.meson_1_10 graphics.samurai cli.python3 srcPkgs.pkgconf gtk.gtkTools ] ++ srcPkgs.hostTools;
    pcPriv = [ gtk.pcre2 graphics.libffi srcPkgs.zlib gtk.libpng gtk.libjpeg-turbo srcPkgs.nixChain.bzip2 srcPkgs.nixChain.brotli
      graphics.expat graphics.pixman graphics.libdrm ]; };
  # speech-dispatcher + Pico (./audio/speech.nix): a new file, so no audio/ out moves.
  speech = import ./audio/speech.nix { inherit (srcPkgs) mkSrcPkg pkgconf hostTools gettext; inherit world;
    inherit (cli) python3 gnupatch dotconf popt autoconf automake libtool gnum4 perl; inherit (gtk) glib;
    inherit (audio) libsndfile libpulseaudio; pcPriv = [ gtk.pcre2 graphics.libffi srcPkgs.zlib ]; };
  # LLVM from source, split as nixpkgs' llvmPackages_NN: llvm, clang, lld, lldb, clang-wrapper (./llvm), 23.1.4 and 21.1.8.
  llvmSets = import ./llvm { inherit (srcPkgs) mkSrcPkg hostTools; inherit (cli) cmake python3 gnupatch; inherit (gtk) ninja;
    inherit world gcc ld libc; gate = gate'; };
  inherit (llvmSets) llvmPackages_23 llvmPackages_21;
  # Mesa 26.3.1 (./mesa): one derivation for every x86 driver, as nixpkgs' mesa, plus tinymesa from its tree.
  mesaSet = import ./mesa {
    inherit (srcPkgs) mkSrcPkg pkgconf zlib hostTools; inherit (graphics) expat libffi wayland libdrm;
    tools = import ./graphics/tools.nix { inherit (srcPkgs) mkSrcPkg bash; inherit (cli) python3 gnupatch; };
    wayland-protocols = graphics.wayland-protocols; inherit (cli) python3 gnupatch bison flex gnum4 cmake spirv-tools
    spirv-headers vulkan-headers vulkan-loader glslang; inherit (gtk) ninja cbindgen; llvmPackages = llvmPackages_23;
    rust = rust199; inherit (cargo) cargoPkg; gate = gate'; meson = gtk.meson_1_10; inherit world; };
  llvmPackages = llvmPackages_23;
  nvrun = import ./mesa/nvrun.nix { inherit (graphics) mesa; inherit (srcPkgs) bash coreutils gnused; };
  # COSMIC's fonts and icon themes on store tools only (./desktop/cosmic-data.nix). The host-PATH graphics/cosmic-data.nix is
  # deleted (wave6 rebuilds COSMIC: its fixups = ./. input moves anyway); gtk took its noto-sans 5d35mbxi from there.
  cosmicData = import ./desktop/cosmic-data.nix { fetchurl = import <nix/fetchurl.nix>; tools = hostfixTools; inherit world;
    inherit (cliBase) python3;
    src = repo: sha256: import <nix/fetchurl.nix> {   # = graphics/cosmic.nix's src (same FOD)
      name = "${repo}-epoch-1.5.0.tar.gz"; url = "https://codeload.github.com/pop-os/${repo}/tar.gz/refs/tags/epoch-1.5.0"; inherit sha256; }; };
  # the nix-config's fonts.packages that solnix lacked (./desktop/fonts.nix), on the same store tools
  fontsData = import ./desktop/fonts.nix { tools = hostfixTools; inherit world; inherit (cliBase) python3; inherit (cli) bdftopcf mkfontscale; };
  # COSMIC rust programs on rust199 + graphics (./graphics/cosmic.nix).
  cosmic = import ./graphics/cosmic.nix {
    rust = rust199; inherit gcc libc world; gate = gate'; gccLib = gcc.lib;
    inherit (srcPkgs.nixChain) cacert; inherit graphics; inherit (srcPkgs) openssl;
    tools = hostfixTools; inherit (cliBase) python3;   # store tools (no OI host): unpack via Nix, python3/grep/timeout from the store
    inherit (cli) libx11;   # the in-store libX11 on every cosmic binary's RUNPATH (tiny_xlib's ctor dlopens libX11.so.6); cli not cliBase (cliBase omits it), but libx11's closure carries no go/cargo
    inherit (srcPkgs) bash;   # the shipped wrappers' shebang (not $tools/bin/bash: tools is a build farm)
    libclang = if buildTools == [ ] then null else llvmPackages.clang;   # cosmic-greeter's bindgen; null: /usr/clang/21 on the OI bhost
    pipewire = if buildTools == [ ] then null else audio.pipewire;   # cosmic-settings-daemon's audio server (NixOS: pipewire in buildInputs)
    inherit inputStack;   # tpad4: the real libudev (Settings' Touchpad page) and libinput (cosmic-comp) instead of STUBs
  };

  # ---------------------------------------------------------------------------
  # seedBuildTools -- the DEFAULT build-tool set that lets a BARE solnix system
  # (a solnix host, an EC2 solnix instance; no /usr/gnu, no host gcc/gstrip/gzip/xz)
  # build from-source packages. A buildEnv symlink-farm whose bin/ carries every
  # NAME the mk-src-pkg builder resolves from PATH, aliased to the from-source
  # store tools. See docs/pending/builders-need-store-tools.md.
  #
  # Names the builder resolves from PATH (mk-src-pkg.nix):
  #   tar   -- `tar xf src.tar` (GNU tar auto-decompresses .gz/.xz/.bz2 by
  #            shelling out to gzip/xz/bzip2 ON PATH; illumos SVR4 tar cannot)
  #   grep  -- the build-time-path guard (`grep -rl`)
  #   gmake -- every build script's `gmake -j4`
  #   sed   -- build scripts' `sed -i`
  #   gstrip-- the --strip-debug pass (binutils' GNU strip; SVR4 strip no-ops)
  #   gzip/xz/bzip2 -- GNU tar's decompressor shellouts for each archive type
  # cc/gcc/g++/cpp are NOT here: the builder makes its own wrapper scripts that
  # exec $gcc/bin (the gcc arg, gcc-src.nix), never PATH. ld is the gate's in
  # the system profile; digest is native /usr/bin/digest (always on illumos).
  #
  # NO mk-src-pkg->mk-src-pkg CYCLE: the seed's member tools are built from
  # `seedSrcPkgs`, a base-src.nix instance pinned to buildTools=[] (the OI/bhost
  # bootstrap path), INDEPENDENT of whatever buildTools this world was given. So
  # a system can set buildTools=seedBuildTools for its OWN srcPkgs while the seed
  # itself was bootstrapped the bhost way. (the solnix host's store already holds every one
  # of these from the bhost build; a fresh system substitutes them from cache.)
  #
  # NOT PROVIDED FROM SOURCE (would 127 if a build invoked them):
  #   * bzip2 CLI -- nixChain.bzip2 ships libbz2.so only, no bzip2 binary. Only a
  #     .tar.bz2 source needs it; in this repo that is boost (nix-chain) alone.
  #   * cmake -- no from-source cmake in the mk-src-pkg chain (packages.nix' cmake
  #     is the OI-host mk-userland-pkg path). Only brotli + nlohmann_json (both
  #     nix-chain) call cmake. docs/devtools-in-closure.md tracks both gaps.
  # The seed is COMPLETE for the trivial proof (pkgconf) and the base userland
  # (.tar.gz/.tar.xz sources: the GNU tools, nix minus boost/brotli/json).
  seedSrcPkgs = import ./base-src.nix {
    gate = gate'; libcSlice = libc; inherit world gcc;
    buildTools = [ ];   # bootstrap: always the OI/bhost path, so no self-cycle.
  };

  # alias farm: the one name the mk-src-pkg chain could call that the pkgs do not
  # install under that name. gnutar installs `tar`; the builder uses bare `tar`,
  # but build scripts and docs also name `gnutar`, so expose both. (gmake/make,
  # xz/xzcat, grep, sed, gzip, gstrip are already the installed names.)
  seedTarAlias = derivation {
    name = "seed-tar-alias"; pname = "seed-tar-alias"; system = "x86_64-solaris";
    gnutar = seedSrcPkgs.gnutar;
    builder = "/usr/bin/bash";
    PATH = "/usr/bin";
    args = [ "-c" ''
      set -eu; mkdir -p "$out/bin"
      /usr/bin/ln -s "$gnutar/bin/tar" "$out/bin/gnutar"
    '' ];
  };

  # In an instance given buildTools (the system instance: lib/host-pkgs.nix passes the seed instance's seedBuildTools), the
  # seed farm IS that one: hostfixTools and gcc15's tools must not build a second seed chain here (with this instance's gcc
  # it would be a different, host-PATH copy). Only the seed instance (buildTools = [ ]) builds it. NixOS: stage N's build
  # tools are stage N-1's outputs.
  seedBuildTools = if buildTools != [ ] then builtins.head buildTools else seedBuildTools';
  seedBuildTools' = buildEnv0 {
    name = "solnix-seed-build-tools";
    paths = [
      seedSrcPkgs.gnumake    # make, gmake
      seedSrcPkgs.gnutar     # tar
      seedSrcPkgs.gnugrep    # grep
      seedSrcPkgs.gnused     # sed
      seedSrcPkgs.gzip       # gzip, gunzip, zcat
      seedSrcPkgs.binutils   # gstrip, gas, gar, gnm, gobjdump, greadelf, as
      seedSrcPkgs.nixChain.xz # xz, xzcat
      seedTarAlias           # gnutar -> tar
    ];
    pathsToLink = [ "/bin" ];
  };

  # The whole gate userland, relocated into the store (./mk-proto-world.nix).
  # deps: nspr + nss for the gate's LDAP client stack (libldap.so.5), and gcc.lib
  # for the gate's few C++ objects (make, audioconvert, libfru*, libsun_fc, the
  # NIS yp servers), which NEED libstdc++.so.6 + libgcc_s.so.1.
  # The seed instance (buildTools = [ ]) keeps wave6's world builder (./seed-world, frozen): the seed rows link its world and
  # build only on an OI host, so a stdenv change must not move them (nixpkgs bootstrap-tools; ./aarch64/seed-main).
  world = import (if buildTools == [ ] then ./seed-world/mk-proto-world.nix else ./mk-proto-world.nix) ({
    gate = gate'; libcSlice = libc;
    sharedLibs = [ srcPkgs.libcExtra ];
    deps = [ srcPkgs.zlib srcPkgs.libxml2 srcPkgs.nspr srcPkgs.nss gcc.lib ];
    fixups = true;   # both worlds: the seed world's out is published too (hosts substitute it), so it passes the content gate (wave6t)
  } // (if buildTools == [ ] then { } else {
    # the system world keeps illumos's system/library/iconv/utf-8 converters; the rest is world.iconv (i18n.iconv.extra)
    iconvKeep = ./data/iconv-utf-8.list;
  }));

  # The boot-time set: what must run before the shared /nix is mounted (init,
  # the shell inittab uses, zfs to mount /nix, and autopush, which must run
  # before anything opens the console or the console never gets ldterm). Lives
  # as real files at these store paths inside each generation's BE
  # (docs/design-nix-managed-base.md).
  early = import ./mk-proto-slice.nix {
    gate = gate'; name = "illumos-early";
    deps = [ libc rtld srcPkgs.zlib srcPkgs.libxml2 ];
    bins = [ "sbin/init" "sbin/sh" "sbin/zfs" "sbin/mount" "sbin/autopush" ];
    allowUnresolved = [ ];
  };

  # stock: the gate's /etc and /var as shipped (mutable state templates that
  # install-be lays into a fresh BE, like a pkg(5) install would), made fit for the
  # store (scripts/publish-gate.sh) in three ways:
  #   * the SVR4 compatibility links (etc/cron -> ../usr/sbin/cron, ...) point into the
  #     live tree, so they only resolve in a laid BE: they are dropped here, and
  #     install-be.sh and zone-install.sh create them from $out/compat-links.tsv (a copy
  #     of ./data/stock-links.tsv).  The build fails if the gate's set and that list differ.
  #   * a #! naming /sbin/sh or /bin/ksh becomes /usr/bin/env sh|ksh.  These files are
  #     copied into the BE as mutable /etc and kept across generations, so a store path
  #     there would outlive its world; env finds the live ksh93 through PATH.
  #   * etc/default/login loses its PATH and SUPATH lines (install-be writes them) and
  #     the commented examples naming /usr/gnu/bin, as etc/skel/.profile does.
  #   * the etc/fs/<fstype>/mount helpers are ELF with RUNPATH /usr/gcc/10/lib: they are
  #     relocated onto the world's flat lib dirs (the RUNPATH mk-proto-world gives every
  #     world object), and the build fails if ldd binds any of them outside the store.
  stock = import ./mk-stock.nix { gate = gate'; inherit world; links = ./data/stock-links.tsv; };
  # the /etc driver database rendered from the gate's pkg manifests (./data/drivers).
  drivers = builtins.path { path = ./data/drivers; name = "illumos-driver-db"; };

  # pkgs.solnix.iwm-driver -- the Intel AC 7260..9560 wireless kernel module
  # (OpenBSD iwm(4)) + the wpa-pmk userland PMK deriver, built from
  # src/ports/wifi/iwm as a pure derivation (./iwm-driver.nix). Output:
  #   $out/kernel/drv/amd64/iwm   the loadable module
  #   $out/usr/lib/inet/wpa-pmk   the WPA2 PMK deriver (solnix-wifi-join calls it)
  # Only materialised when a config enables hardware.wirelessIwm.attachAtBoot;
  # the module build is a solnix host/EC2-only (illumos toolchain), so no amd64-cross
  # config forces it unless the wifi is actually wanted.
  # store tools for the out-of-gate kernel modules (wave6, gate2 A1): GNU coreutils/findutils/sed/grep/patch, git (git apply of the
  # port patches), and the world's illumos bins (nm elfdump ld mcs ...). Replaces /usr/bin:/usr/sbin:/usr/gnu/bin.
  kmodPath = if buildTools == [ ] then null else builtins.concatStringsSep ":" ((map (p: "${p}/bin")
    [ srcPkgs.coreutils srcPkgs.findutils srcPkgs.gnused srcPkgs.gnugrep cliBase.gnupatch srcPkgs.git ])
    ++ [ "${world}/usr/bin" "${world}/usr/sbin" "${world}/usr/ccs/bin" "${world}/bin" "${world}/sbin" ]);
  kmodGate = if buildTools == [ ] then null else ./path-gate.sh;
  iwm-driver = import ./iwm-driver.nix {
    kmodPath = kmodPath; pathGate = kmodGate;
    gate = gate';
    # the same C/C++ toolchain profile as `solnix-dev` (gcc 14.3.0 + gas + GNU
    # make); built inline here because solnix-dev itself is defined in the output
    # attrset, not this let, so it is not referenceable by name from here.
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
    inherit ld;
  };

  # pkgs.solnix.iwx-driver -- the Intel AX2xx wireless kernel module (OpenBSD
  # iwx(4)) under the giant-lock model, built from src/ports/wifi/iwx as a pure
  # derivation (./iwx-driver.nix). $out/kernel/drv/amd64/iwx. Its gate checks
  # symbol resolution against both the gate proto and kernelNd.
  # BSD fetch(1) (+ libfetch), from FreeBSD source: the last of the maintainer-required CLI set.
  # the gate's bhyve(8), its libcrypto 1.0 NEEDED retargeted to OpenSSL 3 (./bhyve.nix; the world drops the gate's copy)
  bhyve = import ./bhyve.nix { gate = gate'; inherit world; inherit (srcPkgs) openssl; };
  # bhyve's UEFI firmware from illumos/uefi-edk2 source (./bhyve-firmware.nix)
  bhyve-firmware = import ./bhyve-firmware.nix { inherit (srcPkgs) gccWrapper binutils-ld gnumake bash coreutils findutils gnused gnugrep gnutar;
    inherit (gtk) nasm; inherit (cli) gnupatch python3; xz = srcPkgs.nixChain.xz; inherit world; };
  bsdfetch = import ./bsdfetch.nix {
    gate = gate'; libcSlice = libc;
    inherit (srcPkgs) gccWrapper openssl; tools = hostfixTools; inherit (cliBase) perl; inherit world;
  };

  iwx-driver = import ./iwx-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # pkgs.solnix.i915-driver -- the Intel iGPU kernel module (OpenBSD inteldrm +
  # drm via src/drm-port), a pure derivation (./i915-driver.nix) on the
  # iwx-driver pattern: $out/kernel/drv/amd64/i915. Its gate checks symbols
  # against the gate proto and kernelNd and that SIMD appears only inside
  # fpu_kernel_enter/exit sections (src/drm-port/i915/simd-gate.sh).
  i915-driver = import ./i915-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd ld;
    dmabuf = dmabuf-module;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # pkgs.solnix.dmabuf-module -- misc/dmabuf (./dmabuf-module.nix,
  # src/drm-port/dmabuf): the dma-buf slot table i915 and nouveau share, so a
  # PRIME buffer of one is recognised by the other.  Both name it in
  # _depends_on; mkGpuKernel lays it next to i915.
  dmabuf-module = import ./dmabuf-module.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd ld;
    inherit (i915-driver) obsdDrm;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # pkgs.solnix.dmabuf-xtest -- TEST ONLY (./dmabuf-xtest.nix): a misc/dmabuf
  # importer pseudo-driver and prime_xtest, the check of nouveau's PRIME
  # export.  In no system closure; loaded by hand on a test host.
  dmabuf-xtest = import ./dmabuf-xtest.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd ld;
    inherit (i915-driver) obsdDrm;
    dmabuf = dmabuf-module;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # pkgs.solnix.nouveau-driver -- Linux nouveau (GSP-RM) on the drm core i915
  # runs on (./nouveau-driver.nix, src/drm-port/nouveau): kernel/drv/amd64/nouveau,
  # the same pinned OpenBSD tree as i915-driver.  Not laid unless
  # hardware.graphics.nvidia.driver = "nouveau".
  nouveau-driver = import ./nouveau-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd kernelNdSrcPatched ld;
    inherit (i915-driver) obsdDrm;
    dmabuf = dmabuf-module;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake cliBase.gnupatch ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # pkgs.solnix.touchpad-driver -- the X1E Gen 5 touchpad modules, dwiic (LPSS
  # DesignWare I2C) and ihid (HID over I2C, linked under consms with usbms), a
  # pure derivation (./touchpad-driver.nix) on the iwx-driver pattern. Headers
  # the proto lacks (sys/i2c, sys/acpica.h, usbai_private.h) come from
  # kernelNdSrcPatched. hardware.touchpad.i2cHid lays and binds them.
  touchpad-driver = import ./touchpad-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd kernelNdSrcPatched ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # bluetooth-driver: misc/netbt (NetBSD's HCI core), socketmod/sockbt and drv/ubt, the kernel half of
  # Bluetooth phase 1 (./bluetooth-driver.nix, src/ports/bluetooth/kmod); hardware.bluetoothUbt lays them.
  bluetooth-driver = import ./bluetooth-driver.nix {
    inherit kmodPath libc; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # btconfig: btconfig(8) + libbluetooth (NetBSD, vendored unmodified) for the netbt stack, and misc/btfx, the
  # transcript-replay unit its fixture test runs against (./btconfig.nix, src/ports/bluetooth/btconfig, plan P8).
  btconfig = import ./btconfig.nix {
    inherit kmodPath libc; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd ld;
    bluetoothDriver = bluetooth-driver;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # tphkey: ThinkPad HKEY hotkeys (mic-mute, brightness, display, airplane, F9-F12, Fn+PrtSc) as an
  # evdev keyboard (src/ports/tphkey, hardware.thinkpad.hotkeys).
  tphkey-driver = import ./tphkey-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd kernelNdSrcPatched ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # dgputemp: the X1E's dGPU temperature (EC GPUT) as a kstat, for the nvidia thermal guard.
  dgputemp = import ./dgputemp.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd kernelNdSrcPatched ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # ucsi: the UCSI ACPI leaf driver (_HID "USBC000", \_SB.UBTC) that enters
  # DisplayPort alt mode so a USB-C external monitor lights up
  # (src/ports/ucsi, hardware.usbc.dpAltMode).
  ucsi-driver = import ./ucsi-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd kernelNdSrcPatched ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # tbt-nhi: the Thunderbolt/USB4 NHI probe (phase 1), a read-only PCI leaf
  # driver that binds the Maple Ridge NHI (8086,1138), maps BAR0 read-only, and
  # logs SW-CM vs FW-CM at attach (src/thunderbolt, hardware.thunderbolt.probe).
  tbt-nhi-driver = import ./tbt-nhi-driver.nix {
    inherit kmodPath; pathGate = kmodGate;
    gate = gate';
    inherit kernelNd kernelNdSrcPatched ld;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # solnix-rebuild-ng: the Python nixos-rebuild-ng ported to solnix (./solnix-rebuild-ng.nix,
  # src/ports/solnix-rebuild-ng), shipped beside the Bash solnix-rebuild.  Pure stdlib at
  # runtime, so it runs on the native solnix python3 (cliBase.python3, 3.13); gnupatch
  # applies its one solnix delta.  modules/system/activation/default.nix puts it on PATH.
  solnix-rebuild-ng = import ./solnix-rebuild-ng.nix {
    inherit (cliBase) python3 gnupatch;
    inherit (srcPkgs) coreutils gnugrep gnused;
  };

  # wpa-pmk on the system PATH: a bin/-shaped view of iwm-driver's
  # usr/lib/inet/wpa-pmk, so environment.systemPackages puts it at sw/bin ->
  # /usr/bin/wpa-pmk, which the solnix-wifi-join service's PATH finds. (The join
  # script's PATH leads with /usr/lib/inet, the canonical illumos home for this
  # tool, and also carries /usr/bin, which this covers via sw/bin.)
  wpa-pmk = derivation {
    name = "wpa-pmk"; pname = "wpa-pmk";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = if kmodPath == null then "/usr/bin" else kmodPath;
    driver = iwm-driver;
    args = [ "-c" ''
      set -eu
      mkdir -p "$out/bin"
      cp "$driver/usr/lib/inet/wpa-pmk" "$out/bin/wpa-pmk"
      chmod 0555 "$out/bin/wpa-pmk"
    '' ];
  };

  # solnix-cputemp -- the coretemp ksensor reader the live media's temperature
  # line uses (src/live/solnix-cputemp.c): one ioctl per /dev/sensors/temperature/
  # cpu node. Built like wpa-pmk (the solnix-dev gcc), self-test at build time.
  # store tools only, as ./bluetooth (gate A1; wave6v): coreutils/findutils + the world's illumos bins (elfedit/elfdump for
  # zero-checksum.sh via illumos-bin.sh). The seed instance (buildTools = [ ]) keeps /usr/bin.
  solnix-cputemp = let tp = if buildTools == [ ] then "/usr/bin"
    else builtins.concatStringsSep ":" (map (t: "${t}/bin") [ srcPkgs.coreutils srcPkgs.findutils world ]); in derivation {
    name = "solnix-cputemp"; pname = "solnix-cputemp";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = tp;
    src = ../../src/live/solnix-cputemp.c;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
    args = [ "-c" ''
      set -eu
      export PATH="$solnixDev/bin:${tp}"
      ${if buildTools == [ ] then "" else "/usr/bin/bash ${./path-gate.sh}; . ${./illumos-bin.sh}"}
      mkdir -p "$out/bin"
      cp "$src" solnix-cputemp.c; gcc -O2 -Wall -Werror -Wl,-R,${libc}/lib/amd64 -o "$out/bin/solnix-cputemp" solnix-cputemp.c
      "$out/bin/solnix-cputemp" -t || { echo "FATAL: solnix-cputemp self-test failed" >&2; exit 1; }
      : > zc; /usr/bin/bash ${./zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
    '' ];
  };

  # solnix-chvt -- switch virtual consoles (src/live/solnix-chvt.c); the graphical installer media's way back to text.
  # Built like solnix-cputemp. No self-test: a build host's console is not the build's to switch.
  solnix-chvt = let tp = if buildTools == [ ] then "/usr/bin"
    else builtins.concatStringsSep ":" (map (t: "${t}/bin") [ srcPkgs.coreutils srcPkgs.findutils world ]); in derivation {
    name = "solnix-chvt"; pname = "solnix-chvt";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = tp;
    src = ../../src/live/solnix-chvt.c;
    inherit (solnix-cputemp) solnixDev;
    args = [ "-c" ''
      set -eu
      export PATH="$solnixDev/bin:${tp}"
      ${if buildTools == [ ] then "" else "/usr/bin/bash ${./path-gate.sh}; . ${./illumos-bin.sh}"}
      mkdir -p "$out/bin"
      cp "$src" solnix-chvt.c
      gcc -std=c99 -D__EXTENSIONS__ -O2 -Wall -Wextra -Werror -Wl,-R,${libc}/lib/amd64 -o "$out/bin/solnix-chvt" solnix-chvt.c
      : > zc; /usr/bin/bash ${./zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
    '' ];
  };

  # solnix-loudness -- the leveller and limiter LADSPA plugin of services.pipewire.loudness (./audio/solnix-loudness.nix).
  solnix-loudness = import ./audio/solnix-loudness.nix {
    inherit libc world; inherit (srcPkgs) coreutils findutils gnugrep; inherit (cli) ladspa-header;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # libfuse-solnix -- the FUSE 3 low-level API over a loopback NFSv3 server (no FUSE kernel module on illumos).
  libfuse-solnix = import ./libfuse-solnix.nix {
    inherit libc world; inherit (srcPkgs) coreutils findutils gnugrep;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # solnix-sandbox -- the privileges(7) launcher xdg-desktop-portal's validators run under in place of bubblewrap.
  solnix-sandbox = import ./solnix-sandbox.nix {
    inherit libc world; inherit (srcPkgs) coreutils findutils;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # btintelfw + hcitest -- userland Bluetooth tools over ugen (./bluetooth):
  # the Intel firmware loader (FreeBSD iwmbtfw) and NetBSD's netbt HCI core
  # (unit up + inquiry). Each build runs its self-test and negative controls.
  bluetooth = import ./bluetooth {
    gate = gate';
    inherit libc;
    tools = [ srcPkgs.coreutils srcPkgs.findutils world ];
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # libinput on illumos (./input-stack, tpad4): libevdev, mtdev, libinput and solnix's libudev, for ihid's
  # precision-touchpad evdev node. Outside graphics/ so the COSMIC outs do not move until one links them.
  inputStack = import ./input-stack {
    inherit (srcPkgs) mkSrcPkg pkgconf; inherit (graphics) meson samurai; inherit libc world;
    python3 = if buildTools == [ ] then null else cliBase.python3;
    bzip2-bin = if buildTools == [ ] then null else cliBase.bzip2-bin; inherit (srcPkgs) hostTools;
    gate = gate';
    tools = [ srcPkgs.coreutils srcPkgs.findutils world ];
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
  };

  # iwm-firmware -- the proprietary (redistributable) iwlwifi blob + licence
  # (./iwm-firmware.nix), gated on the unfree opt-in. Threaded through here so
  # mkIwmKernel can lay it into the BE kernel tree alongside the module. The
  # acceptFirmwareLicense arg is passed by the config (hardware.wirelessIwm.
  # allowUnfreeFirmware); default false keeps the blob out of any closure that
  # did not opt in.
  iwmFirmware = acceptFirmwareLicense:
    import ./iwm-firmware.nix { inherit acceptFirmwareLicense; };

  # pkgs.solnix.nvidia-oss-modules -- the NVIDIA open GPU kernel modules
  # (nvidia, nvidia_modeset, nvidia_i2c; MIT), built from the pinned upstream
  # tree with its RM source and checked unresolved=0 against kernelNd
  # (./nvidia-oss.nix). Headers come from kernelNdSrcPatched, kernelNd's own patched source.
  # No config installs or binds these: first attach is supervised by hand
  # (nvidia before nvidia_modeset; see X1E-NVIDIA-STATUS.md).
  nvidiaOssArgs = {
    illumosSrc = kernelNdSrcPatched;
    kernel = kernelNd;
    gate = gate';
    solnixDev = null;
    # store tools, as the other out-of-gate modules: gcc 15 (-msave-args), GNU make, binutils-ld (the RM pre-links)
    kmodDev = map (p: "${p}/bin") [ gcc15Wrapper srcPkgs.binutils-ld srcPkgs.gnumake ];
    inherit ld kmodPath; pathGate = kmodGate;
    xz = srcPkgs.nixChain.xz;
  };
  nvidia-oss-modules = (import ./nvidia-oss.nix nvidiaOssArgs).nvidia-oss-modules;
  # nvidiaOssCudaModules -- the same modules plus nvidia_uvm (CUDA UVM, MIT): a
  # hardware opt-in leaf named by no system closure unless the config asks for
  # it.  The modules' kernel must match the running kernel exactly (they link
  # against kernelNd's symbols).
  nvidiaOssCudaModules = (import ./nvidia-oss.nix nvidiaOssArgs).nvidia-oss-cuda-modules;
  # pkgs.solnix.nvidia-drm-driver -- nvidia-drm (MIT) over the OpenBSD drm
  # layer i915 runs on (./nvidia-drm-driver.nix, src/drm-port/nvidia-drm):
  # kernel/drv/amd64/nvidia_drm, card<N>/renderD<128+N> for each GPU NVKMS
  # reports. The same pinned trees as nvidia-oss-modules (rmSrc) and
  # i915-driver (obsdDrm). Not laid unless hardware.graphics.nvidia.drm.
  nvidia-drm-driver = import ./nvidia-drm-driver.nix {
    gate = gate';
    inherit kernelNd ld kmodPath; pathGate = kmodGate;
    nvidiaModules = nvidia-oss-modules;
    inherit (nvidia-oss-modules) rmSrc;
    inherit (i915-driver) obsdDrm;
    kmodDev = map (p: "${p}/bin") [ gcc15Wrapper srcPkgs.binutils srcPkgs.gnumake cliBase.gnupatch ];
  };
  # nvidia-gsp-firmware 615.71.09 (GSP + ucodes for TU10X/GA10X), unfree,
  # redistributable for open-source kernels; gated on the explicit opt-in.
  nvidiaGspFirmware = acceptFirmwareLicense:
    import ./nvidia-gsp-firmware.nix { inherit acceptFirmwareLicense;
      # store tools only: a solnix host has no zstd or /usr/gnu (the seed instance keeps the OI host's)
      tools = if buildTools == [ ] then null else builtins.concatStringsSep ":" ((map (p: "${p}/bin")
        [ srcPkgs.zstd-cli srcPkgs.gnutar srcPkgs.coreutils srcPkgs.gnused srcPkgs.gnugrep srcPkgs.findutils ])
        ++ [ "${world}/usr/bin" ]); };
  # nvidia-linux-userspace allowUnfree -- NVIDIA's Linux 615.71.09 userspace (libcuda, NVML, the Vulkan ICD) as an
  # lx zone overlay, unfree (solnix.zones.<name>.nvidia.enable).  A function, like nvidiaGspFirmware, so the flake's
  # packages set never holds it; the same .run FOD and store tools.
  nvidiaLinuxUserspace = allowUnfree: import ./nvidia-linux-userspace.nix { inherit allowUnfree;
    tools = builtins.concatStringsSep ":" ((map (p: "${p}/bin")
      [ srcPkgs.zstd-cli srcPkgs.gnutar srcPkgs.coreutils srcPkgs.gnused srcPkgs.gnugrep srcPkgs.findutils ])
      ++ [ "${world}/usr/bin" ]); };
  # nvidia-probe -- the open modules' ioctl probe (src/drm-port/nvidia-oss-tools/
  # nvprobe.c): /dev/nvidiactl version + card list, the first /dev/nvidia0 open
  # (RmInitAdapter, GSP boot), root client/device/subdevice, GPU name and
  # temperature. Only the MIT ABI headers of the pinned RM tree (rmSrc).
  # store tools only, as solnix-cputemp (gate A1); the seed instance (buildTools = [ ]) keeps /usr/bin.
  nvidia-probe = let tp = if buildTools == [ ] then "/usr/bin"
    else builtins.concatStringsSep ":" (map (t: "${t}/bin") [ srcPkgs.coreutils srcPkgs.findutils world ]); in derivation {
    name = "nvidia-probe-615.71.09"; pname = "nvidia-probe"; version = "615.71.09";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = tp;
    src = ../../src/drm-port/nvidia-oss-tools/nvprobe.c;
    rm = nvidia-oss-modules.rmSrc;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
    args = [ "-c" ''
      set -eu
      export PATH="$solnixDev/bin:${tp}"
      ${if buildTools == [ ] then "" else "/usr/bin/bash ${./path-gate.sh}; . ${./illumos-bin.sh}"}
      mkdir -p "$out/bin"
      I="-I$rm/kernel-open/common/inc -I$rm/src/common/sdk/nvidia/inc -I$rm/src/nvidia/arch/nvalloc/unix/include -I$rm/src/common/inc"
      cp "$src" nvprobe.c; gcc -O2 -Wall -Werror $I -Wl,-R,${libc}/lib/amd64 -o "$out/bin/nvidia-probe" nvprobe.c
      # nvidia-probe is a RUNTIME tool; its result depends on the GPU, so the build
      # must not run it.  illumos nix is unsandboxed (sandbox=false, no mount
      # namespaces), so on a host with the dGPU and the driver loaded (lixi) the
      # probe would succeed at build time, and on a GPU-less builder it would fail:
      # gating the build on either makes the derivation non-hermetic (its output
      # would depend on the build host's hardware).  Build the binary and stop.
      : > zc; /usr/bin/bash ${./zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
    '' ];
  };
  # hold-dgpu -- hold the nouveau dGPU attached for a deliberate test
  # (src/drm-port/nvidia-oss-tools/hold-dgpu.c): open /dev/dri/card1, issue
  # one attach-triggering ioctl (drmGetVersion -> DRM_IOCTL_VERSION, which
  # nouveau_il_live promotes, powering the GPU on and binding nouveau), and
  # hold the fd so the 5 s idle sweep (N5) leaves it attached, until a
  # timeout or a signal.  It prevents only the IDLE park; the thermal guard
  # (modules/config/nvidia-guard.sh) keeps sampling and can still cold-park
  # on a fault.  Links the shared libdrm (graphics.libdrm, whose Linux _IOC
  # encoding the nouveau port decodes).  A runtime tool: the build compiles
  # and stops (no GPU on a builder), as nvidia-probe.  store tools only;
  # the seed instance (buildTools = [ ]) keeps /usr/bin.
  hold-dgpu = let tp = if buildTools == [ ] then "/usr/bin"
    else builtins.concatStringsSep ":" (map (t: "${t}/bin") [ srcPkgs.coreutils srcPkgs.findutils world ]); in derivation {
    name = "hold-dgpu-1"; pname = "hold-dgpu"; version = "1";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = tp;
    src = ../../src/drm-port/nvidia-oss-tools/hold-dgpu.c;
    libdrm = graphics.libdrm;
    solnixDev = buildEnv {
      name = "solnix-dev";
      paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
      pathsToLink = [ "/bin" "/share/man" ];
    };
    args = [ "-c" ''
      set -eu
      export PATH="$solnixDev/bin:${tp}"
      ${if buildTools == [ ] then "" else "/usr/bin/bash ${./path-gate.sh}; . ${./illumos-bin.sh}"}
      mkdir -p "$out/bin"
      cp "$src" hold-dgpu.c
      gcc -O2 -Wall -Werror -D__EXTENSIONS__ -I"$libdrm/include" -I"$libdrm/include/libdrm" -o "$out/bin/hold-dgpu" hold-dgpu.c \
        -L"$libdrm/lib/amd64" -ldrm -Wl,-R,"$libdrm/lib/amd64" -Wl,-R,${libc}/lib/amd64
      # -h prints the usage (no GPU touched), so the build can prove the
      # binary runs and links.  A runtime attach needs the dGPU, so stop here.
      "$out/bin/hold-dgpu" -h 2>&1 | grep -q 'hold the nouveau dGPU' || { echo "FATAL: hold-dgpu -h" >&2; exit 1; }
      /usr/bin/elfdump -d "$out/bin/hold-dgpu" | grep -q 'NEEDED.*libdrm.so.2' || { echo "FATAL: hold-dgpu does not link libdrm.so.2" >&2; exit 1; }
      : > zc; /usr/bin/bash ${./zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
    '' ];
  };
  # mkNvidiaBootDb base -- `base` with the devlink.tab lines of the nvidia
  # module's /dev names (kernel-illumos/devlink.tab without nvidia_uvm, which
  # is not built). The majors and the alias come from mkDriversDbWith.
  mkNvidiaBootDb = base: derivation {
    name = "illumos-driver-db-nvidia";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin";
    inherit base;
    tab = "${nvidia-oss-modules}/share/nvidia-oss/devlink.tab";
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"; cp "$base"/* "$out"/; chmod u+w "$out"/*
      grep -v nvidia_uvm "$tab" | while IFS= read -r l; do
        grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
      done
      grep -q 'type=ddi_pseudo:nvidia	' "$out/devlink.tab.add" || { echo "FATAL: nvidia devlink" >&2; exit 1; }
    '' ];
  };
  # mkNvidiaUvmDb base -- `base` (mkNvidiaBootDb's) plus the nvidia_uvm
  # devlink.tab lines mkNvidiaBootDb leaves out (/dev/nvidia-uvm and
  # nvidia-uvm-tools), for hardware.graphics.nvidia.uvm.  The major and the
  # minor_perm line come from mkDriversDbWith.
  mkNvidiaUvmDb = base: derivation {
    name = "illumos-driver-db-nvidia-uvm";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin";
    inherit base;
    tab = "${nvidia-oss-modules}/share/nvidia-oss/devlink.tab";
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"; cp "$base"/* "$out"/; chmod u+w "$out"/*
      grep nvidia_uvm "$tab" | while IFS= read -r l; do
        grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
      done
      [ "$(grep -c 'name=nvidia_uvm;' "$out/devlink.tab.add")" = 2 ] || { echo "FATAL: nvidia_uvm devlink lines" >&2; exit 1; }
      grep -q '^nvidia_uvm ' "$out/name_to_major" || { echo "FATAL: no nvidia_uvm major" >&2; exit 1; }
    '' ];
  };
  # mkNvidiaBootKernel base gsp -- `base` (mkGpuKernel's tree with the nvidia
  # modules) plus what an nvidia bound at boot needs:
  #   kernel/drv/nvidia.conf  the pseudo node (/dev/nvidiactl) and
  #       NVreg_GpuInitOnProbe=0: attach maps the BARs and makes /dev/nvidia0
  #       but leaves RmInitAdapter (GSP boot) to the first open, which a
  #       service runs after the dump device is up (graphics-gpu.nix);
  #   kernel/drv/tzmon.conf   solnix-dgpu-off=0 WITHOUT rtd3: tzmon's
  #       boot-time dGPU power-off (scripts/patches/0005) acts on every
  #       unattached dGPU, bound or not, and would cut the GPU's power before
  #       nvidia attaches. With rtd3 tzmon keeps it: the GPU is off from ~2 s
  #       after the kernel banner, and nvidia attaches later, when
  #       site/solnix-nvidia opens nvidia@0:nvidia-poweron (the cold attach,
  #       nvidia-oss patches/0003), which powers it on, restores and checks
  #       its BARs, and onlines it;
  #   kernel/misc/amd64/dgputemp  the EC dGPU-temperature kstat the thermal
  #       guard reads (pkgs.solnix.dgputemp);
  #   usr/kernel/firmware/nvidia/<v>/  the GSP firmware (85 MB for GA10X). It
  #       is on the module path (firmware_open -> kobj_open_path) but not in
  #       the boot_archive's filelist, which a kernel/ copy would grow by that.
  # modeset = true (hardware.graphics.nvidia.modeset) adds nvidia_modeset.conf,
  # the pseudo node site/solnix-nvidia configures after RM init (nvidia_modeset
  # refuses to load before it). drm = true (hardware.graphics.nvidia.drm, needs
  # modeset) adds kernel/drv/amd64/nvidia_drm and nvidia_drm.conf; its attach
  # uses no GPU. Both false: the drv is the same as before the flags existed.
  mkNvidiaBootKernel = base: gsp: { rtd3 ? false, modeset ? false, drm ? false }: let
    msLay = ''
      cp "$nvmods/share/nvidia-oss/nvidia_modeset.conf" "$out/kernel/drv/nvidia_modeset.conf"
      chmod 0444 "$out/kernel/drv/nvidia_modeset.conf"
      grep -q '^name="nvidia_modeset" parent="pseudo"' "$out/kernel/drv/nvidia_modeset.conf" \
        || { echo "FATAL: nvidia_modeset pseudo node line" >&2; exit 1; }
    '';
    drmLay = ''
      cp "$nvdrm/kernel/drv/amd64/nvidia_drm" "$out/kernel/drv/amd64/nvidia_drm"
      cp "$nvdrm/share/nvidia-drm/nvidia_drm.conf" "$out/kernel/drv/nvidia_drm.conf"
      chmod 0555 "$out/kernel/drv/amd64/nvidia_drm"; chmod 0444 "$out/kernel/drv/nvidia_drm.conf"
      grep -q '^name="nvidia_drm" parent="pseudo"' "$out/kernel/drv/nvidia_drm.conf" \
        || { echo "FATAL: nvidia_drm pseudo node line" >&2; exit 1; }
    '';
  in derivation ({
    name = "illumos-kernel-nvidia";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base gsp dgputemp;
    args = [ "-c" (''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/tzmon.conf" "$out/kernel/misc" "$out/kernel/misc/amd64" "$out/usr" "$out/usr/kernel"; do
        [ -e "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      [ -f "$out/kernel/drv/tzmon.conf" ] || { echo "FATAL: no kernel/drv/tzmon.conf in the base tree" >&2; exit 1; }
      mkdir -p "$out/usr/kernel/firmware"
      cp -R "$gsp/kernel/firmware/nvidia" "$out/usr/kernel/firmware/"
      cp "$dgputemp/kernel/misc/amd64/dgputemp" "$out/kernel/misc/amd64/dgputemp"
      printf '%s\n' '# solnix: the control node, and RM init deferred to the first open (graphics-gpu.nix)' \
        'name="nvidia" parent="pseudo" instance=0;' 'NVreg_GpuInitOnProbe=0;'${if rtd3 then
          " '# runtime D3cold (coarse); no autodetach: a detach powers the GPU on and leaves it on' 'NVreg_DynamicPowerManagement=1;' 'ddi-no-autodetach=1;'"
          else ""} > "$out/kernel/drv/nvidia.conf"
      grep -q '^solnix-dgpu-off' "$out/kernel/drv/tzmon.conf" && { echo "FATAL: tzmon.conf already sets solnix-dgpu-off" >&2; exit 1; }
      ${if rtd3 then "# rtd3: tzmon keeps its boot-time dGPU power-off; nvidia attaches cold, nvidia-oss patches/0003"
        else "printf '%s\\n' '# solnix: nvidia drives the dGPU; no boot-time power-off' 'solnix-dgpu-off=0;' >> \"$out/kernel/drv/tzmon.conf\""}
      chmod 0444 "$out/kernel/drv/nvidia.conf" "$out/kernel/drv/tzmon.conf"
      [ -e "$out/kernel/drv/amd64/nvidia" ] || { echo "FATAL: no nvidia module in the base tree" >&2; exit 1; }
      for m in nvidia_modeset nvidia_i2c; do
        [ ! -e "$out/kernel/drv/$m.conf" ] || { echo "FATAL: $m.conf would attach $m at boot" >&2; exit 1; }
      done
      [ ! -e "$out/kernel/firmware/nvidia" ] && [ -s "$out/usr/kernel/firmware/nvidia/615.71.09/gsp_ga10x.bin" ] \
        || { echo "FATAL: GSP firmware not in usr/kernel only" >&2; exit 1; }
    '' + (if modeset || drm then msLay else "") + (if drm then drmLay else "")) ];
  } // (if modeset || drm then { nvmods = nvidia-oss-modules; } else { })
    // (if drm then { nvdrm = nvidia-drm-driver; } else { }));
  # mkNouveauBootKernel base { firmware; cardBase; pr3; modeset; } -- `base`
  # (mkGpuKernel's tree, i915 laid, no nvidia) plus what a BE that binds nouveau
  # to the dGPU needs (hardware.graphics.nvidia.driver = "nouveau",
  # graphics-gpu.nix):
  #   kernel/drv/amd64/nouveau  pkgs.solnix.nouveau-driver's module;
  #   kernel/drv/nouveau.conf   rendered here, as nvidia.conf is: drm-card-base
  #       (1 where i915 is card0: card1 + renderD129), modeset (2 headless, the
  #       safe default: the render node and accel for NVK, never the display
  #       engine, since the dGPU drives no panel on these laptops; 1 full KMS,
  #       for a supervised boot-once BE that drives the dGPU's own HDMI/DP port,
  #       docs/lixi-dgpu-hdmi-probe.md), runpm=1 (N5: D3hot from the attach to
  #       the first open, and 5 s after the last close), ddi-forceattach=1 (the
  #       attach 2 s after the banner, and no auto-unload that would leave the
  #       GPU in D0 with no driver), pr3;
  #   kernel/drv/tzmon.conf     pr3 = 0 (D3hot BE): solnix-dgpu-off=0, tzmon's
  #       boot-time dGPU cut is opted out, nouveau parks the slot itself; the
  #       cut would leave the GPU's config space reading all 1s and nouveau's
  #       attach reads it (gpu7 PLAN section 4, stage 2 step 3).  pr3 != 0
  #       (the _PR3 cold-attach BE): tzmon KEEPS its boot cut (no
  #       solnix-dgpu-off=0), as the nvidia rtd3 BE does, so the GPU is off at
  #       boot and site/solnix-nouveau-up cold-attaches it later;
  #   kernel/misc/amd64/dgputemp  the EC sensor the thermal guard reads;
  #   usr/kernel/firmware/drm/nvidia/  nouveau-firmware (GA102 + the GA103
  #       links, 61 MB of GSP-RM), on the module path that obsd-compat's
  #       loadfirmware opens (firmware_open "drm") but out of the boot_archive.
  # The module must carry gpu7's D3hot park (its nouveau.conf names
  # ddi-forceattach): without it the GPU sits in D0 with no driver from POST
  # to the first open, the case that went 53 -> 94 C in ten minutes.
  mkNouveauBootKernel = base: { firmware, cardBase ? 1, pr3 ? 0, modeset ? 2 }:
    assert builtins.elem modeset [ 1 2 ];
    derivation {
    name = "illumos-kernel-nouveau";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base firmware dgputemp;
    nv = nouveau-driver;
    conf = builtins.concatStringsSep "\n" [
      "# solnix: rendered by mkNouveauBootKernel (hardware.graphics.nvidia.driver = \"nouveau\")"
      # The pseudo node (as nvidia.conf has it): nouveau attaches even when tzmon cut the PCI slot at
      # boot, giving the /devices/pseudo/nouveau@0:nouveau-poweron minor whose open runs the _PR3 cold
      # attach.  Without this line the pseudo node never attaches, the poweron minor is absent, and
      # solnix-nouveau-up fails (seen on lixi: 'no /devices/pseudo/nouveau@0:nouveau-poweron').
      "name=\"nouveau\" parent=\"pseudo\" instance=0;"
      "drm-card-base=${toString cardBase};" "modeset=${toString modeset};" "selftest=0;" "runpm=1;" "ddi-forceattach=1;" "pr3=${toString pr3};" ""
    ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64" "$out/kernel/drv/tzmon.conf" \
               "$out/kernel/misc" "$out/kernel/misc/amd64" "$out/usr" "$out/usr/kernel"; do
        [ -e "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      [ -f "$out/kernel/drv/tzmon.conf" ] || { echo "FATAL: no kernel/drv/tzmon.conf in the base tree" >&2; exit 1; }
      [ ! -e "$out/kernel/drv/amd64/nvidia" ] || { echo "FATAL: the nvidia module in a nouveau BE" >&2; exit 1; }
      grep -q '^ddi-forceattach=1;' "$nv/share/nouveau/nouveau.conf" \
        || { echo "FATAL: this nouveau-driver has no boot-time D3hot park (gpu7): it would leave the GPU in D0" >&2; exit 1; }
      cp "$nv/kernel/drv/amd64/nouveau" "$out/kernel/drv/amd64/nouveau"
      chmod 0555 "$out/kernel/drv/amd64/nouveau"
      printf "$conf" > "$out/kernel/drv/nouveau.conf"
      cp "$dgputemp/kernel/misc/amd64/dgputemp" "$out/kernel/misc/amd64/dgputemp"
      grep -q '^solnix-dgpu-off' "$out/kernel/drv/tzmon.conf" && { echo "FATAL: tzmon.conf already sets solnix-dgpu-off" >&2; exit 1; }
      ${if pr3 == 0 then "printf '%s\\n' '# solnix: nouveau drives the dGPU and parks it itself; no boot-time power-off' 'solnix-dgpu-off=0;' >> \"$out/kernel/drv/tzmon.conf\""
        else "# pr3: tzmon keeps its boot-time dGPU cut; nouveau cold-attaches later (src/drm-port/dgpu-pr3, site/solnix-nouveau-up)"}
      chmod 0444 "$out/kernel/drv/nouveau.conf" "$out/kernel/drv/tzmon.conf"
      mkdir -p "$out/usr/kernel/firmware/drm"
      # tar, not cp -R (which follows the GA103 links and copies 61 MB of GSP-RM twice)
      ( cd "$firmware/kernel/firmware/drm" && tar cf - . ) | ( cd "$out/usr/kernel/firmware/drm" && tar xf - )
      [ -h "$out/usr/kernel/firmware/drm/nvidia/ga103/gsp" ] || { echo "FATAL: the GA103 gsp link was not kept" >&2; exit 1; }
      [ ! -e "$out/kernel/firmware/drm/nvidia" ] && [ -s "$out/usr/kernel/firmware/drm/nvidia/ga103/gsp/gsp-570.144.bin" ] \
        || { echo "FATAL: nouveau firmware not in usr/kernel only, or no GA103 GSP link" >&2; exit 1; }
      grep -qx 'drm-card-base=${toString cardBase};' "$out/kernel/drv/nouveau.conf" || { echo "FATAL: nouveau.conf" >&2; exit 1; }
    '' ];
  };
  # i915-firmware (DMC + GuC + HuC for Alder Lake-P), unfree, redistributable
  # (linux-firmware LICENSE.i915); gated on the explicit opt-in.
  i915Firmware = acceptFirmwareLicense:
    import ./i915-firmware.nix { inherit acceptFirmwareLicense; };
  # nouveauFirmware true -- linux-firmware's GA102/GA103 images for nouveau (./nouveau-firmware.nix), unfree:
  # a function, as i915Firmware, so no package attr evaluates to the blobs.
  nouveauFirmware = acceptFirmwareLicense:
    import ./nouveau-firmware.nix { inherit acceptFirmwareLicense; };

  # mkIwmDriversDb -- the /etc driver database with the iwm lines merged in, so
  # install-be lays an iwm-aware DB into the BE with NO install-be change (it
  # copies name_to_major/driver_aliases/minor_perm verbatim; the config renders
  # the final DB, the NixOS way). Returns a store path shaped exactly like
  # `drivers` (./data/drivers) with iwm appended:
  #   name_to_major  iwm <N>              N = the LOWEST unused major (NOT a
  #                                       hardcoded 362; computed in the builder
  #                                       as the gate's own gen.py does)
  #   driver_aliases iwm "pciex8086,a370"  the AC 9560 PCI id (STATUS.md)
  #   minor_perm     iwm:* 0666 root sys  and  clone:iwm 0666 root sys
  mkIwmDriversDb = derivation {
    name = "illumos-driver-db-iwm"; pname = "illumos-driver-db-iwm";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    base = drivers;
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      cp "$base"/* "$out"/
      chmod u+w "$out"/name_to_major "$out"/driver_aliases "$out"/minor_perm
      # already present (idempotent)? then nothing to do.
      if awk '{print $1}' "$out/name_to_major" | grep -qx iwm; then
        echo "iwm already in name_to_major" >&2
      else
        # lowest unused major, exactly as data/drivers/gen.py assigns new ones.
        used=$(awk '{print $2}' "$out/name_to_major" | sort -n)
        n=0
        for m in $used; do if [ "$m" = "$n" ]; then n=$((n+1)); fi; done
        # the loop stops at the first gap; keep stepping past contiguous highs.
        while printf '%s\n' $used | grep -qx "$n"; do n=$((n+1)); done
        echo "iwm $n" >> "$out/name_to_major"
        echo "iwm: allocated major $n (lowest free)" >&2
      fi
      grep -q '^iwm ' "$out/driver_aliases" || \
        printf 'iwm "pciex8086,a370"\n' >> "$out/driver_aliases"
      grep -q '^iwm:' "$out/minor_perm" || \
        { printf 'iwm:* 0666 root sys\n'; printf 'clone:iwm 0666 root sys\n'; } >> "$out/minor_perm"
      # sanity: the three lines are present
      awk '{print $1}' "$out/name_to_major" | grep -qx iwm || { echo "FATAL: no iwm major" >&2; exit 1; }
      grep -q '^iwm "pciex8086,a370"' "$out/driver_aliases" || { echo "FATAL: no iwm alias" >&2; exit 1; }
      grep -q '^iwm:\*' "$out/minor_perm" || { echo "FATAL: no iwm minor_perm" >&2; exit 1; }
    '' ];
  };

  # mkIwmDriversDbUnbound -- mkIwmDriversDb without the driver_aliases line:
  # iwm has a major and minor_perm (modload and a runtime `update_drv -a`
  # work) but binds nothing at boot. For installer media
  # (hardware.wirelessIntel.onMedia). A separate derivation so the bound one
  # above stays byte-identical.
  mkIwmDriversDbUnbound = derivation {
    name = "illumos-driver-db-iwm-unbound"; pname = "illumos-driver-db-iwm-unbound";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    base = drivers;
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      cp "$base"/* "$out"/
      chmod u+w "$out"/name_to_major "$out"/driver_aliases "$out"/minor_perm
      if ! awk '{print $1}' "$out/name_to_major" | grep -qx iwm; then
        used=$(awk '{print $2}' "$out/name_to_major" | sort -n)
        n=0
        while printf '%s\n' $used | grep -qx "$n"; do n=$((n+1)); done
        echo "iwm $n" >> "$out/name_to_major"
      fi
      grep -q '^iwm:' "$out/minor_perm" || \
        { printf 'iwm:* 0666 root sys\n'; printf 'clone:iwm 0666 root sys\n'; } >> "$out/minor_perm"
      awk '{print $1}' "$out/name_to_major" | grep -qx iwm || { echo "FATAL: no iwm major" >&2; exit 1; }
      if grep -q '^iwm ' "$out/driver_aliases"; then echo "FATAL: unbound DB has an iwm alias" >&2; exit 1; fi
    '' ];
  };

  # stripSliceRefs -- run after a wrapper tar-copies a kernel slice. The copy
  # keeps the slice's own store path in boot/grub/bin/grub and
  # boot/solaris/bin/symdef (RUNPATH entries naming the slice's EMPTY
  # lib-32/lib-64) and in .slice/runpath.txt, so the wrapper referenced the slice
  # it copied and the kernel shipped twice (measured: +94.5 MB in the installer
  # ramdisk closure, which then failed its size cap). Each hash in $strip is
  # overwritten in place, same length, as nixpkgs' remove-references-to does;
  # the entries named empty dirs, so nothing resolves differently. Nix enforces
  # the result through disallowedReferences. The perl is the store one ($stripPerl, a build input only, and itself a
  # disallowed reference): it was the host /usr/bin/perl, which a solnix host does not have.
  stripPerl = cliBase.perl;
  stripSliceRefs = ''
      for sp in $strip; do
        bh=$(basename "$sp" | cut -c1-32)
        grep -rl "$bh" "$out" 2>/dev/null | while read -r f; do
          [ -h "$f" ] && continue
          chmod u+w "$f" "$(dirname "$f")"
          "$stripPerl/bin/perl" -0777 -pi -e "s/$bh/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/g" "$f"
        done
      done
  '';

  # mkIwmKernel -- the kernel slice with the iwm module and its firmware laid
  # into the kernel tree, so a BE populated from this slice has
  #   kernel/drv/amd64/iwm          the module install-be copies as a real file
  #   kernel/firmware/iwm/iwm-9000-46   the blob loadfirmware() opens
  # install-be copies the whole kernel tree verbatim, so no install-be change is
  # needed. Takes acceptFirmwareLicense so the blob is only pulled on opt-in.
  mkIwmKernel = acceptFirmwareLicense: derivation {
    name = "illumos-kernel-iwm";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    base = slices.kernel;
    module = iwm-driver;
    firmware = iwmFirmware acceptFirmwareLicense;
    strip = [ slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ slices.kernel stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      # copy the base kernel slice, then overlay iwm's module + firmware.
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      # NOT chmod -R: the kernel slice has relative symlinks (e.g.
      # boot/solaris/bin/root_archive) that dangle in this isolated tree, and
      # chmod -R FOLLOWS symlinks -> errors on the broken link (same hazard
      # install-be.sh documents). Make writable only the real dirs we add into,
      # walking the chain (store dirs arrive 0555).
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64" "$out/kernel/firmware"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64" "$out/kernel/firmware/iwm"
      cp "$module/kernel/drv/amd64/iwm" "$out/kernel/drv/amd64/iwm"
      cp "$firmware/kernel/firmware/iwm/"* "$out/kernel/firmware/iwm/"
      chmod 0555 "$out/kernel/drv/amd64/iwm"
      [ -f "$out/kernel/drv/amd64/iwm" ] || { echo "FATAL: iwm module not laid in" >&2; exit 1; }
      [ -f "$out/kernel/firmware/iwm/iwm-9000-46" ] || { echo "FATAL: iwm firmware not laid in" >&2; exit 1; }
      # the base kernel's unix must still be there (we only added files).
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # iwx-firmware -- the AX2xx blobs + licence (./iwx-firmware.nix), gated on
  # the unfree opt-in like iwmFirmware.
  iwxFirmware = acceptFirmwareLicense:
    import ./iwx-firmware.nix { inherit acceptFirmwareLicense; };
  # ibt-firmware -- Intel AX2xx Bluetooth blobs + licence (./ibt-firmware.nix),
  # same unfree opt-in; loaded by btintelfw (docs/design-bluetooth.md).
  ibtFirmware = acceptFirmwareLicense:
    import ./ibt-firmware.nix { inherit acceptFirmwareLicense; };
  # sof-firmware -- the ADL-P audio DSP firmware + DMIC topology (./sof-firmware.nix),
  # BSD-3 + patent grant, so no licence opt-in; audiohd loads it only with sof-enable=1.
  sof-firmware = import ./sof-firmware.nix { };

  # The AX210/AX211 ids iwx claims (src/ports/wifi/iwx/compat/dev/pci/
  # pcidevs.h WL_22500_9..17), in the illumos pciex spelling. 51f0 is the X1E.
  iwxAliases = [ "pciex8086,2725" "pciex8086,2726" "pciex8086,51f0"
    "pciex8086,51f1" "pciex8086,54f0" "pciex8086,7a70" "pciex8086,7af0"
    "pciex8086,7e40" "pciex8086,7f70" ];

  # mkIwxDriversDb base bind -- the /etc driver database with iwx merged in,
  # the mkIwmDriversDb way: name_to_major iwx <lowest free major>, minor_perm
  # iwx:* + clone:iwx, and driver_aliases for iwxAliases ONLY when bind is
  # true. bind = false gives a database that knows the driver (so modload and
  # a runtime `update_drv -a` work) but never attaches it at boot. `base` is
  # the DB to extend (pkgs.solnix.drivers, or mkIwmDriversDb to carry both).
  mkIwxDriversDb = base: bind: derivation {
    name = "illumos-driver-db-iwx${if bind then "-bound" else ""}";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    aliases = if bind then iwxAliases else [ ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      cp "$base"/* "$out"/
      chmod u+w "$out"/name_to_major "$out"/driver_aliases "$out"/minor_perm
      if ! awk '{print $1}' "$out/name_to_major" | grep -qx iwx; then
        used=$(awk '{print $2}' "$out/name_to_major" | sort -n)
        n=0
        while printf '%s\n' $used | grep -qx "$n"; do n=$((n+1)); done
        echo "iwx $n" >> "$out/name_to_major"
        echo "iwx: allocated major $n (lowest free)" >&2
      fi
      for a in $aliases; do
        grep -qx "iwx \"$a\"" "$out/driver_aliases" || printf 'iwx "%s"\n' "$a" >> "$out/driver_aliases"
      done
      grep -q '^iwx:' "$out/minor_perm" || \
        { printf 'iwx:* 0666 root sys\n'; printf 'clone:iwx 0666 root sys\n'; } >> "$out/minor_perm"
      # every major unique, iwx present, aliases exactly as asked
      [ "$(awk '{print $2}' "$out/name_to_major" | sort | uniq -d | wc -l)" -eq 0 ] || { echo "FATAL: duplicate major" >&2; exit 1; }
      awk '{print $1}' "$out/name_to_major" | grep -qx iwx || { echo "FATAL: no iwx major" >&2; exit 1; }
      na=$(grep -c '^iwx ' "$out/driver_aliases" || true)
      want=$(set -- $aliases; echo $#)
      [ "$na" -eq "$want" ] || { echo "FATAL: $na iwx aliases, want $want" >&2; exit 1; }
      grep -q '^iwx:\*' "$out/minor_perm" || { echo "FATAL: no iwx minor_perm" >&2; exit 1; }
    '' ];
  };

  # mkIwxKernel base acceptFirmwareLicense -- `base` (a kernel slice, e.g.
  # slices.kernel or mkIwmKernel) with the iwx module and its firmware laid in:
  #   kernel/drv/amd64/iwx
  #   kernel/firmware/iwx/<name>   where loadfirmware() opens them:
  #     firmware_open("iwx", name) -> "firmware/iwx/<name>" on the module path
  mkIwxKernel = base: acceptFirmwareLicense: derivation {
    name = "illumos-kernel-iwx";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    module = iwx-driver;
    firmware = iwxFirmware acceptFirmwareLicense;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      # NOT chmod -R (it follows the slice's dangling relative symlinks).
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64" "$out/kernel/firmware"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64" "$out/kernel/firmware/iwx"
      cp "$module/kernel/drv/amd64/iwx" "$out/kernel/drv/amd64/iwx"
      cp "$firmware/kernel/firmware/iwx/"* "$out/kernel/firmware/iwx/"
      chmod 0555 "$out/kernel/drv/amd64/iwx"
      [ -f "$out/kernel/drv/amd64/iwx" ] || { echo "FATAL: iwx module not laid in" >&2; exit 1; }
      for f in iwx-so-a0-gf-a0-77 iwx-so-a0-gf-a0.pnvm; do
        [ -f "$out/kernel/firmware/iwx/$f" ] || { echo "FATAL: iwx firmware $f not laid in" >&2; exit 1; }
      done
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };


  # i915Aliases -- the iGPUs hardware.graphics.i915.attachAtBoot binds: the
  # X1E's Alder Lake-P Iris Xe and the X1's Coffee Lake-H UHD 630 (the two the
  # staged attach plan covers, src/drm-port/i915/STAGED-ATTACH-PLAN.md).
  i915Aliases = [ "pciex8086,46a6" "pciex8086,3e9b" ];
  # nvidiaAliases -- the dGPU hardware.graphics.nvidia.attachAtBoot binds: the
  # X1E Gen 5's RTX 3080 Ti Mobile (GA103). One id, not the 319-line
  # nvidia.aliases list: the only NVIDIA GPU this has been tried on.
  nvidiaAliases = [ "pciex10de,2420" ];

  # mkDriversDbWith base drivers -- `base` (a driver DB shaped like `drivers`)
  # with each of `drivers` ({ name; perm; aliases; minorPerms ? [ ]; }) added the mkIwxDriversDb
  # way: name_to_major at the lowest free major, "minor_perm <name>:* <perm>"
  # unless perm is null, then "<name>:<m>" for each of minorPerms ("<minor-glob> <mode> <owner> <group>"),
  # and one driver_aliases line per alias. No aliases =
  # the system knows the driver (modload, a runtime update_drv -a work) but
  # binds it to nothing at boot. minorPerms go AFTER the * line: the kernel tries
  # a driver's named minors before its wildcard (modctl.c dev_minorperm), but
  # devfsadm's getattr takes the LAST line that matches (zfs:zfs, asy:*,cu).
  mkDriversDbWith = base: drivers: derivation {
    name = "illumos-driver-db-gpu";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    spec = builtins.concatStringsSep "\n" (map (d:
      "${d.name}|${if d.perm == null then "" else d.perm}|${builtins.concatStringsSep " " d.aliases}${if d ? minorPerms then "|" + builtins.concatStringsSep ";" d.minorPerms else ""}") drivers);
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      cp "$base"/* "$out"/
      chmod u+w "$out"/name_to_major "$out"/driver_aliases "$out"/minor_perm
      printf '%s\n' "$spec" | while IFS='|' read -r name perm aliases mperms; do
        [ -n "$name" ] || continue
        if ! awk '{print $1}' "$out/name_to_major" | grep -qx "$name"; then
          used=$(awk '{print $2}' "$out/name_to_major" | sort -n)
          n=0
          while printf '%s\n' $used | grep -qx "$n"; do n=$((n+1)); done
          echo "$name $n" >> "$out/name_to_major"
          echo "$name: allocated major $n (lowest free)" >&2
        fi
        [ -z "$perm" ] || grep -q "^$name:" "$out/minor_perm" || printf '%s:* %s\n' "$name" "$perm" >> "$out/minor_perm"
        for a in $aliases; do
          grep -qx "$name \"$a\"" "$out/driver_aliases" || printf '%s "%s"\n' "$name" "$a" >> "$out/driver_aliases"
        done
        na=$(grep -c "^$name " "$out/driver_aliases" || true)
        want=$(set -- $aliases; echo $#)
        [ "$na" -eq "$want" ] || { echo "FATAL: $name has $na aliases, want $want" >&2; exit 1; }
        [ -z "$perm" ] || grep -q "^$name:\*" "$out/minor_perm" || { echo "FATAL: no $name minor_perm" >&2; exit 1; }
        printf '%s\n' "$mperms" | tr ';' '\n' | while read -r m; do
          [ -n "$m" ] || continue
          grep -qxF "$name:$m" "$out/minor_perm" || printf '%s:%s\n' "$name" "$m" >> "$out/minor_perm"
          # after the wildcard line, or devfsadm (last match wins) applies the wildcard's mode
          awk -v w="$name:*" -v l="$name:$m" '$1==w {s=NR} $0==l {p=NR} END {exit !(p && (!s || p > s))}' "$out/minor_perm" \
            || { echo "FATAL: $name:$m is not after $name:*" >&2; exit 1; }
        done
        # DRM minors (DDI_NT_DISPLAY_DRM, "ddi_display:drm") get /dev/dri/<minor>, as OI's
        # drm package adds: devfsadm has no built-in rule for that node type. Type only: a
        # devlink.tab "name=" selects the node name (display), not the driver, and matched
        # nothing on the X1 Extreme Gen 5 (measured; the type-only rule gave card0 + renderD128).
        if [ "$name" = i915 ]; then
          chmod u+w "$out/devlink.tab.add"
          l=$(printf 'type=ddi_display:drm\tdri/\\M0')
          grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
          # The panel backlight (i915_illumos.c): /dev/backlight/intel_backlight/<attr>, solnix's
          # /sys/class/backlight/intel_backlight. World-readable as sysfs; brightness is written by root,
          # or by the console user once logindevperm hands it over (install-be.sh lay_drm_perms).
          l=$(printf 'type=ddi_display:backlight\tbacklight/intel_backlight/\\M0')
          grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
          for m in brightness max_brightness actual_brightness; do
            grep -qxF "i915:$m 0644 root sys" "$out/minor_perm" || printf 'i915:%s 0644 root sys\n' "$m" >> "$out/minor_perm"
          done
        fi
      done
      [ "$(awk '{print $2}' "$out/name_to_major" | sort | uniq -d | wc -l)" -eq 0 ] || { echo "FATAL: duplicate major" >&2; exit 1; }
    '' ];
  };

  # The LPSS I2C controller hardware.touchpad.i2cHid binds dwiic to: the X1E
  # Gen 5's Alder Lake-P I2C0 (8086:51e8), behind which sits the ELAN touchpad.
  touchpadAliases = [ "pci8086,51e8" ];

  # mkTouchpadDriversDb base -- `base` with dwiic (bound to touchpadAliases)
  # and ihid (no alias: it binds by node name to the i2c device the
  # solnix-touchpad SMF one-shot adds) and dacf.conf.add, the dacf(5) rule
  # install-be appends to /etc/dacf.conf: consconfig_dacf pushes usbms on
  # ihid's internal_mouse node and links it under consms, as it does for a USB
  # mouse (hid:internal_mouse). dwiic has no minor_perm line (its nodes belong
  # to i2cnex). ihid's evdev minor ("event", node type ddi_input:evdev, tpad4)
  # is root-only like /dev/kbd and /dev/mouse (seatd opens it for the
  # compositor) and is linked as /dev/input/event<N> by a devlink.tab rule.
  mkTouchpadDriversDb = base: derivation {
    name = "illumos-driver-db-touchpad";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    db = mkDriversDbWith base [
      { name = "dwiic"; perm = null; aliases = touchpadAliases; }
      { name = "ihid"; perm = null; aliases = [ ]; }
    ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"; cp "$db"/* "$out"/; chmod u+w "$out"/*
      for op in post-attach pre-detach; do
        printf 'driver-minorname="ihid:internal_mouse" consconfig_dacf:ms_config %s - pushmod="usbms"\n' $op
      done >> "$out/dacf.conf.add"
      [ "$(grep -c '^driver-minorname="ihid:internal_mouse"' "$out/dacf.conf.add")" -eq 2 ] || { echo "FATAL: dacf rule" >&2; exit 1; }
      grep -q '^ihid:event ' "$out/minor_perm" || echo 'ihid:event 0600 root sys' >> "$out/minor_perm"
      l=$(printf 'type=ddi_input:evdev\tinput/event\\N0')
      touch "$out/devlink.tab.add"
      grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
      [ "$(grep -c '^ihid:event 0600 root sys$' "$out/minor_perm")" -eq 1 ] || { echo "FATAL: ihid minor_perm" >&2; exit 1; }
      [ "$(grep -cxF "$l" "$out/devlink.tab.add")" -eq 1 ] || { echo "FATAL: evdev devlink" >&2; exit 1; }
    '' ];
  };

  # mkTouchpadKernel base -- `base` (a kernel slice) with kernel/drv/amd64/
  # dwiic and ihid laid in, the mkIwxKernel way. No driver.conf: nothing here
  # attaches unless the driver DB binds it.
  mkTouchpadKernel = base: derivation {
    name = "illumos-kernel-touchpad";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    module = touchpad-driver;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel touchpad-driver stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64"
      for m in dwiic ihid; do
        cp "$module/kernel/drv/amd64/$m" "$out/kernel/drv/amd64/$m"; chmod 0555 "$out/kernel/drv/amd64/$m"
        [ ! -e "$out/kernel/drv/$m.conf" ] || { echo "FATAL: $m.conf in the tree" >&2; exit 1; }
      done
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # The USB HID touchscreen + pen usbdigi binds to, by exact id (hardware.touchscreen.usbDigitizer): the
  # Wacom "Pen and multitouch sensor" (X1 Extreme Gen 5). The USB node's compatible list names the id before
  # hid's usbif,class3, so this alias takes the sensor from hid and nothing else.
  usbDigitizerAliases = [ "usb56a,52a3" ];

  # mkUsbdigiDriversDb base -- `base` with usbdigi bound to usbDigitizerAliases. Both of its evdev minors
  # ("event" on the USB node and on /pseudo/usbdigi@255, node type ddi_input:evdev) are root-only like
  # ihid's (seatd opens them for the compositor), and link as /dev/input/event<N> by the devlink.tab rule
  # mkTouchpadDriversDb adds (added here too when absent).
  mkUsbdigiDriversDb = base: derivation {
    name = "illumos-driver-db-usbdigi";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    db = mkDriversDbWith base [ { name = "usbdigi"; perm = null; aliases = usbDigitizerAliases; } ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"; cp "$db"/* "$out"/; chmod u+w "$out"/*
      grep -q '^usbdigi:event ' "$out/minor_perm" || echo 'usbdigi:event 0600 root sys' >> "$out/minor_perm"
      l=$(printf 'type=ddi_input:evdev\tinput/event\\N0')
      touch "$out/devlink.tab.add"
      grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
      [ "$(grep -c '^usbdigi:event 0600 root sys$' "$out/minor_perm")" -eq 1 ] || { echo "FATAL: usbdigi minor_perm" >&2; exit 1; }
      [ "$(grep -cxF "$l" "$out/devlink.tab.add")" -eq 1 ] || { echo "FATAL: evdev devlink" >&2; exit 1; }
    '' ];
  };

  # mkUsbdigiKernel base -- `base` (a kernel slice) with kernel/drv/amd64/usbdigi and kernel/drv/usbdigi.conf
  # (the pen's pseudo node) from touchpad-driver laid in, the mkTphkeyKernel way.
  mkUsbdigiKernel = base: derivation {
    name = "illumos-kernel-usbdigi";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    module = touchpad-driver;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel touchpad-driver stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64"
      [ ! -e "$out/kernel/drv/usbdigi.conf" ] || { echo "FATAL: usbdigi.conf in the tree" >&2; exit 1; }
      cp "$module/kernel/drv/amd64/usbdigi" "$out/kernel/drv/amd64/usbdigi"; chmod 0555 "$out/kernel/drv/amd64/usbdigi"
      cp "$module/kernel/drv/usbdigi.conf" "$out/kernel/drv/usbdigi.conf"; chmod 0444 "$out/kernel/drv/usbdigi.conf"
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # mkTphkeyDriversDb base -- `base` with tphkey (a pseudo driver; tphkey.conf
  # declares its one instance with ddi-forceattach). Its evdev minor ("event",
  # node type ddi_input:evdev) is root-only like ihid's and /dev/kbd (seatd opens
  # it for the compositor), and links as /dev/input/event<N> by the same
  # devlink.tab rule mkTouchpadDriversDb adds (added here too when absent).
  # Its attribute minors (src/ports/tphkey/tphkey_attr.h) are 0644 root, as the
  # sysfs files: the keyboard light as /dev/leds/tpacpi::kbd_backlight/<attr>
  # (Linux /sys/class/leds/tpacpi::kbd_backlight), whose brightness logindevperm
  # hands to the console user (install-be.sh lay_drm_perms), and the charge
  # thresholds as /dev/power_supply/BAT0/<attr>.
  mkTphkeyDriversDb = base: derivation {
    name = "illumos-driver-db-tphkey";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    db = mkDriversDbWith base [ { name = "tphkey"; perm = null; aliases = [ ]; } ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"; cp "$db"/* "$out"/; chmod u+w "$out"/*
      grep -q '^tphkey:event ' "$out/minor_perm" || echo 'tphkey:event 0600 root sys' >> "$out/minor_perm"
      l=$(printf 'type=ddi_input:evdev\tinput/event\\N0')
      touch "$out/devlink.tab.add"
      grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
      [ "$(grep -c '^tphkey:event 0600 root sys$' "$out/minor_perm")" -eq 1 ] || { echo "FATAL: tphkey minor_perm" >&2; exit 1; }
      [ "$(grep -cxF "$l" "$out/devlink.tab.add")" -eq 1 ] || { echo "FATAL: evdev devlink" >&2; exit 1; }
      for m in brightness max_brightness charge_control_start_threshold charge_control_end_threshold; do
        grep -qxF "tphkey:$m 0644 root sys" "$out/minor_perm" || printf 'tphkey:%s 0644 root sys\n' "$m" >> "$out/minor_perm"
      done
      for l in "$(printf 'type=ddi_tphkey:kbd_backlight\tleds/tpacpi::kbd_backlight/\\M0')" \
               "$(printf 'type=ddi_tphkey:battery\tpower_supply/BAT0/\\M0')"; do
        grep -qxF "$l" "$out/devlink.tab.add" || printf '%s\n' "$l" >> "$out/devlink.tab.add"
        [ "$(grep -cxF "$l" "$out/devlink.tab.add")" -eq 1 ] || { echo "FATAL: tphkey attribute devlink" >&2; exit 1; }
      done
      [ "$(grep -c '^tphkey:[a-z_]* 0644 root sys$' "$out/minor_perm")" -eq 4 ] || { echo "FATAL: tphkey attribute minor_perm" >&2; exit 1; }
    '' ];
  };

  # mkTphkeyKernel base -- `base` (a kernel slice) with kernel/drv/amd64/tphkey
  # and kernel/drv/tphkey.conf laid in, the mkTouchpadKernel way. The conf is
  # what attaches it (a pseudo instance; tphkey fails attach on a non-ThinkPad).
  mkTphkeyKernel = base: derivation {
    name = "illumos-kernel-tphkey";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    module = tphkey-driver;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel tphkey-driver stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64"
      [ ! -e "$out/kernel/drv/tphkey.conf" ] || { echo "FATAL: tphkey.conf in the tree" >&2; exit 1; }
      cp "$module/kernel/drv/amd64/tphkey" "$out/kernel/drv/amd64/tphkey"; chmod 0555 "$out/kernel/drv/amd64/tphkey"
      cp "$module/kernel/drv/tphkey.conf" "$out/kernel/drv/tphkey.conf"; chmod 0444 "$out/kernel/drv/tphkey.conf"
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # The UCSI device's ACPI compatible name(s), bound when hardware.usbc.dpAltMode
  # is on.  The firmware device \_SB.UBTC has _HID EisaId("USBC000") and _CID
  # EisaId("PNP0CA0").  acpidev enumerates it (scripts/patches/0049-acpidev-
  # enumerate-usbc-ucsi.patch): acpidev_set_compatible leads the node's
  # "compatible" property with the bare _HID then the _CID, so the node binds on
  # "USBC000" or "PNP0CA0".  Confirm the exact spelling from `prtconf -v` of the
  # usbc node on lixi (docs/usbc-dp-altmode-test.md); a name that matches no node
  # binds nothing and is harmless.
  ucsiAliases = [ "USBC000" "PNP0CA0" ];

  # mkUcsiDriversDb base bound -- `base` with ucsi, bound to ucsiAliases when
  # `bound` (hardware.usbc.dpAltMode).  ucsi makes no minor node (it drives the
  # IOM mux through the ACPI mailbox, not a /dev node), so no minor_perm.
  mkUcsiDriversDb = base: bound:
    mkDriversDbWith base [ { name = "ucsi"; perm = null; aliases = if bound then ucsiAliases else [ ]; } ];

  # mkUcsiKernel base -- `base` (a kernel slice) with kernel/drv/amd64/ucsi and
  # kernel/drv/ucsi.conf laid in, the mkTphkeyKernel way.  The conf carries the
  # ucsi-dp-alt-mode property (set to 1 by mkUcsiKernelDpOn); the DB alias binds
  # it.  On a machine with no USBC000 device ucsi simply never attaches.
  mkUcsiKernel = base: dpOn: derivation {
    name = "illumos-kernel-ucsi";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base dpOn;
    module = ucsi-driver;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel ucsi-driver stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64"
      [ ! -e "$out/kernel/drv/ucsi.conf" ] || { echo "FATAL: ucsi.conf in the tree" >&2; exit 1; }
      cp "$module/kernel/drv/amd64/ucsi" "$out/kernel/drv/amd64/ucsi"; chmod 0555 "$out/kernel/drv/amd64/ucsi"
      # The DP-alt toggle: lay the shipped conf (ucsi-dp-alt-mode=0) or flip it to 1.
      if [ "$dpOn" = 1 ]; then
        sed 's/^ucsi-dp-alt-mode=0;/ucsi-dp-alt-mode=1;/' "$module/kernel/drv/ucsi.conf" > "$out/kernel/drv/ucsi.conf"
        grep -qx 'ucsi-dp-alt-mode=1;' "$out/kernel/drv/ucsi.conf" || { echo "FATAL: ucsi.conf dp toggle" >&2; exit 1; }
      else
        cp "$module/kernel/drv/ucsi.conf" "$out/kernel/drv/ucsi.conf"
      fi
      chmod 0444 "$out/kernel/drv/ucsi.conf"
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # The PCI identity of the Maple Ridge NHI, bound when hardware.thunderbolt.probe
  # is on.  The PCI nexus already enumerates this function (the TB4 controller on
  # lixi, 8086,1138), so a plain driver_aliases line binds the probe to it; no
  # kernel-nd source patch is needed, unlike ucsi's ACPI node.  Confirm the id
  # against `prtconf -v`/`scanpci` of the NHI (docs/design-usb4-thunderbolt-port.md
  # names the device path); an id that matches no node binds nothing and is
  # harmless.
  tbtNhiAliases = [ "pci8086,1138" ];

  # mkTbtNhiDriversDb base bound -- `base` with tbt_nhi, bound to tbtNhiAliases
  # when `bound` (hardware.thunderbolt.probe).  tbt_nhi makes no minor node (it
  # reads one NHI register and logs; it serves no /dev node), so no minor_perm.
  mkTbtNhiDriversDb = base: bound:
    mkDriversDbWith base [ { name = "tbt_nhi"; perm = null; aliases = if bound then tbtNhiAliases else [ ]; } ];

  # mkTbtNhiKernel base -- `base` (a kernel slice) with kernel/drv/amd64/tbt_nhi
  # and kernel/drv/tbt_nhi.conf laid in, the mkUcsiKernel way.  The conf carries
  # only ddi-forceattach=1 (the probe reports once the NHI is present); the DB
  # alias is what binds it.  On a machine with no 8086,1138 tbt_nhi never
  # attaches.
  mkTbtNhiKernel = base: derivation {
    name = "illumos-kernel-tbt-nhi";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    module = tbt-nhi-driver;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel tbt-nhi-driver stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64"
      cp "$module/kernel/drv/amd64/tbt_nhi" "$out/kernel/drv/amd64/tbt_nhi"; chmod 0555 "$out/kernel/drv/amd64/tbt_nhi"
      cp "$module/kernel/drv/tbt_nhi.conf" "$out/kernel/drv/tbt_nhi.conf"; chmod 0444 "$out/kernel/drv/tbt_nhi.conf"
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # The Bluetooth HCI interface hardware.bluetoothUbt.attachAtBoot binds ubt to: interface 0 of the
  # X1E Gen 5's AX211 (8087:0033) only, so usb_mid keeps the device and ugen stays for the firmware
  # loader (docs/bluetooth-phase1-plan.md 3: a class alias would bind interface 1 too).
  bluetoothAliases = [ "usbif8087,33.config1.0" ];

  # mkBluetoothDriversDb base bound -- `base` with ubt, bound to bluetoothAliases when `bound`;
  # else no alias, so modload and a run-time update_drv work and nothing attaches at boot. No
  # minor_perm: ubt makes no minor node (btconfig talks to it through the PF_BLUETOOTH socket,
  # whose sock2path line hardware.bluetoothUbt puts in /etc).
  mkBluetoothDriversDb = base: bound:
    mkDriversDbWith base [ { name = "ubt"; perm = null; aliases = if bound then bluetoothAliases else [ ]; } ];

  # mkBluetoothKernel base -- `base` (a kernel slice) with misc/netbt, socketmod/sockbt and
  # drv/ubt laid in, the mkTouchpadKernel way. No ubt.conf: the DB alias is what binds it.
  mkBluetoothKernel = base: derivation {
    name = "illumos-kernel-bluetooth";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    module = bluetooth-driver;
    strip = [ base slices.kernel ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel bluetooth-driver stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      ${stripSliceRefs}
      for d in misc socketmod drv; do
        for p in "$out" "$out/kernel" "$out/kernel/$d" "$out/kernel/$d/amd64"; do
          [ -d "$p" ] && [ ! -h "$p" ] && chmod u+w "$p" 2>/dev/null || true
        done
        mkdir -p "$out/kernel/$d/amd64"
      done
      for m in misc/netbt socketmod/sockbt drv/ubt; do
        d=''${m%/*}; n=''${m#*/}
        [ ! -e "$out/kernel/$d/amd64/$n" ] || { echo "FATAL: $m already in the base kernel" >&2; exit 1; }
        cp "$module/kernel/$d/amd64/$n" "$out/kernel/$d/amd64/$n"; chmod 0555 "$out/kernel/$d/amd64/$n"
      done
      [ ! -e "$out/kernel/drv/ubt.conf" ] || { echo "FATAL: ubt.conf in the tree" >&2; exit 1; }
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # mkSofKernel base -- `base` with audiohd's DSP microphone path switched on
  # (hardware.audio.sofDmic): kernel/drv/amd64/audiohd replaced by kernelNdSof's
  # (the same kernel plus scripts/patches/0018), the DSP firmware and topology
  # from sof-firmware in kernel/firmware/audiohd, and kernel/drv/audiohd.conf
  # with sof-enable=1.  Only audiohd changes: kernelNdSof is kernelNd's source
  # with one more patch, which touches no header another module includes.
  mkSofKernel = base: derivation {
    name = "illumos-kernel-sof";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    sof = kernelNdSof;
    fw = sof-firmware;
    strip = [ base slices.kernel kernelNdSof ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel kernelNdSof sof-firmware stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64" "$out/kernel/firmware"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      # The base's audiohd must be there (we replace it, never add it), and kernelNdSof's must carry 0018.
      [ -f "$out/kernel/drv/amd64/audiohd" ] || { echo "FATAL: no audiohd in the base tree" >&2; exit 1; }
      grep -q audiohd_sof_attach "$sof/kernel/drv/amd64/audiohd" \
        || { echo "FATAL: kernelNdSof's audiohd lacks the DSP path (0018)" >&2; exit 1; }
      chmod u+w "$out/kernel/drv/amd64/audiohd"
      cp "$sof/kernel/drv/amd64/audiohd" "$out/kernel/drv/amd64/audiohd"
      chmod 0555 "$out/kernel/drv/amd64/audiohd"
      # audiohd.conf: kernelNdSof's file (sof-enable=0), switched on.
      [ -f "$sof/kernel/drv/audiohd.conf" ] || { echo "FATAL: no audiohd.conf in kernelNdSof" >&2; exit 1; }
      [ -e "$out/kernel/drv/audiohd.conf" ] && chmod u+w "$out/kernel/drv/audiohd.conf"
      sed 's/^sof-enable=0;$/sof-enable=1;/' "$sof/kernel/drv/audiohd.conf" > "$out/kernel/drv/audiohd.conf"
      [ "$(grep -c '^sof-enable=' "$out/kernel/drv/audiohd.conf")" = 1 ] \
        && grep -qx 'sof-enable=1;' "$out/kernel/drv/audiohd.conf" \
        || { echo "FATAL: audiohd.conf does not set sof-enable=1 exactly once" >&2; exit 1; }
      chmod 0444 "$out/kernel/drv/audiohd.conf"
      mkdir -p "$out/kernel/firmware/audiohd"
      for f in sof-adl.ri sof-hda-generic-2ch.tplg sof-license; do
        cp "$fw/kernel/firmware/audiohd/$f" "$out/kernel/firmware/audiohd/$f"
        chmod 0444 "$out/kernel/firmware/audiohd/$f"
      done
      ${stripSliceRefs}
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
    '' ];
  };

  # mkNvidiaUvmKernel base -- `base` (mkNvidiaBootKernel's tree) plus
  # kernel/drv/amd64/nvidia_uvm and nvidia_uvm.conf (a pseudo node, no
  # forceattach) from nvidiaOssCudaModules (hardware.graphics.nvidia.uvm).
  # The cuda build compiles nvidia and nvidia_modeset again; they must be the same bytes as
  # the MIT build's, which the BE loads, or nvidia_uvm would link against an
  # RM other than the one running.
  mkNvidiaUvmKernel = base: let uvm = nvidiaOssCudaModules; in derivation {
    name = "illumos-kernel-nvidia-uvm";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base uvm;
    mit = nvidia-oss-modules;
    strip = [ base slices.kernel kernelNdSrcPatched ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel kernelNdSrcPatched kernelNd uvm nvidia-oss-modules stripPerl ];
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      [ -e "$out/kernel/drv/amd64/nvidia" ] || { echo "FATAL: no nvidia module in the base tree" >&2; exit 1; }
      for m in nvidia nvidia_modeset; do
        cmp -s "$uvm/kernel/drv/amd64/$m" "$mit/kernel/drv/amd64/$m" \
          || { echo "FATAL: the cuda build's $m differs from the MIT build's" >&2; exit 1; }
      done
      cp "$uvm/kernel/drv/amd64/nvidia_uvm" "$out/kernel/drv/amd64/nvidia_uvm"
      cp "$uvm/share/nvidia-oss/nvidia_uvm.conf" "$out/kernel/drv/nvidia_uvm.conf"
      grep -q '^name="nvidia_uvm" parent="pseudo"' "$out/kernel/drv/nvidia_uvm.conf" \
        || { echo "FATAL: nvidia_uvm pseudo node line" >&2; exit 1; }
      ${stripSliceRefs}
      chmod 0555 "$out/kernel/drv/amd64/nvidia_uvm"; chmod 0444 "$out/kernel/drv/nvidia_uvm.conf"
    '' ];
  };

  # mkGpuKernel base { nvidia; gspFirmware; } -- `base` (a kernel slice, e.g.
  # mkIwxKernel's) with kernel/drv/amd64/i915 and its misc/dmabuf
  # (kernel/misc/amd64/dmabuf, a _depends_on) laid in, plus nvidia,
  # nvidia_modeset and nvidia_i2c when nvidia = true, plus NVIDIA's GSP
  # firmware (kernel/firmware/nvidia/<version>/) when gspFirmware is the
  # licence-accepted nvidiaGspFirmware. No driver.conf is laid: nvidia.conf
  # and nvidia_i2c.conf declare pseudo children (nvidia_i2c with
  # ddi-forceattach=1) that boot would configure, loading nvidia unasked.
  # The nvidia modules embed __FILE__ paths into kernelNd's patched illumos source
  # (908 MB); they are rewritten like stripSliceRefs so that tree stays out of
  # the closure.
  mkGpuKernel = base: { nvidia ? false, gspFirmware ? null, i915Firmware ? null }: derivation {
    name = "illumos-kernel-gpu";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "/usr/bin:/usr/sbin";
    inherit base;
    i915 = i915-driver;
    dmabuf = dmabuf-module;
    nv = if nvidia then nvidia-oss-modules else "";
    gsp = if gspFirmware == null then "" else gspFirmware;
    ifw = if i915Firmware == null then "" else i915Firmware;
    strip = [ base slices.kernel kernelNdSrcPatched ];
    inherit stripPerl;
    disallowedReferences = [ base slices.kernel kernelNdSrcPatched kernelNd i915-driver dmabuf-module stripPerl ]
      ++ (if nvidia then [ nvidia-oss-modules ] else [ ]);
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      ( cd "$base" && tar cf - . ) | ( cd "$out" && tar xf - )
      # one file per name (an optimised store links identical files; tar keeps that, and the edits below are per name)
      ( cd "$out" && find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done )
      for d in "$out" "$out/kernel" "$out/kernel/drv" "$out/kernel/drv/amd64" "$out/kernel/firmware" \
               "$out/kernel/misc" "$out/kernel/misc/amd64"; do
        [ -d "$d" ] && [ ! -h "$d" ] && chmod u+w "$d" 2>/dev/null || true
      done
      mkdir -p "$out/kernel/drv/amd64"
      mods=i915
      cp "$i915/kernel/drv/amd64/i915" "$out/kernel/drv/amd64/i915"
      mkdir -p "$out/kernel/misc/amd64"
      cp "$dmabuf/kernel/misc/amd64/dmabuf" "$out/kernel/misc/amd64/dmabuf"
      chmod 0555 "$out/kernel/misc/amd64/dmabuf"
      if [ -n "$nv" ]; then
        mods="$mods nvidia nvidia_modeset nvidia_i2c"
        for m in nvidia nvidia_modeset nvidia_i2c; do cp "$nv/kernel/drv/amd64/$m" "$out/kernel/drv/amd64/$m"; done
      fi
      if [ -n "$gsp" ]; then
        mkdir -p "$out/kernel/firmware"
        cp -R "$gsp/kernel/firmware/nvidia" "$out/kernel/firmware/"
      fi
      if [ -n "$ifw" ]; then
        mkdir -p "$out/kernel/firmware/drm"
        cp -R "$ifw/kernel/firmware/drm/i915" "$out/kernel/firmware/drm/"
      fi
      ${stripSliceRefs}
      for m in $mods; do
        chmod 0555 "$out/kernel/drv/amd64/$m"
        [ ! -e "$out/kernel/drv/$m.conf" ] || { echo "FATAL: $m.conf in the tree would attach $m at boot" >&2; exit 1; }
      done
      [ -e "$out/platform/i86pc/kernel/amd64/unix" ] || { echo "FATAL: base kernel clobbered" >&2; exit 1; }
      echo "gpu kernel: $mods''${gsp:+ + GSP firmware}''${ifw:+ + i915 firmware}" >&2
    '' ];
  };

  # worldMan: the gate's base man pages as a doc-only store path (the illumos
  # analog of NixOS delivering man pages through a profile package rather than
  # the kernel/libc closure). mk-proto-world EXCLUDES usr/share/man to keep the
  # runtime closure lean, so the base pages (ls(1), zfs(1M), ...) are not in the
  # installed BE. This slice carries them under $out/share/man so the existing
  # MANPATH=.../sw/share/man finds them once a config adds it to the system
  # profile (modules/config/documentation.nix). It also keeps the gate's
  # etc/man.conf. Copies files OUT of the gate (like `stock`), so it carries NO
  # reference back to the gate -> the toplevel's build-only-closure check still
  # passes. No ELF here, so no RUNPATH/relocation pass is needed.
  worldMan = import ./mk-world-man.nix { gate = gate'; };

  # nix: the shipped Nix (nix.package's default), as nixpkgs' pkgs.nix.  Flake
  # outputs already name it nix (flake.nix's renamed); this makes <nixpkgs> agree.
  nix = srcPkgs.nixChain.nix;

  # nix224 is retired: it was a fetchClosure of a cache path nobody can rebuild
  # bit-for-bit, and the infra team hid it in the 10-05 cache retirement. The
  # shipped Nix is nixSrc (./nix-src.nix, nix.package's default).

  # cached (pkgs.solnix.cached.<pname>) — every wave-built package in the cache
  # (docs/registry/arch-manifest.tsv), exposed as a store-path attr so a config
  # can list `with pkgs.solnix.cached; [ vim curl ... ]` and have each substitute
  # from cache.solnix.io at realise time. See ./cached.nix for the CAVEATS
  # (best-effort pname keying, last-wins on duplicate versions, eval forces a
  # substituter check for absent paths).
  cached = import ./cached.nix { system = "x86_64-solaris"; };

  # starter (pkgs.solnix.starter.<pname>) — the FIRST declarative image's
  # starter set, keyed off docs/registry/real-derivations.tsv (the proven,
  # published, closure-complete real-derivation packages). See ./starter.nix.
  starter = import ./starter.nix { system = "x86_64-solaris"; };
in
{
  inherit libc rtld ld sys base-tools systemPath nix cached starter gcc world early stock drivers kernelNd kernelNdSrcPatched kernelNdSof worldMan;
  inherit gcc15 gcc15Wrapper gcc10;
  inherit ldRelocOrder;
  inherit rustSeedStage rust198 rust1990 rust199 rust1100;
  # nixpkgs' names for the current toolchain.  One derivation has all of them.
  rustc = rust1100; cargo = rust1100; rustfmt = rust1100; clippy = rust1100;
  # seedBuildTools -- the default build-tool set a bare solnix system passes as
  # buildTools so from-source builds resolve gmake/tar/grep/sed/gstrip/gzip/xz
  # from the store (not /usr/gnu). host-pkgs.nix wires it as the default for a
  # system eval; the gate/bhost build keeps buildTools=[] (byte-identical).
  inherit seedBuildTools seedTarAlias;   # seedTarAlias: its row pname seed-tar-alias (flake.nix x86_64-solaris seed rows)
  # the cargo/bsdfetch/COSMIC-data builders' store tool set, a build input of their served rows: exposed so a builder
  # without it can fetch it (recipes.tsv row) instead of declining those rows.
  solnix-hostfix-tools = hostfixTools;
  solnix-gtk-build-tools = gtk.gtkTools;   # a build input of 21 gtk rows; rowed (recipes1 gtk1) so any host can substitute it
  # iwm wifi: the driver module + wpa-pmk (iwm-driver), and the augmentation
  # helpers wireless-iwx.nix uses to render an iwm-aware driver DB and kernel
  # tree when hardware.wirelessIwm.attachAtBoot. mkIwmKernel/iwmFirmware take
  # the unfree opt-in so the blob stays out of any non-opted closure.
  inherit iwm-driver mkIwmDriversDb mkIwmDriversDbUnbound mkIwmKernel iwmFirmware wpa-pmk solnix-cputemp solnix-sandbox
    libfuse-solnix solnix-loudness solnix-chvt;
  # solnix-rebuild-ng: the Python nixos-rebuild-ng port, shipped beside the Bash solnix-rebuild.
  inherit solnix-rebuild-ng;
  # Intel Bluetooth firmware (phase 0, docs/design-bluetooth.md) and the userland tools.
  inherit ibtFirmware sof-firmware;
  inherit (bluetooth) btintelfw hcitest;
  # and the kernel half (netbt, sockbt, ubt) with its driver-DB/kernel helpers (modules/config/bluetooth-ubt.nix).
  inherit bluetooth-driver bluetoothAliases mkBluetoothDriversDb mkBluetoothKernel;
  # btconfig(8) for those units (hardware.bluetoothUbt puts it on PATH).
  inherit btconfig;
  # iwx wifi (AX2xx): module only; mkIwxDriversDb/mkIwxKernel below.
  inherit iwx-driver iwxFirmware iwxAliases mkIwxDriversDb mkIwxKernel;
  inherit nvidia-oss-modules nvidiaOssCudaModules nvidia-drm-driver nvidiaGspFirmware nvidiaLinuxUserspace i915Firmware nvidia-probe nvidiaAliases dgputemp mkNvidiaBootDb mkNvidiaBootKernel;
  # Intel iGPU (i915) and the GPU driver-DB/kernel helpers (modules/config/graphics-gpu.nix).
  inherit i915-driver dmabuf-module dmabuf-xtest i915Aliases mkDriversDbWith mkGpuKernel;
  # nouveau (src/drm-port/nouveau): the module only, bound by nothing yet (hardware.graphics.nvidia.driver).
  inherit nouveau-driver nouveauFirmware mkNouveauBootKernel;
  # tinymesa: NAK from mesa's 26.3.1 tree (./mesa), for tinygrad's NV backend.
  inherit (mesaSet) tinymesa spirv-llvm-translator bindgen-cli;
  # nvrun: a Vulkan app on NVK, its frames shown through the WSI's wl_shm path (docs/gpu-offload-g2.md).
  inherit nvrun;
  # X1E touchpad (dwiic + ihid) and its driver-DB/kernel helpers (modules/config/touchpad-i2c-hid.nix).
  inherit touchpad-driver touchpadAliases mkTouchpadDriversDb mkTouchpadKernel;
  inherit tphkey-driver mkTphkeyDriversDb mkTphkeyKernel;
  inherit ucsi-driver mkUcsiDriversDb mkUcsiKernel ucsiAliases;
  # the Thunderbolt/USB4 NHI probe (tbt_nhi, src/thunderbolt; modules/config/thunderbolt-probe.nix)
  inherit tbt-nhi-driver mkTbtNhiDriversDb mkTbtNhiKernel tbtNhiAliases;
  # its touchscreen + pen (usbdigi, built in touchpad-driver; modules/config/touchscreen-usb-digitizer.nix)
  inherit usbDigitizerAliases mkUsbdigiDriversDb mkUsbdigiKernel;
  inherit mkSofKernel mkNvidiaUvmKernel mkNvidiaUvmDb;
  inherit (inputStack) libudev-solnix libevdev mtdev libinput;

  inherit (srcPkgs) zlib libxml2 openssl openssh bash nspr nss git libcExtra binutils gnumake gccWrapper vi pkgconf;
  inherit (srcPkgs) ncurses less htop top libevent tmux coreutils gnugrep gnused gnutar diffutils jq gettext home-manager xorgproto lndir hostname libiconv;
  findutils = srcPkgs.findutilsFinal;   # the user-facing one (final tools); srcPkgs.findutils is the builders' (base-src.nix)
  inherit (srcPkgs) gzip nano rsync smartmontools tree db1 nvi;
  wget = srcPkgs.wgetWith cli.perl cli.gnupatch;   # pod2man from the store perl (a solnix host has no /usr/bin/pod2man)
  inherit libdrm-tests;
  inherit hold-dgpu drm_info;
  inherit (graphics) meson samurai expat libffi wayland wayland-protocols libdrm mesa
    pixman xkeyboard-config libxkbcommon libdisplay-info seatd dbus hwdata;
  # cosmic-term with its desktop entry, metainfo and hicolor icons, so it is in the launcher. The desktop entry is build.rs's
  # translated target/xdgen one. The metainfo is the res/ template, as cosmic-settings and cosmic-edit ship theirs: xdgen
  # writes its metainfo through xmltree's HashMap attributes, so the attribute order changed between builds (--check, measured).
  # Set here, not in graphics/: that dir is every COSMIC app's fixups input (./.), so an edit there moves them all
  # (measured). buildKey is computed as cargoApp computes it, from the new attrs.
  # appFixups runs cosmic-widen-linux.py on its libcosmic, as for every other COSMIC app. Without it libcosmic's
  # target_os = "linux" gate drops the window's app_id, so the panel and dock can't find the desktop entry and
  # show the default icon. cosmic-apps-src-fixup.py has no cosmic-term arm, so it edits nothing here.
  cosmic-term = let a = removeAttrs cosmic.cosmic-term.drvAttrs [ "buildKey" ] // { appFixups = "cosmic-term";
      install = "app target/xdgen/com.system76.CosmicTerm.desktop; meta res/com.system76.CosmicTerm.metainfo.xml; tree res/icons/hicolor share/icons/hicolor"; };
    in derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); });
  # cosmic-term with iced's wgpu renderer (Vulkan on Mesa anv, wgpu's GLES on Mesa EGL as its fallback) as well as tiny-skia: a
  # separate attr for the CPU-vs-GPU measurement, not the default. ./wgpu-illumos.py adds illumos to wgpu's backend cfg lists
  # (without it Instance::new panics, which is why the default build drops wgpu). wgpu dlopens libvulkan.so.1 (the loader) and
  # libEGL.so.1 (Mesa) by name: both on its RUNPATH. ICED_BACKEND=wgpu,tiny-skia tries wgpu, then tiny-skia.
  cosmic-term-wgpu = let a = removeAttrs cosmic.cosmic-term.drvAttrs [ "buildKey" ] // {
      name = "cosmic-term-wgpu-1.11.0"; pname = "cosmic-term-wgpu"; features = "wayland,dbus-config,wgpu";
      appFixups = "cosmic-term";   # the app_id, as cosmic-term above
      libDirs = "${cosmic.cosmic-term.drvAttrs.libDirs} ${cli.vulkan-loader} ${graphics.mesa}";
      prep = "python3 ${./wgpu-illumos.py} $PWD/vendor";
      wrap = "ICED_BACKEND=wgpu,tiny-skia UMEM_OPTIONS=backend=mmap";
      install = "app target/xdgen/com.system76.CosmicTerm.desktop; meta res/com.system76.CosmicTerm.metainfo.xml; tree res/icons/hicolor share/icons/hicolor; "
        + "grep -q wgpu_hal::vulkan target/release/cosmic-term || { echo 'FATAL: no wgpu Vulkan backend in cosmic-term' >&2; exit 1; }"; };
    in derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); });
  # WezTerm (the GPU-accelerated terminal), built Wayland-only on the Mesa EGL/GL stack.  Its
  # own subdir (graphics/wezterm) so a WezTerm edit does not move the COSMIC outputs.  See
  # that dir's wezterm.nix and the sibling scripts for the X11-free-platform handling.
  wezterm = import ./graphics/wezterm/wezterm.nix {
    rust = rust199; inherit gcc libc world; gate = gate'; gccLib = gcc.lib;
    inherit (srcPkgs.nixChain) cacert; inherit graphics gtk; inherit (srcPkgs) openssl;
    tools = hostfixTools; inherit (cliBase) python3; inherit (srcPkgs) bash;
  };
  # Zed (zed-editor 1.25.3, the Rust GUI editor), built Wayland-only on the Mesa wgpu/Vulkan
  # stack (gpui_wgpu over wgpu 30, the same path cosmic-term-wgpu proved).  Its own subdir
  # (graphics/zed) so a Zed edit does not move the COSMIC or WezTerm outputs.  See that dir's
  # zed.nix and the sibling scripts for the X11-free / wgpu-illumos / no-webrtc handling.
  zed-editor = import ./graphics/zed/zed.nix {
    rust = rust199; inherit gcc libc world; gate = gate'; gccLib = gcc.lib;
    inherit (srcPkgs.nixChain) cacert; inherit graphics gtk; inherit (srcPkgs) openssl;
    inherit (cli) vulkan-loader; inherit (graphics) mesa;
    tools = hostfixTools; inherit (cliBase) python3; inherit (srcPkgs) bash;
    # freetype2.pc Requires.private zlib/libpng/libbrotlidec: pkgconf chases them during the
    # yeslogic-fontconfig-sys probe, so their .pc dirs must be on PKG_CONFIG_PATH (the ftPriv set
    # default.nix already names for the gtk meson builds).
    ftPriv = [ srcPkgs.zlib gtk.libpng srcPkgs.nixChain.brotli srcPkgs.nixChain.bzip2 ];
  };
  # cosmic-settings-daemon with the display backlight on illumos (./csd-backlight-illumos.py): it reads and
  # writes i915's /dev/backlight/<name>/<attr> nodes where Linux uses udev, sysfs and logind. Set here, not in
  # graphics/, for the reason cosmic-term below is.
  cosmic-settings-daemon = let a = removeAttrs cosmic.cosmic-settings-daemon.drvAttrs [ "buildKey" ] // {
      prep = "python3 ${./csd-backlight-illumos.py} $PWD"; };
    in derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); });
  # cosmic-session and cosmic-panel with launch-pads children on the parents stdout and stderr (./launch-pad-stdio-illumos.py
  # says why: without it every applet, panel button and pop-launcher aborts with a core at each logout). Set here, not in
  # graphics/, for the reason cosmic-term below is: only these two vendor launch-pad, so only they move.
  cosmic-session = let a = removeAttrs cosmic.cosmic-session.drvAttrs [ "buildKey" ] // {
      prep = cosmic.cosmic-session.drvAttrs.prep + "\npython3 ${./launch-pad-stdio-illumos.py} $PWD/vendor"; };
    in derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); });
  cosmic-panel = let a = removeAttrs cosmic.cosmic-panel.drvAttrs [ "buildKey" ] // {
      prep = cosmic.cosmic-panel.drvAttrs.prep + "\npython3 ${./launch-pad-stdio-illumos.py} $PWD/vendor"; };
    in derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); });
  # cosmic-notifications with an illumos peer-credentials arm in its vendored zbus (./zbus-peercred-illumos.py says why:
  # without it the panel's notifications connection is refused at every login, and the panel's retry can write D-Bus
  # SASL into an applet's Wayland socket). Set here, not in graphics/, for the reason cosmic-term below is; it is the
  # only COSMIC program that runs a zbus peer-to-peer server, so it is the only one that moves.
  cosmic-notifications = let a = removeAttrs cosmic.cosmic-notifications.drvAttrs [ "buildKey" ] // {
      prep = cosmic.cosmic-notifications.drvAttrs.prep + "\npython3 ${./zbus-peercred-illumos.py} $PWD/vendor"; };
    in derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); });
  # the COSMIC helper apps beyond the core set (./desktop/cosmic-extra.nix): cosmic-edit's cargoApp attrs with their own
  # source, so graphics/ and its outs do not move.
  inherit (import ./desktop/cosmic-extra.nix {
      base = cosmic.cosmic-edit;
      inherit (srcPkgs) openssl;
      inherit (cli) libqalculate;
      inherit world;
      inherit (cli) libheif;
      inherit (gtk) libjpeg-turbo;
      inherit (cosmic) cosmic-randr;
      libclang = llvmPackages.clang;
      mupdfDeps = with cli; [ gtk.freetype gtk.harfbuzz openjpeg jbig2dec gtk.libjpeg-turbo gumbo srcPkgs.zlib
      srcPkgs.nixChain.brotli gtk.libpng gtk.glib gtk.pcre2 graphics.expat gtk.fontconfig ];
      # the media apps (cosmic-player, the portal backend): GStreamer (./media), PipeWire and Mesa
      inherit media;
      inherit (web) glib-networking;
      inherit (audio) pipewire;
      inherit (gtk) glib;
      inherit (graphics) mesa;
      libDeps = [ gtk.pcre2 graphics.libffi srcPkgs.zlib graphics.libdrm ]; })
    cosmic-osk cosmic-ext-calendar cosmic-ext-tweaks cosmic-ext-calculator cosmic-viewer cosmic-reader cosmic-monitor cosmic-initial-setup
    cosmic-player xdg-desktop-portal-cosmic cosmonaut-installer;
  inherit (cosmic) cosmic-comp cosmic-applets cosmic-launcher
    cosmic-app-library cosmic-osd cosmic-bg cosmic-workspaces cosmic-randr cosmic-idle
    cosmic-settings cosmic-files cosmic-edit cosmic-store cosmic-screenshot cosmic-greeter greetd;
  inherit (cosmicData) open-sans noto-sans noto-sans-mono fira-mono freefont-ttf hicolor-icon-theme pop-icon-theme cosmic-icons;
  inherit (cosmicData) fira-sans gyre-fonts noto-fonts-cjk-sans noto-fonts-cjk-serif;
  # nixpkgs fira: a symlinkJoin of fira-mono and fira-sans at fira-sans' version
  fira = buildEnv { name = "fira-4.301"; paths = [ cosmicData.fira-mono cosmicData.fira-sans ]; };
  inherit (fontsData) nerd-fonts-fira-code nerd-fonts-sauce-code-pro nerd-fonts-ubuntu-mono nerd-fonts-symbols-only fira-go source-serif
    work-sans ubuntu-classic font-awesome iosevka-bin noto-fonts terminus_font unifont;
  inherit (desktop) pop-launcher cosmic-wallpapers sound-theme-freedesktop adwaita-icon-theme dejavu-fonts liberation-fonts
    noto-fonts-color-emoji xdg-utils xdg-user-dirs solnix-help solnix-nm solnix-power solnix-accounts solnix-timedate
    solnix-login1;
  inherit llvmPackages llvmPackages_23 llvmPackages_21;
  # top-level llvm and lld are 21.1.8, as in nixpkgs (llvm = llvmPackages.llvm, nixpkgs' default set = 21); lldb stays on 23:
  # there is no lldb 21 (the illumos port is 23-only). llvmPackages (COSMIC's libclang) stays 23.
  inherit (llvmPackages_21) llvm lld;
  inherit (llvmPackages) lldb;
  clang = llvmPackages.clang-wrapper;   # nixpkgs' clang = llvmPackages.clang, the wrapped compiler of the default set
  clang-unwrapped = llvmPackages.clang;
  inherit (llvmPackages) clang-tools;   # clangd, clang-tidy (nixpkgs' clang-tools = llvmPackages.clang-tools)
  clang_23 = llvmPackages.clang-wrapper;
  # nixpkgs' versioned top-level names for 21.1.8 (llvm_21 = llvmPackages_21.llvm, clang_21 = its wrapped clang); no lldb_21
  llvm_21 = llvmPackages_21.llvm; lld_21 = llvmPackages_21.lld; clang_21 = llvmPackages_21.clang-wrapper;
  # 23.1.4 by nixpkgs' versioned names, and the unwrapped clang 21 (nixpkgs' gradle_8-unwrapped shape): served rows name
  # these drvs, and the builder finds a row's drv only as a packages.<system> key with the row's pname and version.
  llvm_23 = llvmPackages_23.llvm; lld_23 = llvmPackages_23.lld; clang_21-unwrapped = llvmPackages_21.clang;
  inherit (gtk) pcre2 glib libpng libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf libepoxy
    at-spi2-core gtk3 grim gperf nasm ninja meson_1_10 nodejs cbindgen llvm-clang gobject-introspection;
  # nixpkgs' firefox-unwrapped / firefox = wrapFirefox firefox-unwrapped: the built browsers keep their drvs, and the attrs
  # people install are the wrapper (./desktop/gtk/firefox-wrapper.nix), which adds speech-dispatcher at run time.
  firefox-unwrapped = gtk.firefox; firefox-esr-unwrapped = gtk.firefox-esr;
  firefox = import ./desktop/gtk/firefox-wrapper.nix { browser = gtk.firefox; inherit (speech) speechd;
    inherit (srcPkgs) coreutils findutils gnused bash; };
  firefox-esr = import ./desktop/gtk/firefox-wrapper.nix { browser = gtk.firefox-esr; inherit (speech) speechd;
    inherit (srcPkgs) coreutils findutils gnused bash; };
  # Nightly installs as its own app (bin/firefox-nightly), beside Release.
  firefox-nightly-unwrapped = gtk.firefox-nightly;
  firefox-nightly = import ./desktop/gtk/firefox-wrapper.nix { browser = gtk.firefox-nightly; app = "firefox-nightly";
    inherit (speech) speechd; inherit (srcPkgs) coreutils findutils gnused bash; };
  inherit (audio) pipewire wireplumber libsndfile libpulseaudio;
  inherit (media) orc ffmpeg gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad gst-libav json-glib xdg-desktop-portal;
  inherit (camera) glycin gst-plugin-gtk4 snapshot;
  inherit (speech) picotts speechd;
  inherit (chromium) gn chromium-src ungoogled-chromium-src libcxx ungoogled-chromium esbuild_0_28 tsgo tsgoSrc dawnGoModule;
  chromium = chromium.chromium;
  # Proton Mail Bridge, on goPkg with cgo (./web/protonmail-bridge.nix, a new file: no served drv moves)
  protonmail-bridge = import ./web/protonmail-bridge.nix { inherit (goChain) goPkg go_1_27; inherit gcc; gccLib = gcc.lib; gate = gate';
    inherit (web) libsecret; inherit (gtk) glib pcre2; inherit (cli) libgcrypt libgpg-error; inherit (graphics) libffi; inherit (srcPkgs) zlib; };
  # emacsgui1: GNU Emacs with a GTK 3 window (./apps/emacs-pgtk.nix, a new file: no served drv moves)
  emacs-pgtk = import ./apps/emacs-pgtk.nix { base = srcPkgs; inherit world graphics cli gtk apps; inherit (web) gnutls p11-kit; };
  # cargoLib.{vendorOf,cargoPkg}: build any Cargo.lock'd crate on rust199 (./cargo.nix).
  cargoLib = cargo;
  inherit (goChain) go go_1_4 go_1_17 go_1_20 go_1_22 go_1_24 go_1_26 go_1_27;
  inherit ghc;
  inherit (haskellLeaves) happy alex hscolour;
  # dd1: Node.js tools from their published npm bundles on the store node (./cli/node-dd1.nix, a new file)
  inherit (import ./cli/node-dd1.nix { tools = hostfixTools; inherit world; inherit (gtk) nodejs; }) pyright prettier typescript typescript-language-server
    bash-language-server yaml-language-server markdownlint-cli;
  # fp1: the fingerprint stack, services.fprintd's packages (./fprint, a new dir: no served drv moves)
  inherit (import ./fprint { base = srcPkgs; inherit world graphics cli gtk media; }) libusb1 basu libgusb libfprint fprintd;
  # lsp2: the Lua language server (./cli/lua-language-server.nix, a new file)
  inherit (import ./cli/lua-language-server.nix { inherit (srcPkgs) mkSrcPkg hostTools; inherit world; inherit (cli) fmt;
    inherit (gtk) ninja; inherit (cli) gnupatch; }) lua-language-server;
  # lsp1: sql-language-server from its npm lockfile tree on the store node (./cli/node-lsp1.nix, a new file)
  inherit (import ./cli/node-lsp1.nix { tools = hostfixTools; inherit world; inherit (gtk) nodejs; }) sql-language-server;
  # dd1: ShellCheck and its Hackage closure (./haskell/hs-dd1.nix, a new file)
  inherit (import ./haskell/hs-dd1.nix { tools = hostfixTools;
    hsPkg = import ./haskell/haskell-pkg-dd1.nix { inherit ghc world; inherit (srcPkgs) gccWrapper binutils; tools = hostfixTools;
      storeGate = ./store-gate.sh; tsErrnoGate = ./ts-errno-gate.sh; zeroChecksum = ./zero-checksum.sh; pathGate = ./path-gate.sh;
      illumosBin = ./illumos-bin.sh; outHostRefs = ./out-host-refs.sh; }; }) shellcheck;
  # tools2: nixfmt, nix-diff, nix-tree and the Hackage libraries they add to hs-dd1's (./haskell/hs-tools2.nix, a new file)
  inherit (import ./haskell/hs-tools2.nix { tools = hostfixTools; inherit (srcPkgs) diffutils bash; inherit (haskellLeaves) happy;
    dd1 = import ./haskell/hs-dd1.nix { tools = hostfixTools; hsPkg = hsPkgDd1; }; hsPkg = hsPkgDd1; }) nixfmt nix-diff nix-tree;
  inherit bsdfetch bhyve bhyve-firmware;
  inherit (torrent) libtorrent-rasterbar solnix-torrent;
  xz = srcPkgs.nixChain.xz;
  # A C/C++ toolchain to put on PATH (nix-shell / nix profile install), the
  # solnix analog of nixpkgs' stdenv.cc: the wrapped gcc, gas, GNU make. The
  # link-editor (ld) and ar/nm/strip are the gate's, in every system profile;
  # headers, crt objects and libc come from the gcc's sysroot, the gate proto.
  # Not in any system's packages: NixOS does not ship a compiler in its base.
  solnix-dev = buildEnv {
    name = "solnix-dev";
    paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake ];
    pathsToLink = [ "/bin" "/share/man" ];
  };

  # solnix-dev-full -- the "build host in the image" profile: the solnix-dev C/C++
  # toolchain PLUS pkg-config, so an installed/booted solnix system can rebuild
  # autotools/meson/cargo packages (the maintainer directive: ship enough on the
  # image to rebuild everything). gcc + gas + GNU make come from solnix-dev;
  # pkgconf adds pkg-config (library-flag resolution).
  #
  # DELIBERATELY NOT INCLUDED (see docs/devtools-in-closure.md for why + how to add):
  #   * autoconf/automake/libtool -- perl programs, and solnix has no from-source
  #     perl yet (an installed solnix has no /usr/bin/perl; base-src.nix has no
  #     perl package). A separate work item (perl + m4 from source). Most release
  #     tarballs ship a pre-generated ./configure, so gcc + make + pkg-config
  #     already build the common autotools-packaged source without them.
  #   * Rust (cargo/rustc) -- the seed wrapper 8daydac...-rust-illumos-1.97.1
  #     execs the re-pinned seed c821qgb6...-rust-seed-stage (re-extracted from
  #     OI rustc@1.97.1 by a REPRODUCIBLE staging script, 2026-10-11; rustc
  #     1.97.1 + cargo build a native illumos ELF). Re-published store-correct
  #     via the signed submit (recipes.tsv rust-seed-stage + rust-illumos-1.97.1
  #     rows). From-source Rust still needs a bootstrap rustc that does not exist
  #     on illumos outside this seed -- a separate item.
  solnix-dev-full = buildEnv {
    name = "solnix-dev-full";
    paths = [ srcPkgs.gccWrapper srcPkgs.binutils srcPkgs.gnumake srcPkgs.pkgconf ];
    pathsToLink = [ "/bin" "/share/man" ];
  };
  curl = srcPkgs.nixChain.curl;
  # OpenNTPD, the NTP daemon (modules/config/ntp.nix wires it into the SMF service).
  openntpd = srcPkgs.openntpd;
  # nix 2.24.15 and its dependency chain, from source (./nix-src.nix).
  nixChain = srcPkgs.nixChain;
  nixSrc = srcPkgs.nixChain.nix;
  # The newer libraries Nix 2.34 needs (./nix234-deps.nix), beside the old ones; Nix 2.34.9 itself (./nix234.nix) beside 2.24.15:
  # nix.package stays nixSrc.
  inherit (nix234Deps) boost189 libblake3 libgit2_19 toml11_4 rapidcheck;
  nix_2_34 = nix234;
  inherit (llvmSets) llvmSupportRtti_21;
  inherit (nixd234) nixf nixt nixd;
  gate = gate';
  # nixpkgs' gcc14 (wrapCC gcc 14): the from-source gcc 14 wrapper that builds gcc15 (the seed instance's gccWrapper).
  gcc14 = gcc15.stage0;
  # the CORE-OS slices, each with a computed DT_NEEDED closure (./slices.nix).
  inherit slices;
  inherit (slices) core-utils oamuser halt smf zfs kernel;
} // cli // apps // web
