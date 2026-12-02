# cli/go-tools2.nix -- Go tools of the maintainer's floki home that lixi lacked (lane tools2, 2026-12-02), as ./go-lsp1.nix:
# nixpkgs 7f81d69 attrs that miss only buildGoModule, on goPkg storeOnly. version, ldflags and the completions are nixpkgs'.
# The source is pinned by sha256 (its unpacked tree's NAR hash = nixpkgs' src hash, measured), the vendor dir by the NAR hash
# of our go mod vendor FOD (measured). Statically linked (CGO=0). A new file: no served drv moves.
{ goPkg, go_1_27, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pkg = a: goPkg ({ storeOnly = true; } // a);
in {
  # k9s (Apache-2.0): a terminal UI for Kubernetes clusters. nixpkgs' ldflags (version, commit = the tag, date pinned to the
  # epoch), its bash/zsh completions and the skins in share/k9s/skins. Departs from nixpkgs in two places. Its netcgo tag needs
  # cgo, and goPkg is CGO=0, so the resolver is Go's own (it reads /etc/resolv.conf and /etc/nsswitch.conf, as on a NixOS
  # static build). And the optional image vulnerability scan (internal/vul, off unless k9s.imageScans.enable is set) is left
  # out: it links grype and syft, whose containerd, fifo and modernc sqlite dependencies have no illumos port (measured:
  # undefined syscall.Mkfifo, unix.Lsetxattr, the sqlite lib's per-OS tables). prep splits grype's one use out of scan.go into
  # a !illumos file and swaps scanner.go for ./go-fixups/k9s-vul-illumos.go, a scanner that never initializes, so with scans
  # enabled k9s logs why and shows no vulnerability column (the path k9s takes when grype's database fails to load).
  # prep also fixes godirwalk 1.17.0 (the plugin dir walk) for illumos, where syscall.Dirent's Name is [1]int8: it copies
  # sizeof(Dirent) bytes of each entry into a local and reads the name out of the copy, past its end, so names came back cut
  # short ("snippe" for snippet.1.yaml) and every plugin under plugins/ failed to load (k9s's TestPluginLoadSymlink and
  # TestMultiplePluginFilesLoad caught it). The name is read from the entry in the getdents buffer instead.
  # Check: k9s's own test suite (`go test ./...`, as nixpkgs' doCheck). Its tests, test helper and test configs write fixed
  # /tmp paths (/tmp/test-config, /tmp/k9s-test, ...): NixOS gives each build a private /tmp, an illumos build shares the
  # host's, so those collide between builder users and between a build and its --check (measured on x1: EACCES on a
  # nixbld1-owned /tmp/test-config). The check runs the suite on a copy of the tree with those paths moved under the build
  # dir. Then `version -s` with a scratch HOME (k9s creates its config and log dirs there), and `info`, which prints the
  # config paths it resolved.
  k9s = pkg { goPkgs = go_1_27; pname = "k9s"; version = "0.51.0";
    src = gh "derailed/k9s" "refs/tags/v0.51.0" "e2c3851c909b87f9cfafa262e426f4a89023ca4e745cba5cab6d0153f76e7dcd";
    vendorHash = "sha256-7FCg2/ALYxHCENWo27vc0UzbnrvBuQhVouJFd/I3ccE="; subPkgs = ".";
    prep = ''d=internal/vul
      grep -q '^func (s \*Scan) run(mm \*match.Matches, store vulnerability.MetadataProvider) error {$' $d/scan.go &&
        grep -q '^func NewImageScanner(cfg config.ImageScans, l \*slog.Logger) \*imageScanner {$' $d/scanner.go &&
        ! grep -q '^//go:build' $d/scan.go $d/scanner.go || { echo "FATAL: k9s vul anchors" >&2; exit 1; }
      { printf '//go:build !illumos\n\npackage vul\n\nimport (\n\t"strings"\n\n\t"github.com/anchore/grype/grype/match"\n\t"github.com/anchore/grype/grype/vulnerability"\n)\n\n'
        sed -n '/^func (s \*Scan) run(/,/^}/p' $d/scan.go; } > $d/scan_grype.go
      sed -i -e '/^func (s \*Scan) run(/,/^}/d' -e '/^\t"strings"$/d' -e '/"github.com\/anchore\/grype\/grype\/\(match\|vulnerability\)"/d' $d/scan.go
      sed -i '1i //go:build !illumos\n' $d/scanner.go
      cp ${./go-fixups/k9s-vul-illumos.go} $d/scanner_illumos.go
      v=vendor/github.com/karrick/godirwalk
      grep -q '^github.com/karrick/godirwalk v1.17.0$' <(sed -n 's/^# //p' vendor/modules.txt) &&
        [ "$(grep -c '^		copy((\*\[unsafe.Sizeof(syscall.Dirent{})\]byte)(unsafe.Pointer(&sde))\[:\], workBuffer)$' $v/readdir_unix.go)" = 1 ] &&
        [ "$(grep -c '^		nameSlice := nameFromDirent(&sde)$' $v/readdir_unix.go)" = 1 ] &&
        [ "$(grep -c '^		copy((\*\[unsafe.Sizeof(syscall.Dirent{})\]byte)(unsafe.Pointer(&s.sde))\[:\], s.workBuffer)$' $v/scandir_unix.go)" = 1 ] &&
        [ "$(grep -c '^		nameSlice := nameFromDirent(&s.sde)$' $v/scandir_unix.go)" = 1 ] || { echo "FATAL: godirwalk dirent anchors" >&2; exit 1; }
      sed -i -e 's|^		copy((\*\[unsafe.Sizeof(syscall.Dirent{})\]byte)(unsafe.Pointer(&sde))\[:\], workBuffer)$|&\n		dp := (*syscall.Dirent)(unsafe.Pointer(\&workBuffer[0]))|' -e 's|^		nameSlice := nameFromDirent(&sde)$|		nameSlice := nameFromDirent(dp)|' $v/readdir_unix.go
      sed -i -e 's|^		copy((\*\[unsafe.Sizeof(syscall.Dirent{})\]byte)(unsafe.Pointer(&s.sde))\[:\], s.workBuffer)$|&\n		dp := (*syscall.Dirent)(unsafe.Pointer(\&s.workBuffer[0]))|' -e 's|^		nameSlice := nameFromDirent(&s.sde)$|		nameSlice := nameFromDirent(dp)|' $v/scandir_unix.go'';
    ldflags = "-s -X github.com/derailed/k9s/cmd.version=0.51.0 -X github.com/derailed/k9s/cmd.commit=refs/tags/v0.51.0 -X github.com/derailed/k9s/cmd.date=1970-01-01T00:00:00Z";
    man = ''mkdir -p $out/share/bash-completion/completions $out/share/zsh/site-functions $out/share/k9s/skins
      export HOME="$NIX_BUILD_TOP/k9s-home" K9S_LOGS_DIR="$NIX_BUILD_TOP/k9s-logs"; mkdir -p "$HOME" "$K9S_LOGS_DIR"
      $out/bin/k9s completion bash > $out/share/bash-completion/completions/k9s
      $out/bin/k9s completion zsh > $out/share/zsh/site-functions/_k9s
      for f in $out/share/bash-completion/completions/k9s $out/share/zsh/site-functions/_k9s; do
        [ -s "$f" ] || { echo "FATAL: k9s completion $f" >&2; exit 1; }; done
      cp skins/*.yaml $out/share/k9s/skins/'';
    check = ''
      cp -R "$W/src/tree" "$W/t"; mkdir "$W/tmp"; cd "$W/t"
      f=$(grep -rlF /tmp/ --include='*_test.go' --include=test_helpers.go --include='*.yaml' internal cmd | grep -v /render/testdata/)
      [ "$(echo "$f" | wc -l)" = 16 ] || { echo "FATAL: k9s test /tmp anchors" >&2; exit 1; }
      sed -i "s|\([\" ]\)/tmp/|\1$W/tmp/|g" $f
      HOME="$W/th" "$go/bin/go" test -trimpath ./... > "$W/test.log" 2>&1 ||
        { grep -E -A12 "^(--- FAIL|panic)" "$W/test.log" | head -60 >&2; tail -5 "$W/test.log" >&2; exit 1; }
      cd "$W"
      echo "TEST-OK: $(grep -c "^ok " "$W/test.log") packages ok" >&2
      ${chk ''HOME="$W/h" K9S_LOGS_DIR="$W/l" "$out/bin/k9s" version -s'' "^Version +0\\.51\\.0$"}
      ${chk ''HOME="$W/h" K9S_LOGS_DIR="$W/l" "$out/bin/k9s" info'' "Skins.*k9s/skins"}
    ''; };
}
