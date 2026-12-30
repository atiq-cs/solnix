# mk-proto-world.nix -- the illumos userland of the gate proto as ONE store path,
# with every ELF's RUNPATH pointing inside the store.
#
# Why not more mk-proto-slice calls: a Nix-managed /usr/bin has to hold ALL of
# illumos userland (516 usr/bin, 364 usr/sbin, 55 sbin entries in this proto),
# plus the dlopen()ed objects nothing names in DT_NEEDED: PAM modules
# (/usr/lib/security), nss backends, mdb/dtrace modules, fs mount helpers. A
# bins-list slice cannot see dlopen edges, so it would ship a /usr/lib missing
# exactly the objects that fail at run time. This copies the whole userland
# tree and relocates every dynamic object in it.
#
# ONE libc per process. Measured on the build host: when two objects resolve
# libc.so.1 from two DIFFERENT files, ld.so.1 maps BOTH (LD_DEBUG=files shows two
# "generating link map" lines). ld.so.1 deduplicates by dev/inode, so a symlink to
# the same file is fine and a second copy is not. So every soname the libc slice
# ships is REPLACED here by a symlink to the libc slice's file, and everything
# else that links libc (src packages, other slices) points at that same slice.
#
# setuid/setgid: the store holds no setuid files (Nix normalises modes to
# 0444/0555). The bits are stripped and the list is recorded in
# $out/.world/setuid, so activation can install privileged copies outside the
# store (NixOS's security.wrappers, /run/wrappers/bin).
{ gate
, libcSlice                  # pkgs.solnix.libc
, sharedLibs ? [ ]           # more gate-lib copies (libthread, libkstat) that from-source deps
                             # link; the world's own copies become links to them, like libc
, deps ? [ ]                 # from-source libs the proto NEEDs but does not ship (libz, libxml2)
, name ? "illumos-userland"
, dirs ? [ "usr" "lib" "sbin" "opt" ]
, exclude ? [ "usr/kernel" "usr/share/man" ]   # kernel modules are the kernel slice's
  # opt/: everything there is a test suite (os-tests, zfs-tests, test-runner,
  # SUNWdtrt, ...), 56 MB, none of it a runtime component. Off in the base world.
, withTests ? false
  # Objects whose DT_NEEDED names a library nothing in the base builds, so they
  # cannot load (ld.so.1 kills them). The gate ships them because IPS satisfies
  # the library from a separate package; the base does not have that package.
  # Keeping an unloadable binary is worse than dropping it -- it fails the image
  # acceptance suite's runnability check and misleads anyone who runs it. So the
  # build DELETES exactly these and asserts the set it found equals this list, so
  # a newly-broken binary (a dropped library, a new consumer) fails the build
  # instead of shipping dead. Each entry names the missing soname and why the
  # base lacks it; to keep one, build its library and remove it here. Measured
  # with scripts/world-unloadable.sh (identical logic + a self-test).
  #   libdbus-1 / libglib-2.0 / libdbus-glib-1 / libgobject-2.0 / libexpat:
  #     hal + polkit + the volume manager (rmvolmgr/vold tools). solnix disables
  #     system/hal, network-discovery and rmvolmgr; glib is LGPL (not in base).
  #   libtspi: trousers (TPM 1.2 stack), not ported; pkcs11_tpm is already
  #     dropped from etc/crypto/pkcs11.conf by install-be.
  #   libcrypto/libssl .so.1.0.0: OpenSSL 1.0, EOL; the base builds OpenSSL 3.
  #     wpad (we join wifi via wpa-pmk, not wpad), bhyve, sendmail, pkinit,
  #     kmf_openssl link it. bhyve + sendmail come back when they relink to 3.
  #   libnetsnmp*.so.40: net-snmp, not ported (fault-management SNMP notify).
  #   libpython3.9: the gate's Python is not in the base world (libbe/zfs/solaris
  #     .so python bindings); the base uses nixpkgs python.
  #   libjvm: the JDK is a host build input, not in the runtime world (poold).
, dropUnloadable ? [
    "lib/crypto/amd64/kmf_openssl.so.1" "lib/crypto/kmf_openssl.so.1"
    "usr/bin/cdrw" "usr/bin/latencytop" "usr/bin/rmmount" "usr/bin/tpmadm"
    "usr/bin/volcheck" "usr/bin/volrmmount"
    "usr/lib/amd64/libhal-storage.so.1.0.0" "usr/lib/amd64/libhal.so.1.0.0"
    "usr/lib/fm/amd64/libfmd_snmp.so.1" "usr/lib/fm/libfmd_snmp.so.1"
    "usr/lib/fm/notify/snmp-notify"
    "usr/lib/hal/hal-is-caller-privileged"
    "usr/lib/hal/hal-storage-cleanup-all-mountpoints"
    "usr/lib/hal/hal-storage-cleanup-mountpoint" "usr/lib/hal/hal-storage-closetray"
    "usr/lib/hal/hal-storage-eject" "usr/lib/hal/hal-storage-mount"
    "usr/lib/hal/hal-storage-unmount" "usr/lib/hal/hal-storage-zpool-export"
    "usr/lib/hal/hal-storage-zpool-import"   # hald: not in the E1 proto (its -Werror build failed on the build host's newer expat.h; wave5 step3c)
    "usr/lib/hal/hald-addon-acpi" "usr/lib/hal/hald-addon-cpufreq"
    "usr/lib/hal/hald-addon-network-discovery" "usr/lib/hal/hald-addon-storage"
    "usr/lib/hal/hald-probe-acpi" "usr/lib/hal/hald-probe-network-printer"
    "usr/lib/hal/hald-probe-printer" "usr/lib/hal/hald-probe-storage"
    "usr/lib/hal/hald-probe-volume" "usr/lib/hal/hald-probe-xkb"
    "usr/lib/hal/hald" "usr/lib/hal/hald-runner" "usr/lib/inet/wpad"
    "usr/lib/krb5/plugins/preauth/pkinit.so.1"
    "usr/lib/libhal-storage.so.1.0.0" "usr/lib/libhal.so.1.0.0"
    "usr/lib/libpolkit.so.0.0.0" "usr/lib/pool/poold"
    "usr/lib/python3.9/vendor-packages/libbe_py.so"
    "usr/lib/python3.9/vendor-packages/solaris/misc.so"
    "usr/lib/python3.9/vendor-packages/zfs/ioctl.so"
    "usr/lib/rmvolmgr" "usr/lib/security/amd64/pkcs11_tpm.so.1"
    "usr/lib/security/pkcs11_tpm.so.1" "usr/lib/smtp/sendmail/sendmail"
    "usr/sbin/bhyve" "usr/sbin/hal-device" "usr/sbin/hal-find-by-capability"
    "usr/sbin/hal-find-by-property" "usr/sbin/hal-get-property"
    "usr/sbin/hal-set-property" "usr/sbin/lshal" "usr/sbin/polkit-is-privileged"
  ]
, system ? "x86_64-solaris"
  # fixups: the system world's NixOS-style fixups (./world-fixups.sh, ./world-links.sh: host RUNPATH, pyc, dangling links, host #!)
  # and their in-build checks. false = the seed world's text byte-for-byte (the bootstrap set must not move).
, fixups ? false
  # iconvKeep: the usr/lib/iconv entries that stay in out (a list file, one path per line relative to usr/lib/iconv). Every other
  # usr/lib/iconv entry moves to the `iconv` output (solnix.i18n.iconv.extra puts it back on a system). null: all stay in out.
, iconvKeep ? null
  # aarch64: the world for the aarch64 gate proto (LP64 only: lib/64 and usr/lib/64 are links to ., no 32-bit libraries, no
  # lx brand). The builder is the x86 text with the rewrites below (aarch64Text), so every x86 drv stays byte-identical, and
  # a rewrite whose x86 text is gone fails the eval instead of silently doing nothing. An aarch64 caller passes its own
  # dropUnloadable, measured on its proto.
, aarch64 ? false
}:

