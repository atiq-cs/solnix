# The RISC-V port's kernel (src/riscv/uts, plus the virtio-gpu and /dev/fb seam in
# src/riscv-port/rp64/kernel), cross-built on Linux with the bare-metal riscv64 gcc of the pinned
# host nixpkgs.  The port has no package set; this is its one derivation, and tests.bootSmp1
# boots what it builds.
#
# The build runs src/riscv/uts/build-unix.sh as it stands, so the source list and the flags
# stay in that script.  The embedded userland (uts/user_elfs.h) is a committed build output
# and is consumed as committed.
{ pkgs }:
let
  inherit (pkgs) lib;

  # Boot KERNEL on one emulated hart, with the qemu arguments of build-unix.sh's own boot step,
  # and fail unless the console shows every gate's PASS line, the milestone line, and the login
  # prompt.  Note that the prompt alone proves little: a kernel that has lost a gate still
  # reaches it (tests.bootSmp1Negative).
  #
  # NB: one hart only.  This check does not cover SMP, and SMP is not healthy.  Measured on
  # 2026-12-26 with this kernel and qemu 11.1.1: under qemu's default multi-threaded TCG, 8 of
  # 94 boots at -smp 4 and -smp 8 did not reach the login prompt within limits of 60 to 600 s
  # (6 were still in the icachetest gate, which takes minutes when its process is not moved
  # between harts; 2 stopped after the pipes gate).  At -smp 4 with -accel tcg,thread=single
  # all 460 reached the prompt but 2 failed a gate (fptest once, icachetest once).  At -smp 1,
  # 1020 of 1020 printed every line required here.  On one hart icachetest prints SKIP,
  # so it has no line below.
  bootSmp1 = kernel: pkgs.runCommand "solnix-riscv64-kernel-boot-smp1" {
    nativeBuildInputs = [ pkgs.qemu ];
  } ''
    # The 1 MiB test disk build-unix.sh makes.
    dd if=/dev/zero of=disk.img bs=512 count=2048 status=none
    printf 'SOLNIX-RISCV-ROOTFS-R-P6\0' | dd of=disk.img bs=1 seek=0 conv=notrunc status=none
    printf '\x55\xaa' | dd of=disk.img bs=1 seek=510 conv=notrunc status=none

    timeout -s KILL 120 qemu-system-riscv64 -machine virt -smp 1 -nographic -bios default \
      -kernel ${kernel}/unix -global virtio-mmio.force-legacy=false \
      -drive file=disk.img,if=none,id=hd0,format=raw -device virtio-blk-device,drive=hd0 \
      -netdev user,id=n0 -device virtio-net-device,netdev=n0 \
      -device virtio-gpu-device < /dev/null > console.log 2>&1 &

    # The kernel waits at the login prompt for ever, so stop qemu once the prompt shows.
    while kill -0 $! 2>/dev/null && ! grep -aqF 'solnix-riscv login:' console.log; do
      sleep 1
    done
    kill $! 2>/dev/null || true
    wait

    missing=0
    while IFS= read -r marker; do
      grep -aqF -- "$marker" console.log || { echo "missing marker: $marker"; missing=1; }
    done <<'MARKERS'
    [sdhci] model selftest: PASS
    TP GATE PASS
    SOCKTEST PASS
    POLLTEST PASS
    PORTTEST PASS
    FPTEST PASS
    FBTEST PASS
    MINIWL PASS
    NEWLIBTEST PASS
    [R-P12] milestones reached
    solnix-riscv login:
    MARKERS
    if [ "$missing" = 1 ]; then
      echo "--- last 40 console lines ---"
      tail -n 40 console.log
      exit 1
    fi
    mkdir $out
    cp console.log $out/
  '';
in
pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
  name = "solnix-riscv64-kernel";

  # Only the two directories the build reads, at their paths in the repository (build-unix.sh
  # reaches rp64/kernel by a relative path), so unrelated commits do not rebuild the kernel.
  src = lib.fileset.toSource {
    root = ../../..;
    fileset = lib.fileset.unions [
      ../../../src/riscv/uts
      ../../../src/riscv-port/rp64/kernel
    ];
  };
  # build-unix.sh finds rp64/kernel only when it is started as ./build-unix.sh from uts.
  sourceRoot = "source/src/riscv/uts";

  nativeBuildInputs = [ pkgs.pkgsCross.riscv64-embedded.stdenv.cc ];
  # A freestanding kernel gets the flags its build script passes and no others.
  hardeningDisable = [ "all" ];

  # build-unix.sh runs this helper through its "#!/usr/bin/env bash" line.
  postPatch = ''
    patchShebangs mmio-noamo-check.sh
  '';

  # QEMU=true turns the script's closing boot step into a no-op.  That step ignores qemu's exit
  # status and reads nothing from the console; tests.bootSmp1 is the boot test.
  buildPhase = ''
    runHook preBuild
    QEMU=true bash ./build-unix.sh
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -D -m 0644 unix $out/unix
    runHook postInstall
  '';

  passthru.tests = {
    bootSmp1 = bootSmp1 finalAttrs.finalPackage;

    # Negative control for bootSmp1: take /bin/fptest out of the kernel's root file system.
    # That kernel still boots to the login prompt, and bootSmp1 must fail on it for the one
    # missing FPTEST PASS line and nothing else.
    bootSmp1Negative = pkgs.runCommand "solnix-riscv64-kernel-boot-smp1-negative" {
      failed = pkgs.testers.testBuildFailure (bootSmp1 (finalAttrs.finalPackage.overrideAttrs
        (old: {
          postPatch = old.postPatch + ''
            substituteInPlace rootfs.c \
              --replace-fail '"/bin/fptest"' '"/bin/fptest.gone"'
          '';
        })));
    } ''
      grep -F 'missing marker: FPTEST PASS' $failed/testBuildFailure.log
      [ "$(grep -c 'missing marker' $failed/testBuildFailure.log)" = 1 ]
      touch $out
    '';
  };
})
