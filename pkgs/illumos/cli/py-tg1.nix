# cli/py-tg1.nix -- tinygrad (MIT), lane tg1 (2026-11-19), on ../python.nix's buildPythonPackage, as ./py-dd1.nix.
#
# tinygrad's NV backend drives the nvidia-open RM's ioctls directly (/dev/nvidiactl, /dev/nvidia<N>, /dev/nvidia-uvm): no
# libcuda and no NVIDIA userspace.  On solnix that needs nvidiaOssCudaModules (nvidia_uvm, the GPL-2.0-only opt-in) loaded
# on the kernel it was built against.  The NV runtime picks autogen/nv_615.py for any 615.x RM; that file is regenerated
# here from 615.71.09, the RM solnix builds (../patches/tinygrad-nv615-615.71.09.patch).  The commit is master, since no
# release has nv_615 yet (v0.14.0 is from 2026-08-24).  No runtime dependency (pyproject.toml: dependencies = []).
#
# NB: the NV backend also needs a shader compiler.  tinygrad's choices are NVIDIA's nvrtc or ptxas (proprietary: the
# user's own install, never in the base) or Mesa's NAK through tinymesa, which solnix does not build yet.  This package
# alone runs on DEV=PYTHON (DEV=CPU stops at "unsupported arch: 'i86pc'"); the in-build check exercises that backend and the
# NV runtime's import.  New file: no served drv moves.
{ buildPythonPackage, setuptools, python3, chk }:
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
    '';
    build-system = [ setuptools ];
    pythonImportsCheck = [ "tinygrad" "tinygrad.runtime.ops_nv" "tinygrad.runtime.autogen.nv_615" ];
    # a vector add on the pure-Python emulated device, and the size of the NV escape the RM must decode (CARD_INFO,
    # 64 x 72 bytes, sent unchanged: the illumos driver's size field is 14 bits, scripts/test-tinygrad-nv-ioctl.py)
    check = chk (builtins.concatStringsSep " " [
      ''cd "$W" && HOME="$W" XDG_CACHE_HOME="$W" DEV=PYTHON PYTHONPATH="$out/lib/python3.13/site-packages"''
      "${python3}/bin/python3 ${./tinygrad-check.py}"
    ]) "^\\[11\\.0, 22\\.0, 33\\.0\\] 4608$";
  };
}