let
  # aarch64Text: [ x86 text, aarch64 text ] pairs applied to the builder, one per x86-only step:
  #   the iconv check: one ABI, so one module directory and no usr/lib/iconv/amd64;
  #   libmakestate: one ABI, so only usr/lib/libmakestate.so.1 exists (the elfedit loop names explicit files and
  #   fails hard on a missing one, unlike the lib/amd64 directory loops that just find nothing);
  #   the lx brand: the aarch64 kernel has none, so there is no lx_brand.so.1 to move or re-interpret (lx stays empty).
  # The lib/amd64 loops need no rewrite: they find nothing in an LP64-only proto.
  aarch64Text = [
    [ "for m in usr/lib/iconv/UTF-8%UTF-16.so usr/lib/iconv/amd64/UTF-8%UTF-16.so usr/lib/iconv/UTF-16%UTF-8.so usr/lib/iconv/amd64/UTF-16%UTF-8.so; do"
      "for m in usr/lib/iconv/UTF-8%UTF-16.so usr/lib/iconv/UTF-16%UTF-8.so; do" ]
    [ "n64=$(ls usr/lib/iconv/amd64 | grep -c '\\.so$')"
      "n64=$n32" ]
    [ "for f in usr/lib/libmakestate.so.1 usr/lib/amd64/libmakestate.so.1; do"
      "for f in usr/lib/libmakestate.so.1; do" ]
    [ "mkdir -p \"$lx/usr/lib/amd64\"" "mkdir -p \"$lx\"" ]
    [ "for f in usr/lib/lx_brand.so.1 usr/lib/amd64/lx_brand.so.1; do" "for f in; do" ]
    [ "lxinterp usr/lib/lx_brand.so.1 lib/ld.so.1" ": no lx brand on aarch64" ]
    [ "lxinterp usr/lib/amd64/lx_brand.so.1 lib/64/ld.so.1" ":" ]
  ];
  rewrite = acc: r: let new = builtins.replaceStrings [ (builtins.elemAt r 0) ] [ (builtins.elemAt r 1) ] acc; in
    if new == acc then throw "mk-proto-world: an aarch64 rewrite found no x86 text: ${builtins.elemAt r 0}" else new;
  forArch = t: if aarch64 then builtins.foldl' rewrite t aarch64Text else t;
