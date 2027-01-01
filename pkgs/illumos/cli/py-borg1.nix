# cli/py-borg1.nix -- borgbackup and the two Python libraries it needs that solnix lacked
# (lane clitools1): Cython (its build-system) and msgpack (its runtime, pure-Python mode).  On
# ../python.nix's buildPythonPackage, as ./py-dd1.nix.  A new file, so no served drv moves; x86
# only, as cdd1p.  borg's six core C extensions compile against the store libcrypto/lz4/zstd/
# xxhash passed as `deps` (buildPythonPackage puts them in the extension's RUNPATH and on the
# compiler's -I/-L via mk-src-pkg), located through the BORG_*_PREFIX env vars (so borg's
# setup.py needs neither the `pkgconfig` Python package nor a working pkg-config).
{ buildPythonPackage, buildPythonApplication, setuptools, setuptools-scm, wheel, packaging, chk,
  openssl, lz4, zstd, xxhash }:
let
  pypi = n: v: sha256: { url = "https://files.pythonhosted.org/packages/source/${builtins.substring 0 1 n}/${n}/${n}-${v}.tar.gz"; inherit sha256; };
in rec {
  # Cython (Apache-2.0): the .pyx -> .c compiler borg's build-system requires (Cython>=3.0.3).
  # Pure-Python install: setup.py builds optional C accelerator modules only when it can, and
  # Cython runs without them, so no C compile is forced here (as nixpkgs' Cython_3, reduced).
  cython = buildPythonApplication {
    pname = "Cython"; version = "3.3.2";
    src = pypi "cython" "3.3.2" "e789d9fd939b74fb8c572fc2b689e3b14bd141ba95243693a546064c8179a1d3";
    build-system = [ setuptools ]; pythonImportsCheck = [ "Cython" "Cython.Build" ];
    # setup.py compiles accelerator .so files unless this is set.  They would name $out, and the wheel's RECORD hashes them
    # before the strip, so --check differs.  The pure-Python compiler is all borg needs.
    prep = ''export NO_CYTHON_COMPILE=true'';
    check = chk ''"$out/bin/cython" --version 2>&1'' "^Cython version 3\\.3\\.2";
  };
  # msgpack (Apache-2.0): borg's on-disk/transport serialiser (borg pins >=1.0.3,<=1.2.1).
  # MSGPACK_PUREPYTHON=1 skips the msgpack._cmsgpack C extension (a Cython-built accelerator):
  # the pure-Python Packer/Unpacker are correct, if slower, and need no C toolchain.
  msgpack = buildPythonPackage {
    pname = "msgpack"; version = "1.2.1";
    src = pypi "msgpack" "1.2.1" "04c721c2c7448767e9e3f2520a475663d8ee0f09c31890f6d2bd70fd636a9647";
    build-system = [ setuptools ]; pythonImportsCheck = [ "msgpack" ];
    prep = ''export MSGPACK_PUREPYTHON=1'';
  };
  # borgbackup (BSD-3-Clause): the deduplicating backup program (the maintainer's `borg`).  Built
  # WITHOUT the FUSE mount feature (illumos has no pyfuse3/llfuse): borg's core create/extract/
  # list/check do not need it, only `borg mount` does.  On illumos sys.platform is "sunos5", so
  # borg's platform layer falls back to src/borg/platform/base.py (no xattr/acl/bsdflags) and
  # setup.py builds only the six portable C extensions (crypto/compress/hashindex/item/chunker/
  # checksums) plus borg.platform.posix (wchar), not the linux/freebsd/darwin ones.
  borgbackup = buildPythonApplication {
    pname = "borgbackup"; version = "1.4.5";
    src = { url = "https://codeload.github.com/borgbackup/borg/tar.gz/refs/tags/1.4.5";
            sha256 = "ce7aa6ec25029a2878b660d7e38f2720dc16fcf2b5c80780d4bf7494d4b29c04"; };
    build-system = [ setuptools setuptools-scm wheel cython ];
    dependencies = [ msgpack packaging ];
    deps = [ openssl lz4 zstd xxhash ];
    prep = ''
      export SETUPTOOLS_SCM_PRETEND_VERSION=1.4.5
      # the store C libraries, for borg's setup.py (it prefers these over pkg-config)
      export BORG_OPENSSL_PREFIX=${openssl} BORG_LIBLZ4_PREFIX=${lz4} BORG_LIBZSTD_PREFIX=${zstd} BORG_LIBXXHASH_PREFIX=${xxhash}
      # the stores keep libraries in lib/amd64, not lib/ (borg's setup.py looks under <prefix>/lib)
      export LDFLAGS="-L${openssl}/lib/amd64 -L${lz4}/lib/amd64 -L${zstd}/lib/amd64 -L${xxhash}/lib/amd64"
      # pkgconfig is listed in build-system.requires but only used when BORG_*_PREFIX is unset; drop
      # it so pyproject-build's dependency check passes without the `pkgconfig` Python package
      grep -q '"pkgconfig"' pyproject.toml || { echo "FATAL: borg pkgconfig anchor" >&2; exit 1; }
      sed -i 's/, "pkgconfig"//' pyproject.toml
    '';
    pythonImportsCheck = [ "borg" "borg.crypto.low_level" "borg.compress" "borg.hashindex" "borg.chunker" "borg.item" ];
    check = chk ''"$out/bin/borg" --version 2>&1'' "^borg 1\\.4\\.5";
  };
}
