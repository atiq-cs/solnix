# pkgs.solnix.nouveau-driver -- Linux nouveau (v7.0.14, src/drm-port/nouveau/linux)
# on the OpenBSD drm core i915 runs on, as an illumos kernel module, built as a
# pure derivation on the ./i915-driver.nix pattern.
#
# The compile is src/drm-port/nouveau/gate.mk's own (its tree and objs steps), so
# the package and the N1 gate cannot drift: the same 758 nouveau objects, the
# OpenBSD drm core (files.drm drm + ttm + drm_sched, drm_drv.c, drm_gpuvm.c) with
# i915's five drm-core patches, port/nouveau-glue.patch and port/transform.sed,
# the port/ shims, port/nouveau_illumos.c (the DDI attach) and the D3cold
# helper src/drm-port/dgpu-pr3 (nouveau.conf pr3; its uts headers from
# kernelNdSrcPatched).  The link is i915's: ld -r -Breduce with nouveau.mapfile.
#
# GATE (fail closed).  The build FAILS unless:
#   * every nouveau, drm-core and port object compiles (gate.mk's report);
#   * unresolved = 0 against the gate proto kernel and against kernelNd
#     (unix + genunix + misc/acpica + misc/gfx_private + misc/dmabuf, the module's _depends_on);
#   * the module exports no global but _init/_fini/_info/_depends_on;
#   * no module global collides with a global of kernelNd's kernel or modules;
#   * SIMD (src/drm-port/i915/simd-gate.sh, as i915-driver.nix): every object
#     is built -mno-mmx -mno-sse; none but drm_cache.o (OpenBSD's movntdqa copy)
#     has a SIMD/x87 instruction, and in the module every one is in a drm_cache.o
#     function between fpu_kernel_enter and fpu_kernel_exit.  nouveau itself has
#     no FPU code (measured: 0 SIMD instructions in its 758 objects).
# Negative controls, each must FAIL first: the module + an object calling a
# symbol no kernel defines gives exactly one more unresolved symbol; the module
# relinked with one nouveau object rebuilt -msse fails the SIMD object check.
#
# Not in any system closure: hardware.graphics.nvidia.driver = "nouveau"
# (modules/config/graphics-gpu.nix) is the only consumer, and nothing sets it.
#
# OUTPUT:
#   $out/kernel/drv/amd64/nouveau  the loadable kernel module
#   $out/share/nouveau/            nouveau.conf and its devlink.tab line
#   $out/.nouveau-gate             what was checked
{ gate                       # the gate proto (usr/include + reference kernel)
, kernelNd                   # pkgs.solnix.kernelNd: the kernel the images ship
, kernelNdSrcPatched         # its patched source: usr/src/uts for dgpu-pr3's headers
, solnixDev                  # gcc 14.3.0 + binutils (gnm, gobjdump) + gmake on PATH
, ld                         # pkgs.solnix.ld: the gate link-editor slice
, obsdDrm                    # i915-driver's pinned OpenBSD drm tree (37a498de)
, dmabuf                     # pkgs.solnix.dmabuf-module: misc/dmabuf, a _depends_on (its exports resolve here)
, kmodPath ? null            # store bin dirs replacing /usr/bin:/usr/sbin:/usr/gnu/bin; null = old
, pathGate ? null
, system ? "x86_64-solaris"
, portSrc ? builtins.path {
    path = ../../src/drm-port;
    name = "solnix-drm-port-nouveau-src";
    # the five directories the module is built from, without objects, and
    # nvidia-drm's BAR1 arithmetic (the cdev's devmap of VRAM shares it)
    filter = path: type:
      let
        base = toString ../../src/drm-port;
        rel = builtins.substring (builtins.stringLength base + 1) 1000 (toString path);
        top = builtins.head (builtins.split "/" rel);
      in ((top == "nouveau" || top == "i915" || top == "obsd-compat" || top == "dgpu-pr3" || top == "dmabuf")
          && !(type == "regular" && builtins.match ".*\\.o" (baseNameOf path) != null))
         || rel == "nvidia-drm" || rel == "nvidia-drm/nvidia_drm_bar1.h";
  }
}:

derivation {
  name = "nouveau-driver"; pname = "nouveau-driver";
  inherit system gate kernelNd solnixDev ld portSrc obsdDrm dmabuf;
  utsSrc = "${kernelNdSrcPatched}/usr/src/uts";
  # The module is a copy of object code: it must name no store path.
  allowedReferences = [ ];
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  pathGate = if pathGate == null then "" else pathGate;

  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:$ld/usr/bin:$ld/bin:$PATH"
    [ -z "$pathGate" ] || PATH_GATE_ALLOW="" /usr/bin/bash "$pathGate"
    [ -d "$gate/usr/include/sys" ] || { echo "FATAL: gate proto has no usr/include/sys" >&2; exit 1; }
    for t in gcc gmake gnm gobjdump patch sed; do
      command -v $t >/dev/null || { echo "FATAL: no $t" >&2; exit 1; }
    done
    LDBIN="$ld/usr/bin/ld"
    [ -x "$LDBIN" ] || LDBIN=/usr/bin/ld
    [ -x "$LDBIN" ] || { echo "FATAL: no ld" >&2; exit 1; }
    NM=$(command -v nm || echo /usr/bin/nm)                         # illumos nm, as i915-driver.nix
    [ -x "$NM" ] || { echo "FATAL: no illumos nm" >&2; exit 1; }
    J=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)

    T=$(mktemp -d "''${TMPDIR:-/tmp}"/nouveau-driver.XXXXXX)
    cp -r "$portSrc" "$T/port"; chmod -R u+w "$T/port"
    P=$T/port; N=$P/nouveau; C=$P/obsd-compat; W=$T/w

    # --- compile: gate.mk's tree and objs steps --------------------------------
    # __FILE__ (WARN/BUG strings) names the build dir and the gate path; map both
    # away so the module is the same bytes on every build.
    XF="-fmacro-prefix-map=$T/=/ -fmacro-prefix-map=$gate/=/"
    XF="$XF -fmacro-prefix-map=$utsSrc/=/"
    ( cd "$N" && gmake -f gate.mk OBSD="$obsdDrm" GATE="$gate" UTSSRC="$utsSrc" W="$W" J="$J" XF="$XF" objs ) \
      > "$T/objs.log" 2>&1 \
      || { tail -30 "$T/objs.log" >&2; echo "FATAL: gate.mk objs" >&2; exit 1; }
    R=$W/report
    nok=$(grep -c . "$R/ok.txt" || true); nall=$(grep -c . "$N/port/objs.txt")
    for f in fail drm-fail port-fail; do
      if [ -s "$R/$f.txt" ]; then
        echo "FATAL: $f: $(grep -c . "$R/$f.txt") objects failed, first:" >&2
        o=$(head -1 "$R/$f.txt"); grep -h -m10 'error' "$W"/obj/*"$(echo "$o" | tr / _ | sed 's/\.c$//')".o.log >&2 || true
        exit 1
      fi
    done
    [ "$nok" -eq "$nall" ] || { echo "FATAL: $nok of $nall nouveau objects" >&2; exit 1; }
    for a in nvport-nouveau_illumos.o nvport-nouveau_glue.o nvport-nv_maple.o nvport-nv_busdma.o nvport-dgpu_pr3.o; do
      [ -f "$W/obj/$a" ] || { echo "FATAL: $a not built" >&2; exit 1; }
    done
    # GFP_DMA32 pages below 4 GB (nouveau's fb flush page), and TTM's bus_dma calls from port/nv_busdma.c
    # in place of the stubs; this copy only, so i915's compat is unchanged.
    ( cd "$C" && patch -p1 --no-backup-if-mismatch -F0 < "$N/port/obsd-compat-dma32.patch" ) >&2
    ( cd "$C" && patch -p1 --no-backup-if-mismatch -F0 < "$N/port/obsd-compat-busdma.patch" ) >&2
    # misc/dmabuf's slot table (dmabuf/obsd_dmabuf.c) in place of obsd_file.c's private one
    ( cd "$C" && gmake -f Makefile -f "$P/dmabuf/compat.mk" shared GATE_INC="$gate/usr/include" ) > "$T/compat.log" 2>&1 \
      || { tail -20 "$T/compat.log" >&2; exit 1; }
    grep -q -- '-mno-sse' "$T/compat.log" || { echo "FATAL: obsd-compat built without -mno-sse" >&2; exit 1; }
    [ -f "$C/obsd_dmabuf.o" ] && [ ! -f "$C/obsd_file.o" ] || { echo "FATAL: compat is not the shared-table set" >&2; exit 1; }
    ls "$W"/obj/*.o "$C"/obsd_*.o > "$T/objs.txt"
    nobj=$(grep -c . "$T/objs.txt")

    # ld -r records its output path as the module's first FILE symbol: link from
    # $T with a relative output name so the bytes do not carry the mktemp name.
    link() { ( cd "$T" && "$LDBIN" -r -Breduce -M "$N/port/nouveau.mapfile" -o "$1" $(cat "$2") ) > "$T/$1.ld.log" 2>&1 \
      || { cat "$T/$1.ld.log" >&2; exit 1; }; }
    link nouveau objs.txt
    echo "built: nouveau ($(wc -c < "$T/nouveau") bytes, $nobj objects)" >&2

    # --- GATE: symbols ----------------------------------------------------------
    cd "$T"
    ksyms() {   # exported globals of unix + genunix + misc/acpica + misc/gfx_private under $1, + misc/dmabuf
      for k in "$1/platform/i86pc/kernel/amd64/unix" "$1/kernel/amd64/genunix" "$1/kernel/misc/amd64/acpica" \
               "$1/platform/i86pc/kernel/misc/amd64/gfx_private" "$dmabuf/kernel/misc/amd64/dmabuf"; do
        [ -f "$k" ] || { echo "FATAL: reference kernel $k missing" >&2; exit 1; }
        $NM -p "$k"
      done | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u
    }
    undef() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u; }
    defined() { $NM -p "$1" | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u; }
    ksyms "$gate" > ksyms-proto.txt
    ksyms "$kernelNd" > ksyms-nd.txt
    undef nouveau > undef.txt
    defined nouveau > defined.txt
    nund=$(grep -c . undef.txt || true)
    [ "$nund" -ge 100 ] || { echo "FATAL: only $nund undefined syms (nm printed too few; the gate cannot work)" >&2; exit 1; }

    printf 'extern int nouveau_gate_negctl_nosuch(void);\nint nouveau_gate_negctl(void) { return nouveau_gate_negctl_nosuch(); }\n' > negctl.c
    gcc -m64 -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -ffreestanding -nostdinc -c -o negctl.o negctl.c
    "$LDBIN" -r -o nouveau-negctl nouveau negctl.o
    undef nouveau-negctl > negctl-undef.txt
    nneg=$(comm -23 negctl-undef.txt ksyms-nd.txt | grep -c . || true)
    nreal=$(comm -23 undef.txt ksyms-nd.txt | grep -c . || true)
    [ "$nneg" -eq $((nreal + 1)) ] || { echo "FATAL: negative control (unresolved): $nneg, want $((nreal + 1))" >&2; exit 1; }
    comm -23 negctl-undef.txt ksyms-nd.txt | grep -qx nouveau_gate_negctl_nosuch \
      || { echo "FATAL: negative control (unresolved) symbol not reported" >&2; exit 1; }
    echo "gate: negative control (unresolved) FAILS as required: +1 (nouveau_gate_negctl_nosuch)" >&2

    comm -23 undef.txt ksyms-proto.txt > unres-proto.txt
    comm -23 undef.txt ksyms-nd.txt > unres-nd.txt
    np=$(grep -c . unres-proto.txt || true); nn=$(grep -c . unres-nd.txt || true)
    echo "gate: undefined=$nund unresolved-vs-proto=$np unresolved-vs-kernel-nd=$nn" >&2
    if [ "$np" -ne 0 ] || [ "$nn" -ne 0 ]; then
      sed 's/^/  proto: /' unres-proto.txt >&2; sed 's/^/  nd:    /' unres-nd.txt >&2
      echo "FATAL: unresolved symbols (must be 0)" >&2; exit 1
    fi
    grep -v -E '^(_init|_fini|_info|_depends_on)$' defined.txt > leaked.txt || true
    nleak=$(grep -c . leaked.txt || true)
    echo "gate: non-interface exported globals=$nleak" >&2
    [ "$nleak" -eq 0 ] || { sed 's/^/  /' leaked.txt >&2; echo "FATAL: non-interface globals exported" >&2; exit 1; }
    for s in _init _fini _info _depends_on; do
      grep -qx "$s" defined.txt || { echo "FATAL: $s not exported" >&2; exit 1; }
    done
    # every global of kernelNd's kernel and modules (krtld binds to these);
    # || true as i915-driver.nix: the tree holds .conf files.
    find "$kernelNd/platform" "$kernelNd/kernel" "$kernelNd/usr/kernel" -type f 2>/dev/null \
      | while read -r f; do gnm -g --defined-only "$f" 2>/dev/null || true; done \
      | awk '{print $3}' | sort -u > ksyms-all.txt
    nkall=$(grep -c . ksyms-all.txt || true)
    [ "$nkall" -ge 10000 ] || { echo "FATAL: only $nkall kernel globals: refusing a vacuous collision gate" >&2; exit 1; }
    comm -12 defined.txt ksyms-all.txt | grep -v -E '^(_init|_fini|_info)$' > collide.txt || true
    ncol=$(grep -c . collide.txt || true)
    echo "gate: collisions vs $nkall kernelNd globals=$ncol" >&2
    [ "$ncol" -eq 0 ] || { sed 's/^/  /' collide.txt >&2; echo "FATAL: name collisions" >&2; exit 1; }

    # --- GATE: SIMD -------------------------------------------------------------
    SG="$P/i915/simd-gate.sh"
    EXB="drm-drm_cache.o"
    grep -qx "$W/obj/drm-drm_cache.o" objs.txt || { echo "FATAL: exempt object drm_cache not linked" >&2; exit 1; }
    mkdir -p neg-sse/obj
    neg=$W/obj/nv-nvkm_core_object.o
    grep -qx "$neg" objs.txt || { echo "FATAL: simd-sse control object not linked" >&2; exit 1; }
    sed "s#^$neg\$#$T/neg-sse/obj/nv-nvkm_core_object.o#" objs.txt > neg-sse/objs.txt
    ( cd "$N" && gmake -s -f gate.mk OBSD="$obsdDrm" GATE="$gate" UTSSRC="$utsSrc" W="$W" \
        XF="$XF -msse -msse2 -O3 -ftree-vectorize" \
        CCONLY=nvkm/core/object.c CCOUT="$T/neg-sse/obj/nv-nvkm_core_object.o" cc1 ) > neg-sse/cc.log 2>&1 \
      || { cat neg-sse/cc.log >&2; echo "FATAL: simd-sse control did not compile" >&2; exit 1; }
    link neg-sse/nouveau neg-sse/objs.txt
    if OBJDUMP=gobjdump sh "$SG" neg-sse/nouveau "$EXB" $(cat neg-sse/objs.txt) > neg-sse/log 2>&1; then
      cat neg-sse/log >&2; echo "FATAL: NEGATIVE CONTROL (simd-sse) DID NOT FAIL" >&2; exit 1; fi
    grep -q 'FAIL (object): nv-nvkm_core_object.o' neg-sse/log \
      || { cat neg-sse/log >&2; echo "FATAL: negative control (simd-sse) failed for the wrong reason" >&2; exit 1; }
    echo "gate: negative control (simd-sse) FAILS as required" >&2
    OBJDUMP=gobjdump sh "$SG" nouveau "$EXB" $(cat objs.txt) > simd.log 2>&1 || { cat simd.log >&2; echo "FATAL: SIMD gate" >&2; exit 1; }
    grep -E '^(exempt|module|SIMD-GATE PASS)' simd.log >&2

    mkdir -p "$out/kernel/drv/amd64" "$out/share/nouveau"
    cp nouveau "$out/kernel/drv/amd64/nouveau"
    chmod 0555 "$out/kernel/drv/amd64/nouveau"
    # nouveau.conf (drm-card-base, selftest) and the devlink.tab(5) line that gives its DRM minors
    # /dev/dri/ names (the type-only rule i915's driver DB adds; a host without i915 needs it).
    cp "$N/port/nouveau.conf" "$N/port/devlink.tab" "$out/share/nouveau/"
    {
      echo "objects=$nobj nouveau=$nok/$nall undefined=$nund unresolved-proto=$np unresolved-kernel-nd=$nn"
      echo "non-interface-globals=$nleak collisions=$ncol/$nkall"
      echo "negctl-unresolved=$nneg negctl-simd-sse=FAIL"
      grep -E '^(exempt|module|SIMD-GATE PASS)' simd.log
      echo "obsd-drm=$(cat "$obsdDrm/OPENBSD_REV")"
    } > "$out/.nouveau-gate"
    cd /; find "$T" -depth -delete 2>/dev/null || true
    echo "=== nouveau-driver: module built, gate green ===" >&2
  '' ];
}