in
derivation {
  inherit name system gate; pname = name;
  # NixOS convention: headers + link-time files in `dev`, out of the runtime closure.
  outputs = [ "out" "dev" "lx" ] ++ (if iconvKeep == null then [ ] else [ "iconv" ]);
  builder = "/usr/bin/bash";
  # the world is the bootstrap layer (every store GNU tool links it), so its builder may use only what illumos ships in /usr/bin
  # and /usr/sbin on BOTH an OI host and a solnix host: never /usr/gnu (a solnix host has none), no readlink(1), no grep -a.
  PATH = "/usr/bin:/usr/sbin";
  libc = libcSlice;
  sharedLibsArg = builtins.concatStringsSep " " sharedLibs;
  dirsArg = builtins.concatStringsSep " " dirs;
  excludeArg = builtins.concatStringsSep " " (exclude ++ (if withTests then [ ] else [ "opt" ]));
  dropArg = builtins.concatStringsSep " " dropUnloadable;
  depsArg = builtins.concatStringsSep " " deps;
  iconvKeepList = if iconvKeep == null then "" else iconvKeep;
  args = [ "-c" (forArch ''
    set -eu
    export PATH=/usr/bin:/usr/sbin
    mkdir -p "$out/.world"
    cd "$gate"
    for d in $dirsArg; do [ -e "$d" ] && tar cf - "$d" | (cd "$out" && tar xf -); done
    cd "$out"
    # writable BEFORE the exclude: the proto's dirs are r-x, so as nixbld find -delete failed on opt/ and usr/kernel/ ("delete failed ...
    # Permission denied") and opt/ stayed; as root (every earlier world) the deletes succeeded (wave5 W1).
    # not chmod -R: illumos chmod follows the gate's root-relative links (usr/adm -> ../var/adm), which dangle here, and exits 1.
    find "$out" ! -type l -exec chmod u+w {} +
    for x in $excludeArg; do [ -e "$x" ] && find "$x" -depth -delete; done
    # one file per name, as the NAR has it: under auto-optimise-store the gate's identical files share an inode, tar keeps that
    # as a hardlink, and the per-name relocation below gave usr/bin/ps and usr/ucb/ps ONE RUNPATH (the x86 EC2 builder, measured; served: two).
    find . -type f -links +1 | while read -r f; do cp "$f" "$f.hl" && mv -f "$f.hl" "$f"; done
    # dev output: the C headers (usr/include) and the lint/link-only bits.
    mkdir -p "$dev/usr"
    [ -d usr/include ] && mv usr/include "$dev/usr/include"

    # setuid/setgid: record, then strip.
    find . -type f \( -perm -4000 -o -perm -2000 \) | sed 's,^\./,,' | sort > .world/setuid
    while read -r f; do
      ls -ln "$f" | awk -v f="$f" '{print $1, $3, $4, f}' >> .world/setuid.modes
      chmod ug-s "$f"
    done < .world/setuid

    elfclass() {
      [ "$(od -An -tx1 -N4 "$1" 2>/dev/null | tr -d ' \n')" = 7f454c46 ] || { echo none; return; }
      c=$(od -An -tu1 -j4 -N1 "$1" | tr -d ' \n'); [ "$c" -eq 2 ] && echo 64 || echo 32
    }

    # one libc: every libc-slice soname here becomes a link to the slice's file.
    n=0
    for L in "$libc" $sharedLibsArg; do
    for sub in lib lib/amd64; do
      for s in "$L/$sub"/*.so*; do
        [ -L "$s" ] && continue
        b=$(basename "$s")
        for t in "$sub/$b" "usr/$sub/$b"; do
          if [ -f "$t" ] && [ ! -L "$t" ]; then rm -f "$t"; ln -s "$s" "$t"; n=$((n+1)); fi
        done
      done
    done
    done
    # the modules libc opens (0019: iconv converters, crypt modules) ship in the libc slice: the world's copies become links.
    m=0
    for sub in usr/lib/iconv usr/lib/security; do
      [ -d "$libc/$sub" ] || continue
      ( cd "$libc/$sub" && find . -type f ) | sed 's,^\./,,' > .world/libc-mods
      while read -r f; do
        t="$sub/$f"
        if [ -f "$t" ] && [ ! -L "$t" ]; then rm -f "$t"; ln -s "$libc/$t" "$t"; m=$((m+1)); fi
      done < .world/libc-mods
    done
    rm -f .world/libc-mods
    echo "replaced $n libc-slice objects and $m libc-slice modules with links into $libc $sharedLibsArg" >&2

    # flat per-ABI lib dirs: every shared object here + the deps', one RUNPATH entry per ABI.
    mkdir -p lib-32 lib-64
    link_flat() {
      cl=$(elfclass "$1"); [ "$cl" = none ] && return 0
      [ -e "lib-$cl/$(basename "$1")" ] || ln -s "$1" "lib-$cl/$(basename "$1")"
    }
    # The gate's own private library dirs too: binaries there are built with a
    # RUNPATH naming them (kinit: /usr/lib/gss, smbd: /usr/lib/smbsrv, ...), which
    # the single relocated RUNPATH replaces. Measured: 22 of the 31 sonames left
    # unresolved after relocation live in exactly these dirs (mech_krb5.so.1 in
    # usr/lib/gss, libkadm5clnt/libss/libkdb in usr/lib/krb5, libsmb/libsmbns/
    # libmlsvc in usr/lib/smbsrv, libscsi/libses/libsmp in usr/lib/scsi, ...).
    for sub in lib lib/amd64 usr/lib usr/lib/amd64 lib/fm lib/fm/amd64 usr/lib/fm usr/lib/fm/amd64 \
               lib/secure lib/secure/amd64 usr/lib/secure usr/lib/secure/amd64 usr/lib/mps usr/lib/mps/amd64 \
               usr/lib/gss usr/lib/amd64/gss usr/lib/krb5 usr/lib/krb5/amd64 \
               usr/lib/smbsrv usr/lib/smbsrv/amd64 usr/lib/smbfs usr/lib/smbfs/amd64 \
               usr/lib/scsi usr/lib/scsi/amd64 usr/lib/vscan usr/lib/vscan/amd64 \
               usr/lib/fs/smbfs usr/lib/fs/smbfs/amd64 \
               usr/lib/print usr/lib/print/amd64 usr/lib/nfs usr/lib/nfs/amd64; do
      [ -d "$sub" ] || continue
      for s in "$sub"/*.so*; do [ -e "$s" ] && link_flat "$out/$s"; done
    done
    for d in $depsArg; do
      for sub in lib lib/amd64; do
        [ -d "$d/$sub" ] || continue
        for s in "$d/$sub"/*.so*; do [ -e "$s" ] && link_flat "$s"; done
      done
    done
    RP="$out/lib-32:$out/lib-64"

    # relocate every dynamic object (not symlinks; no hardlinks are left, see above).
    # Two trees keep a private dir first, because their sonames clash with the
    # flat dirs: the BSD-compat tools (usr/ucb) need usr/ucblib's libtermcap and
    # libcurses (SUNW_1.1 versions the core libtermcap filter lacks) and libucb;
    # fwflash's verify plugins NEED their identify plugin (hermon.so) by name.
    : > .world/relocfail
    find . -type f ! -path './lib-*' | while read -r f; do
      /usr/bin/elfdump -d "$f" 2>/dev/null | grep -Eq 'NEEDED|SONAME' || continue
      rp=$RP
      case "$f" in
        ./usr/ucb/*|./usr/ucblib/*)
          if [ "$(elfclass "$f")" = 64 ]; then rp="$out/usr/ucblib/amd64:$RP"; else rp="$out/usr/ucblib:$RP"; fi ;;
        ./usr/lib/fwflash/verify/*) rp="$out/usr/lib/fwflash/identify:$RP" ;;
      esac
      chmod u+w "$f"
      /usr/bin/elfedit -e "dyn:runpath $rp" "$f" 2>/dev/null || echo "$f" >> .world/relocfail
    done
    if [ -s .world/relocfail ]; then
      echo "FATAL: elfedit failed on $(wc -l < .world/relocfail) objects:" >&2; head .world/relocfail >&2; exit 1
    fi
    # libmakestate.so.1 is the ld support library dmake hands every ld it runs (SGS_SUPPORT_32/64), so it must use the
    # libc of whichever ld loads it: OI's ld, a store ld on another libc slice.  With its own NEEDED libc.so.1 and this
    # world's RUNPATH it mapped a second libc there, and ld SIGSEGVed at exit (kstore2, lx7, OI's /usr/bin/ld: rc 139).
    # So it loses NEEDED, SYMINFO (whose direct bindings name that NEEDED by index) and RUNPATH/RPATH, and its libc
    # references bind through the global scope to the libc ld already has.  ld dlopen()s it (libld support.c), and a
    # dlopen()ed object sees every RTLD_GLOBAL object (rtld util.c callable()).  Keeping NEEDED and adding NODEFLIB
    # would also bind to ld's libc, but ldd (lddstub loads no libc) would report it not found and fail the gate below.
    # Tested by scripts/test-world-libmakestate.sh.
    for f in usr/lib/libmakestate.so.1 usr/lib/amd64/libmakestate.so.1; do
      /usr/bin/elfedit -e 'dyn:delete NEEDED' -e 'dyn:delete SYMINFO' -e 'dyn:delete SYMINSZ' -e 'dyn:delete SYMINENT' \
        -e 'dyn:delete RUNPATH' -e 'dyn:delete RPATH' "$f" || { echo "FATAL: elfedit libmakestate $f" >&2; exit 1; }
      [ -z "$(/usr/bin/elfdump -d "$f" | /usr/bin/nawk '$2 ~ /^(NEEDED|SYMINFO|RUNPATH|RPATH)$/')" ] \
        || { echo "FATAL: $f still NEEDs a library or names a search path" >&2; exit 1; }
    done

    # bin/: per-entry links to usr/bin, so a buildEnv profile gets sw/bin/<tool>.
    mkdir -p bin
    for e in usr/bin/*; do ln -s "../$e" "bin/$(basename "$e")"; done

    # the gate: no dynamic object may resolve outside /nix/store, nor fail to resolve.
    unset LD_LIBRARY_PATH LD_LIBRARY_PATH_32 LD_LIBRARY_PATH_64 || true
    : > .world/ldd-bad
    find . -type f ! -path './lib-*' | while read -r f; do
      /usr/bin/elfdump -d "$f" 2>/dev/null | grep -q NEEDED || continue
      /usr/bin/ldd "$f" 2>&1 | awk -v f="$f" '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f}' >> .world/ldd-bad
    done
    sort -u .world/ldd-bad | sed 's,^\./,,' > .world/ldd-bad.sorted
    rm -f .world/ldd-bad   # find order differs between builds (measured, repro2); the sorted copy is kept

    # Drop the objects that cannot load (their library is not in the base), and
    # ASSERT the found set equals dropUnloadable: a binary that newly cannot load,
    # or one on the list that now resolves, fails the build instead of shipping a
    # dead binary or silently masking a fixed one.
    printf '%s\n' $dropArg | sort -u > .world/drop.expected
    if ! cmp -s .world/ldd-bad.sorted .world/drop.expected; then
      echo "FATAL: unloadable-object set changed. diff (< found  > expected):" >&2
      diff .world/ldd-bad.sorted .world/drop.expected >&2 || true
      echo "Update dropUnloadable in mk-proto-world.nix (name the missing soname + why)." >&2
      exit 1
    fi
    while read -r d; do
      [ -n "$d" ] || continue
      [ -e "$d" ] || { echo "FATAL: dropUnloadable names a missing path: $d" >&2; exit 1; }
      rm -f "$d"
      b=$(basename "$d"); [ -L "bin/$b" ] && rm -f "bin/$b"
      [ -L "lib-32/$b" ] && rm -f "lib-32/$b"; [ -L "lib-64/$b" ] && rm -f "lib-64/$b"
    done < .world/drop.expected
    echo "dropped $(grep -c . .world/drop.expected) unloadable objects (dbus/glib/hal/tspi/net-snmp/openssl-1.0/python3.9/jvm consumers)" >&2

    # iconv (wave5 finding: the served world had 201 modules and no amd64/ dir, so 64-bit UTF-8 -> UTF-16 failed on every host): the
    # converters libc opens by absolute path (/usr/lib/iconv/<from>%<to>.so, the RUNNING system's) must be in the world, both
    # ABIs. A build cannot run them (libc reads /usr/lib/iconv of the BUILD host, not of $out); the run check is a chroot as root
    # (wave6 checks/iconv-chroot.sh: echo e-acute | iconv -f UTF-8 -t UTF-16 inside a root whose /usr is this world).
    for m in usr/lib/iconv/UTF-8%UTF-16.so usr/lib/iconv/amd64/UTF-8%UTF-16.so usr/lib/iconv/UTF-16%UTF-8.so usr/lib/iconv/amd64/UTF-16%UTF-8.so; do
      [ -f "$m" ] && [ "$(od -An -tx1 -N4 "$m" | tr -d ' \n')" = 7f454c46 ] || { echo "FATAL: the world lacks the iconv module $m" >&2; exit 1; }
    done
    n32=$(ls usr/lib/iconv | grep -c '\.so$'); n64=$(ls usr/lib/iconv/amd64 | grep -c '\.so$')
    [ "$n32" -ge 1000 ] && [ "$n64" -ge 1000 ] || { echo "FATAL: iconv modules: $n32 (32-bit), $n64 (64-bit); want >= 1000 each" >&2; exit 1; }
    printf 'objects_relocated=%s dropped_unloadable=%s setuid=%s\n' \
      "$(find . -type f ! -path './lib-*' | wc -l | tr -d ' ')" "$(grep -c . .world/drop.expected | tr -d ' ')" \
      "$(wc -l < .world/setuid | tr -d ' ')" > .world/summary
    cat .world/summary >&2
    # The lx brand's two libraries go to their own output: lx_brand.so.1 is loaded inside an lx zone, where the gate's link
    # line made its PT_INTERP /native/lib{,/64}/ld.so.1, the global zone's /lib.  The interpreter becomes this world's own
    # loader as the zone sees it: platform.xml lofs-mounts the global /nix/store at /native/nix/store.  That is the one form
    # the content gate's S2 accepts here (infra's 200500 decision), in these two files only.  elfedit rewrites the
    # interpreter in place (the new string goes in .dynstr's SUNW_STRPAD reserve).
    mkdir -p "$lx/usr/lib/amd64"
    for f in usr/lib/lx_brand.so.1 usr/lib/amd64/lx_brand.so.1; do
      [ -f "$f" ] || { echo "FATAL: the world lacks $f (patch 0017)" >&2; exit 1; }
      mv "$f" "$lx/$f"
      # link_flat linked it into lib-32 or lib-64; the link would dangle in out.
      rm -f "lib-32/lx_brand.so.1" "lib-64/lx_brand.so.1"
    done
    lxinterp() {
      [ -x "$out/$2" ] || { echo "FATAL: the world has no $2 for $1's interpreter" >&2; exit 1; }
      chmod u+w "$lx/$1"; /usr/bin/elfedit -e "phdr:interp /native$out/$2" "$lx/$1" || { echo "FATAL: elfedit interp $1" >&2; exit 1; }
      [ "$(/usr/bin/elfdump -i "$lx/$1" 2>/dev/null | /usr/bin/nawk 'NF == 1 && $1 ~ /^\// { print $1 }')" = "/native$out/$2" ] \
        || { echo "FATAL: $1's PT_INTERP is not /native$out/$2" >&2; exit 1; }
    }
    lxinterp usr/lib/lx_brand.so.1 lib/ld.so.1
    lxinterp usr/lib/amd64/lx_brand.so.1 lib/64/ld.so.1
  '' + (if fixups then ''
    /usr/bin/bash ${./world-fixups.sh} "$out"
    /usr/bin/bash ${./world-links.sh} "$out"
  '' else "") + (if iconvKeep == null then "" else ''
    # the iconv split, after every check above has seen every module: out keeps the converters of illumos's
    # system/library/iconv/utf-8 package (OpenIndiana's minimal install has only that one), `iconv` takes the rest
    # (unicode, xsh4-latin, extra and the unpackaged ones), as IPS ships them in separate packages.
    /usr/bin/bash ${./iconv-split.sh} "$out" "$iconv" "$iconvKeepList"
  '')) ];
}
