# cli/go-lsp1.nix -- Go language servers of the maintainer's neovim (lane lsp1, 2026-11-28), as ./go-dd1.nix: nixpkgs attrs
# that miss only buildGoModule, on goPkg storeOnly. version, ldflags and subPackages are nixpkgs'. The source is pinned by
# sha256, the vendor dir by the NAR hash of our go mod vendor FOD (measured). Statically linked (CGO=0). A new file: no
# served drv moves.
{ goPkg, go_1_27, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pkg = a: goPkg ({ storeOnly = true; } // a);
  # lspInit <cmd>: an LSP `initialize` request over stdio must get a result with capabilities; the server is then killed
  # (./node-dd1.nix's check)
  lspInit = cmd: ''
    b='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
    { printf 'Content-Length: %d\r\n\r\n%s' "''${#b}" "$b"; sleep 5; } | ${cmd} > "$W/lsp.out" 2> "$W/lsp.err" &
    lp=$!; sleep 7; kill $lp 2> /dev/null || :; wait $lp 2> /dev/null || :
    ${chk ''cat "$W/lsp.out"'' "\"capabilities\""}
  '';
in {
  # sqls (MIT): the SQL language server (nixpkgs' sqls). Departs from nixpkgs, which builds it with cgo on Linux: here it
  # is CGO=0 like every goPkg, so two of its database drivers change. go-sqlite3 builds its own stub, which says at
  # connect time that it needs cgo. godror (Oracle) has no cgo-free build at all, and it needs Oracle's Instant Client at
  # run time, which solnix does not have: prep drops sqls's Oracle backend, which only registers itself from init().
  # PostgreSQL, MySQL, MSSQL, ClickHouse, Vertica and H2 are pure Go and work.
  sqls = pkg { goPkgs = go_1_27; pname = "sqls"; version = "0.2.48";
    src = gh "sqls-server/sqls" "refs/tags/v0.2.48" "dd8a27fc0ed440807969968ae4d6f9fa650c3bf6a827c1e69b70ec361b6657fc";
    vendorHash = "sha256-v6YNo1nv35oCO2Vslh0dv3M3ZqiLUjOHvajXcC4ohwM="; subPkgs = ".";
    ldflags = "-s -w -X main.version=0.2.48 -X main.revision=v0.2.48";
    prep = ''grep -qF 'RegisterOpen("oracle", oracleOpen)' internal/database/oracle.go || { echo "FATAL: sqls oracle anchor" >&2; exit 1; }
      rm internal/database/oracle.go internal/database/oracle_test.go'';
    check = ''
      ${chk ''"$out/bin/sqls" --version'' "Version:0\\.2\\.48, Revision:v0\\.2\\.48"}
      ${lspInit ''"$out/bin/sqls"''}
    ''; };
}
