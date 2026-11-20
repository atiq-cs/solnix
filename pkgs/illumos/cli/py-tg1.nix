# cli/py-tg1.nix -- tinygrad (MIT), lane tg1 (2026-11-19), on ../python.nix's buildPythonPackage, as ./py-dd1.nix.
#
# tinygrad's NV backend drives the nvidia-open RM's ioctls directly (/dev/nvidiactl, /dev/nvidia<N>, /dev/nvidia-uvm): no
# libcuda and no NVIDIA userspace.  On solnix that needs nvidiaOssCudaModules (nvidia_uvm, the GPL-2.0-only opt-in) loaded
# on the kernel it was built against.  The NV runtime picks autogen/nv_615.py for any 615.x RM; that file is regenerated
# here from 615.71.09, the RM solnix builds (../patches/tinygrad-nv615-615.71.09.patch).  The commit is master, since no
# release has nv_615 yet (v0.14.0 is from 2026-08-24).  No runtime dependency (pyproject.toml: dependencies = []).
#
# The NV backend's shader compiler is Mesa's NAK through tinymesa (../mesa-nvk, built on mesa-nvk's own Mesa 26.3.1), so
# DEV=NV:NAK needs no NVIDIA userspace.  tinygrad binds tinymesa through autogen/mesa.py, generated for 25.2.7; for 26.3.1
# this package carries that file regenerated (tinygrad-mesa-26.3.1.py: REGEN=1 against mesa-26.3.1 with libclang 20, as
# upstream generates it; a regen in the build, on the store libclang 23, drops struct fields NAK needs, measured) with its
# library name set to tinymesa's store path, and the tinygrad edits 26.x needs
# (../patches/tinygrad-mesa26-illumos.patch: nir_def.parent_instr and the builder's exact/fp_fast_math became
# nir_def_instr() and fp_math_ctrl in 26.1, nak_compile_shader took has_task_shader, a release Mesa has no
# nir_validate_shader, and the generator's 26.x nir_intrinsics*_h.py flag), plus platform.machine() "i86pc" as x86_64
# for the CPU device.  The in-build checks: a vector add on the emulated DEV=PYTHON device, and the same add and a 16x16
# matmul rendered for sm_86 and compiled by NAK.  NB: at run time libc must resolve to the 64-bit one
# (LD_LIBRARY_PATH=/lib/64; tinygrad's search finds /usr/lib's 32-bit libc.so.1 first).  New file: no served drv moves.
{ buildPythonPackage, setuptools, python3, chk, tinymesa }:
let
  rev = "cdada9035475330f99d4d7f58ba1c0548e76f77a";
in {
  tinygrad = buildPythonPackage {
    pname = "tinygrad"; version = "0.14.0-unstable-2026-11-19";
    src = { url = "https://codeload.github.com/tinygrad/tinygrad/tar.gz/${rev}";
            sha256 = "9d7d9ce927c450ba38adb96d747ea2d909c16816566aa0ef8c828ef852030cae"; };
    prep = ''
      patch -p1 --fuzz=0 < ${../patches/tinygrad-nv615-615.71.09.patch}
      grep -q "^NVB0CC_PMA_INSTANCE_BLOCK_SIZE" tinygrad/runtime/autogen/nv_615.py \
        && { echo "FATAL: nv_615.py is still the 615.78.08 one" >&2; exit 1; } || true
      patch -p1 --fuzz=0 < ${../patches/tinygrad-mesa26-illumos.patch}
      cp ${./tinygrad-mesa-26.3.1.py} tinygrad/runtime/autogen/mesa.py
      chmod u+w tinygrad/runtime/autogen/mesa.py
      sed -i "s#c.DLL('mesa', 'tinymesa_cpu' if DEV.renderer == 'LVP' else 'tinymesa',#c.DLL('mesa', '${tinymesa}/lib/amd64/libtinymesa.so',#" \
        tinygrad/runtime/autogen/mesa.py
      grep -q "'${tinymesa}/lib/amd64/libtinymesa.so'" tinygrad/runtime/autogen/mesa.py \
        || { echo "FATAL: mesa.py does not name the store tinymesa" >&2; exit 1; }
    '';
    build-system = [ setuptools ];
    pythonImportsCheck = [ "tinygrad" "tinygrad.runtime.ops_nv" "tinygrad.runtime.autogen.nv_615" "tinygrad.runtime.autogen.mesa" ];
    # a vector add on the pure-Python emulated device, and the size of the NV escape the RM must decode (CARD_INFO,
    # 64 x 72 bytes, sent unchanged: the illumos driver's size field is 14 bits, scripts/test-tinygrad-nv-ioctl.py)
    check = chk (builtins.concatStringsSep " " [
      ''cd "$W" && HOME="$W" XDG_CACHE_HOME="$W" DEV=PYTHON PYTHONPATH="$out/lib/python3.13/site-packages"''
      "${python3}/bin/python3 ${./tinygrad-check.py}"
    ]) "^\\[11\\.0, 22\\.0, 33\\.0\\] 4608$" + chk (builtins.concatStringsSep " " [
      ''cd "$W" && HOME="$W" XDG_CACHE_HOME="$W" DEV=PYTHON LD_LIBRARY_PATH=/lib/64''
      ''PYTHONPATH="$out/lib/python3.13/site-packages" ${python3}/bin/python3 ${./tinygrad-nak-check.py}''
    ]) "^PASS add sm_86 .* PASS matmul sm_86 ";
  };
}
