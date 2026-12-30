# pkgs.solnix.dmabuf-module -- misc/dmabuf (src/drm-port/dmabuf): the one
# dma-buf slot table every drm module registered with it shares, so a PRIME
# buffer fd of one GPU driver is recognised by another (hybrid M4).  i915 and
# nouveau link dmabuf/obsd_dmabuf.c (OpenBSD's fnew/fdinsert/fd_getfile on
# this table) in place of obsd-compat/obsd_file.c and name misc/dmabuf in
# _depends_on; mkGpuKernel lays the module next to i915.
#
# GATE (fail closed).  The build FAILS unless:
#   * test/run.sh passes: test_dmabuf_il (misc/dmabuf, obsd_dmabuf.c and the
#     dma-buf functions of the pinned OpenBSD drm_linux.c, cut unchanged, for
#     two registered drivers and one unregistered) exits 0, and each of its
#     three DMABUF_SABOTAGE negative controls exits 1;
#   * unresolved = 0 against the gate proto's and kernelNd's unix + genunix;
#   * the exported globals are exactly dmabuf.mapfile's (the entry points and
#     dmabuf_il.h), and none collides with a kernelNd global but _init/_fini/
#     _info;
#   * the module holds no SIMD or x87 instruction (built -mno-mmx -mno-sse).
# Negative control: the module + an object calling a symbol no kernel defines
# gives exactly one more unresolved symbol.
#
# OUTPUT: $out/kernel/misc/amd64/dmabuf, $out/.dmabuf-gate
{ gate, kernelNd, solnixDev, ld, obsdDrm
, kmodPath ? null
, pathGate ? null
, system ? "x86_64-solaris"
, portSrc ? builtins.path {
    path = ../../src/drm-port;
    name = "solnix-drm-port-dmabuf-src";
    # dmabuf/, the compat headers it compiles against, and the kernel model
    # its test shares with nvidia-drm's test_dmabuf
    filter = path: type:
      let
        base = toString ../../src/drm-port;
        rel = builtins.substring (builtins.stringLength base + 1) 1000 (toString path);
        top = builtins.head (builtins.split "/" rel);
        model = "nvidia-drm/test/dmabuf";
      in ((top == "dmabuf" || top == "obsd-compat")
          && !(type == "regular" && builtins.match ".*\\.o" (baseNameOf path) != null))
         || rel == "nvidia-drm" || rel == "nvidia-drm/test"
         || rel == model || builtins.substring 0 (builtins.stringLength model + 1) rel == model + "/";
  }
}:

derivation {
  name = "dmabuf-module"; pname = "dmabuf-module";
  inherit system gate kernelNd solnixDev ld portSrc obsdDrm;
  allowedReferences = [ ];
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  pathGate = if pathGate == null then "" else pathGate;

  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:$ld/usr/bin:$ld/bin:$PATH"
    [ -z "$pathGate" ] || PATH_GATE_ALLOW="" /usr/bin/bash "$pathGate"
    G="$gate/usr/include"
    [ -d "$G/sys" ] || { echo "FATAL: gate proto has no usr/include/sys" >&2; exit 1; }
    for t in gcc gobjdump; do command -v $t >/dev/null || { echo "FATAL: no $t" >&2; exit 1; }; done
    LDBIN="$ld/usr/bin/ld"
    [ -x "$LDBIN" ] || LDBIN=/usr/bin/ld
    [ -x "$LDBIN" ] || { echo "FATAL: no ld" >&2; exit 1; }
    NM=$(command -v nm || echo /usr/bin/nm)
    [ -x "$NM" ] || { echo "FATAL: no illumos nm" >&2; exit 1; }
    W=$(mktemp -d "''${TMPDIR:-/tmp}"/dmabuf-module.XXXXXX)
    cp -r "$portSrc" "$W/port"; chmod -R u+w "$W/port"
    P=$W/port; D=$P/dmabuf

    # --- the model test and its negative controls ------------------------------
    sh "$D/test/run.sh" "$obsdDrm" "$W/t" >&2 || { echo "FATAL: test_dmabuf_il" >&2; exit 1; }

    # --- compile and link ---------------------------------------------------------
    F="-m64 -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -D_KERNEL -ffreestanding -nostdinc -std=gnu11 -O2"
    F="$F -Wall -Werror -fno-strict-aliasing -I$P/obsd-compat -I$D -I$G -fmacro-prefix-map=$W/= -fmacro-prefix-map=$gate/=/"
    cd "$W"
    gcc $F -c "$D/dmabuf.c" -o dmabuf.o
    "$LDBIN" -r -Breduce -M "$D/dmabuf.mapfile" -o dmabuf dmabuf.o > ld.log 2>&1 || { cat ld.log >&2; exit 1; }

    # --- GATE: symbols ------------------------------------------------------------
    ksyms() { for k in "$1/platform/i86pc/kernel/amd64/unix" "$1/kernel/amd64/genunix"; do
        [ -f "$k" ] || { echo "FATAL: reference kernel $k missing" >&2; exit 1; }; $NM -p "$k"
      done | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u; }
    undef() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u; }
    defined() { $NM -p "$1" | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u; }
    ksyms "$gate" > ksyms-proto.txt; ksyms "$kernelNd" > ksyms-nd.txt
    undef dmabuf > undef.txt; defined dmabuf > defined.txt
    nund=$(grep -c . undef.txt || true)
    [ "$nund" -ge 20 ] || { echo "FATAL: only $nund undefined syms (nm printed too few)" >&2; exit 1; }
    printf 'extern int dmabuf_gate_negctl_nosuch(void);\nint dmabuf_gate_negctl(void) { return dmabuf_gate_negctl_nosuch(); }\n' > negctl.c
    gcc -m64 -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -ffreestanding -nostdinc -c -o negctl.o negctl.c
    "$LDBIN" -r -o dmabuf-negctl dmabuf negctl.o
    nneg=$(undef dmabuf-negctl | comm -23 - ksyms-nd.txt | grep -c . || true)
    nreal=$(comm -23 undef.txt ksyms-nd.txt | grep -c . || true)
    [ "$nneg" -eq $((nreal + 1)) ] || { echo "FATAL: negative control (unresolved): $nneg, want $((nreal + 1))" >&2; exit 1; }
    echo "gate: negative control (unresolved) FAILS as required: +1" >&2
    np=$(comm -23 undef.txt ksyms-proto.txt | grep -c . || true); nn=$(comm -23 undef.txt ksyms-nd.txt | grep -c . || true)
    echo "gate: undefined=$nund unresolved-vs-proto=$np unresolved-vs-kernel-nd=$nn" >&2
    [ "$np" -eq 0 ] && [ "$nn" -eq 0 ] || { comm -23 undef.txt ksyms-nd.txt >&2; echo "FATAL: unresolved symbols" >&2; exit 1; }
    awk '/global:/ {g = 1; next} /local:/ {g = 0} g && /;/ {gsub(/[ \t;]/, ""); print}' "$D/dmabuf.mapfile" | sort > want.txt
    cmp -s want.txt defined.txt || { diff want.txt defined.txt >&2; echo "FATAL: exports differ from dmabuf.mapfile" >&2; exit 1; }
    find "$kernelNd/platform" "$kernelNd/kernel" "$kernelNd/usr/kernel" -type f 2>/dev/null \
      | while read -r f; do gnm -g --defined-only "$f" 2>/dev/null || true; done | awk '{print $3}' | sort -u > ksyms-all.txt
    nkall=$(grep -c . ksyms-all.txt || true)
    [ "$nkall" -ge 10000 ] || { echo "FATAL: only $nkall kernel globals: refusing a vacuous collision gate" >&2; exit 1; }
    comm -12 defined.txt ksyms-all.txt | grep -v -E '^(_init|_fini|_info)$' > collide.txt || true
    ncol=$(grep -c . collide.txt || true)
    [ "$ncol" -eq 0 ] || { cat collide.txt >&2; echo "FATAL: name collisions" >&2; exit 1; }
    # --- GATE: no SIMD/x87 ----------------------------------------------------------
    nsimd=$(gobjdump -d --no-show-raw-insn dmabuf | grep -c -E '%[xyz]mm|%mm[0-7]|%st|\bf(ld|st|nstcw|ldcw|xsave|xrstor)' || true)
    [ "$nsimd" -eq 0 ] || { echo "FATAL: $nsimd SIMD/x87 instructions" >&2; exit 1; }

    mkdir -p "$out/kernel/misc/amd64"
    cp dmabuf "$out/kernel/misc/amd64/dmabuf"; chmod 0555 "$out/kernel/misc/amd64/dmabuf"
    {
      echo "test=$(tail -1 "$W/t/test_dmabuf_il.out") negctl-test=3/3"
      echo "test-sg=$(tail -1 "$W/t/test_dmabuf_sg.out") negctl-test-sg=3/3"
      echo "undefined=$nund unresolved-proto=$np unresolved-kernel-nd=$nn exports=$(grep -c . defined.txt) collisions=$ncol/$nkall"
      echo "negctl-unresolved=$nneg simd=$nsimd obsd-drm=$(cat "$obsdDrm/OPENBSD_REV")"
    } > "$out/.dmabuf-gate"
    cd /; find "$W" -depth -delete 2>/dev/null || true
    echo "=== dmabuf-module: module built, gate green ===" >&2
  '' ];
}
