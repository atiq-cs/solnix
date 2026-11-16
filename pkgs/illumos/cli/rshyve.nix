# cli/rshyve.nix -- rshyve, TritonDataCenter's userspace bhyve VMM in Rust (MPL-2.0), and the libtpms it links (rshy1 lane, 2026-11-16).
# A new file: no served drv moves. In the Rust tier (x86 only): rshyve drives the illumos vmm(4D) driver.
{ base, mkSrcPkg, world, openssl, pkgconf, hostTools, autoreconfTools, autoreconf, gnupatch, cargoPkg, chk, ... }:
let
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  rev = "69173e4c0f2621b56502dabe87e47b4353774fba";   # rshyve master, 2026-09-27 (the repo has no tags)
  # rshyve's illumos patches for libtpms (third_party/libtpms-illumos/patches at rev), each by its sha256
  tpmsPatch = n: sha256: fetch "https://raw.githubusercontent.com/TritonDataCenter/rshyve/${rev}/third_party/libtpms-illumos/patches/${n}.patch" sha256;
in rec {
  # libtpms (BSD-3-Clause): the TPM 1.2/2.0 emulation library, as nixpkgs f4a03c0: the same rev 521c5107 that rshyve's
  # third_party/libtpms submodule pins, --with-openssl --with-tpm2, shared, nixpkgs' GCC 15 patch (upstream 2d9b00c4); plus rshyve's
  # three illumos patches, and its illumos CFLAGS (crates/vmm-tpm-sys/src/platform_flags.rs). illumos ld has no --version-script, so
  # configure's probe says no and the library would export every symbol unversioned: force it on, and version-script-mapfile.sh
  # translates libtpms.syms (the LIBTPMS_0.5.1/0.6.0/0.10.0 nodes, as on Linux).
  libtpms = mkSrcPkg {
    pname = "libtpms"; version = "0.10.2-unstable-2026-05-06";
    src = { url = "https://codeload.github.com/stefanberger/libtpms/tar.gz/521c51073fe6f7c56023db78e56961fcaf7906e8";
            sha256 = "db34a1b541e6fe3ca4192d87da10d7c0f91a00606161df8e2bae9ae463914f78"; };
    deps = [ world openssl ]; nativeTools = autoreconfTools ++ [ gnupatch pkgconf ] ++ hostTools;
    docOutputs = [ "man" ];
    build = ''
      for p in ${fetch "https://github.com/stefanberger/libtpms/commit/2d9b00c4e42677cd0a9b67344f4d873ddc409a21.patch" "361abb292a92727188e3f94c7b7fb8f135cfe0052951c375572b9722c491e05d"} \
               ${tpmsPatch "0001-illumos-strchr" "1cfeee278486a77254f6c7aaf98b96c662b2440efb672348825eef523294f05d"} \
               ${tpmsPatch "0002-illumos-endian" "00a988fe3fa7fffab9a557a7bc9822755e73ad8d3f06a314ad5c072c57a45982"} \
               ${tpmsPatch "0003-require-openssl-rsa" "3409660b6c6090f0920af53fe9721a2991a8b49b51a2a79675246373cc289023"}; do
        patch -p1 --no-backup-if-mismatch < "$p" >&2 || { echo "FATAL: libtpms patch $p" >&2; exit 1; }
      done
      [ "$(grep -c '^have_version_script="no"$' configure.ac)" -eq 1 ] || { echo "FATAL: libtpms version-script anchor" >&2; exit 1; }
      sed -i 's/^have_version_script="no"$/have_version_script="yes"/' configure.ac
      # the tests' file-size helper takes GNU stat only on Linux/Cygwin/GNU (BSD's stat -f%z otherwise): the store stat is GNU coreutils'
      [ "$(grep -c '(Linux|CYGWIN_NT-|GNU)' tests/common)" -eq 1 ] || { echo "FATAL: libtpms tests/common anchor" >&2; exit 1; }
      sed -i 's/(Linux|CYGWIN_NT-|GNU)/(Linux|CYGWIN_NT-|GNU|SunOS)/' tests/common
      ${autoreconf}
      "$BASH" ${../version-script-mapfile.sh} wrap
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-openssl --with-tpm2 \
        CFLAGS="-O2 -D_POSIX_C_SOURCE=200809L -D_XOPEN_SOURCE=700 -D__EXTENSIONS__" >&2
      gmake -j8 >&2
      # libtpms' own suite (nixpkgs runs none): the TPM 2 self-test, PCR read, CreatePrimary, the two CVE regressions, ...
      # the real suite is tests/; src's check-local links `-nostdlib -ltpms` with no object, so illumos ld cannot tell the ELF class
      # ("wrong ELF class: ELFCLASS64", measured): its no-undefined-symbols check is `ldd -r` on the installed library below.
      r=0; gmake -C tests -j8 check > "$W/tpms-check.out" 2>&1 || r=$?
      grep -E '^(PASS|FAIL|ERROR|SKIP|XFAIL|XPASS): |^# [A-Z]+: ' "$W/tpms-check.out" >&2 || true
      if [ "$r" -ne 0 ] || ! grep -q '^# PASS: *[1-9]' "$W/tpms-check.out" || ! grep -q '^# FAIL: *0$' "$W/tpms-check.out"; then
        echo "FATAL: libtpms check rc=$r" >&2; for f in tests/*.log; do grep -q '^FAIL' "$f" 2>/dev/null && { echo "== $f" >&2; head -8 "$f" >&2; }; done; exit 1
      fi
      gmake install >&2
      L="$out/lib/amd64/libtpms.so"
      ( unset LD_LIBRARY_PATH; /usr/bin/ldd -r "$L" ) > "$W/ldd-r.out" 2>&1 || { echo "FATAL: ldd -r $L" >&2; head "$W/ldd-r.out" >&2; exit 1; }
      [ "$(grep -c 'not found' "$W/ldd-r.out")" -eq 0 ] && grep -q 'libcrypto.so.3 =>' "$W/ldd-r.out" || { echo "FATAL: $L has unresolved symbols" >&2; head "$W/ldd-r.out" >&2; exit 1; }
      for s in LIBTPMS_0.5.1:TPMLIB_MainInit LIBTPMS_0.6.0:TPMLIB_SetState LIBTPMS_0.10.0:TPMLIB_SetProfile; do
        /usr/bin/pvs -dos "$L" | grep -q "[[:space:]]''${s%%:*}: ''${s#*:};$" || { echo "FATAL: $L lacks $s" >&2; /usr/bin/pvs -do "$L" >&2; exit 1; }
      done
      printf '#include <stdio.h>\n#include <libtpms/tpm_library.h>\nint main(void){ printf("libtpms %%06x\\n", (unsigned)TPMLIB_GetVersion()); return 0; }\n' > "$W/t.c"
      "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" -ltpms -Wl,-R,"$out/lib/amd64" -o "$W/t"
      ${chk ''"$W/t"'' "^libtpms 000b00$"}   # 0.11.0: the version AC_INIT has at this rev
    '';
  };

  # rshyve (MPL-2.0): the bhyve-brand command line (a drop-in for /usr/sbin/bhyve) and firehyve, from the cargo workspace at rev.
  # NixOS's way with a vendored C library: link the store one. vmm-tpm-sys's build.rs copies the libtpms submodule, patches,
  # configures and builds it static; here it links pkgs.solnix.libtpms (above: the same rev and patches) instead, so the source
  # tarball's empty submodule is never read. The bins' build.rs ask git for the commit (no .git in a tarball): the rev's short form.
  rshyve = cargoPkg {
    pname = "rshyve"; version = "0.1.0-unstable-2026-09-27";
    src = { url = "https://codeload.github.com/TritonDataCenter/rshyve/tar.gz/${rev}";
            sha256 = "e0382a73c1f3e3d3282c9fb959090395693d7f336c5c5b28f955fdd2cd71ea33"; };
    vendorHash = "sha256-5X6l3M1TmRWcZ2HhfivTe3aiiw6KLckcqen8Sz0rSSI=";
    # libxml2: the dladm crate links the world's libdladm, which NEEDs libpool, and gcc's own search finds the gate proto's libpool
    # first (RUNPATH /usr/gcc/10: "libxml2.so.16 ... not found", measured); the store libxml2 is the world's own (its lib-64 link)
    bins = "rshyve firehyve"; libs = [ libtpms base.libxml2 ];
    prep = ''
      "$python3/bin/python3" - <<'PY'
import sys
def edit(p, o, n):
    s = open(p).read()
    if s.count(o) != 1: sys.exit("FATAL: anchor %r in %s: %d matches" % (o[:60], p, s.count(o)))
    open(p, "w").write(s.replace(o, n))
# solnix: the store libtpms (pkgs.solnix.libtpms) instead of a copy of the submodule built here; upstream's main stays, unused
edit("crates/vmm-tpm-sys/build.rs", "fn main() {\n", "fn main() {\n"
     "    println!(\"cargo:rustc-link-search=native=${libtpms}/lib/amd64\");\n"
     "    println!(\"cargo:rustc-link-lib=dylib=tpms\");\n"
     "}\n#[allow(dead_code)]\nfn upstream_main() {\n")
for b in ("bin/rshyve/build.rs", "bin/firehyve/build.rs"):
    edit(b, '"unknown".to_string()', '"${builtins.substring 0 7 rev}".to_string()')
PY
    '';
    check = chk ''"$out/bin/rshyve" --version'' "^rshyve 0\\.1\\.0 \\(${builtins.substring 0 7 rev}\\)$"
      + chk ''"$out/bin/firehyve" --version'' "^firehyve 0\\.1\\.0 \\(${builtins.substring 0 7 rev}\\)$" + ''
      # rshyve's own tests (its docs/testing.md: cargo test --workspace --locked --no-fail-fast), in the dev profile, except:
      #  - doctests: rust199 is built with tools = ["cargo"] (../rust-src-build.sh), no rustdoc, so --lib --bins --tests;
      #  - vmm_core's tests/autodestruct.rs (2 tests): they create a VM on /dev/vmm (ENOENT here; a bhyve-capable host only);
      #  - vmm_virtio fs::server::tests::o_trunc_still_works_on_a_writable_share: a read-write reopen through /proc/self/fd,
      #    which illumos pr_open refuses unprivileged (EACCES as a nixbld user, measured; passthrough/sys.rs says the VMM runs as root).
      cd "$W/src/s"; r=0; T="cargo test --offline --locked --no-fail-fast -j $J"
      grep -q 'fn o_trunc_still_works_on_a_writable_share' crates/vmm-virtio/src/fs/server/tests.rs || { echo "FATAL: skip anchor" >&2; exit 1; }
      { $T --workspace --exclude vmm_core --exclude vmm_virtio --lib --bins --tests || r=$?
        $T -p vmm_core --lib --bins || r=$?
        $T -p vmm_virtio --lib --bins --tests -- --skip fs::server::tests::o_trunc_still_works_on_a_writable_share || r=$?
      } > "$W/test.log" 2>&1
      grep -E '^test result: ' "$W/test.log" | awk '{p+=$4; f+=$6; i+=$8} END {print "rshyve tests: " NR " suites, " p " passed, " f " failed, " i " ignored"}' >&2
      if [ "$r" -ne 0 ] || grep -q -E '^test .* FAILED$|could not compile' "$W/test.log"; then
        echo "FATAL: rshyve tests rc=$r" >&2
        grep -E '^test .* FAILED$|could not compile|^error: ' "$W/test.log" | head -40 >&2
        awk '/panicked at/{p=4} p&&p--' "$W/test.log" | head -16 >&2
        exit 1
      fi
    '';
  };
}
