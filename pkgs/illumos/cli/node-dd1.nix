# cli/node-dd1.nix -- Node.js tools of the maintainer's nix-config (lane dd1, 2026-11-19): pyright, prettier and
# typescript-language-server, at the x86 queue jobs' (pname, target), on solnix's nodejs (desktop/gtk/devtools.nix).
#
# Departs from nixpkgs, which builds each from its git tag with pnpm or yarn (a fixed-output dependency fetch, then the project's
# bundler): solnix's nodejs ships no npm or corepack, and none of the three has a runtime dependency (each is one bundled file
# tree, measured: no `dependencies` in the published package.json; pyright's one optional dependency, fsevents, is macOS-only).
# So each installs its published npm registry tarball -- the bundle upstream's own release builds -- pinned by sha256, in
# nixpkgs' layout: lib/<name> holding the package, bin/ a wrapper that runs it on the store node (nixpkgs' makeWrapper).
# typescript-language-server gets nixpkgs' fallback tsserver (its default-fallbackTsserverPath.diff): typescript 6.0.3's
# tsserver.js, here at lib/node_modules/typescript (nixpkgs uses typescript_5; 6.0.3 is what its package.json asks for).
# A new file, so no served drv moves.
{ tools, world, nodejs }:
let
  fetchurl = import <nix/fetchurl.nix>;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  npm = name: version: sha256: fetchurl { url = "https://registry.npmjs.org/${name}/-/${baseNameOf name}-${version}.tgz"; inherit sha256; };
  # wrapper <bin> <entry js>: bin/<bin> runs <entry> on the store node (nixpkgs' makeWrapper --add-flags)
  wrapper = bin: entry: ''
    printf '#!/bin/sh\nexec %s %s "$@"\n' "${nodejs}/bin/node" "${entry}" > "$out/bin/${bin}"; chmod 755 "$out/bin/${bin}"
  '';
  pkg = { pname, version, script, check }: derivation {
    name = "${pname}-${version}"; inherit pname version tools world; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    args = [ "-c" ''
      set -eu; export PATH="$tools/bin:$world/bin:$world/usr/bin"; /usr/bin/bash ${../path-gate.sh}
      W=$PWD; export HOME=$W; mkdir -p "$out/bin" "$out/lib"
      ${script}
      ${check}
    '' ];
  };
  unpack = src: dir: ''mkdir -p "${dir}"; gzip -dc ${src} | tar xf - -C "${dir}" --strip-components=1 --no-same-owner'';
in {
  # pyright (MIT): Microsoft's Python type checker and language server.
  pyright = pkg { pname = "pyright"; version = "1.1.414";
    script = ''
      ${unpack (npm "pyright" "1.1.414" "bf5f473f6167c0d14175492c3263d783b4489a6956e1c06c18e15228e3a3fa42") "$out/lib/pyright"}
      ${wrapper "pyright" "$out/lib/pyright/index.js"}
      ${wrapper "pyright-langserver" "$out/lib/pyright/langserver.index.js"}
    '';
    check = ''
      printf 'x: int = "s"\n' > "$W/t.py"
      ${chk ''"$out/bin/pyright" --version'' "^pyright 1\\.1\\.414"}
      ${chk ''cd "$W" && "$out/bin/pyright" t.py'' "is not assignable to declared type \"int\""}
    ''; };
  # prettier (MIT): the opinionated code formatter.
  prettier = pkg { pname = "prettier"; version = "3.9.10";
    script = ''
      ${unpack (npm "prettier" "3.9.10" "9dc72045591793dff972432fb78722f7ab91aaa90a7fa8c1261ede55969246b7") "$out/lib/prettier"}
      ${wrapper "prettier" "$out/lib/prettier/bin/prettier.cjs"}
    '';
    check = ''
      ${chk ''"$out/bin/prettier" --version'' "^3\\.9\\.10$"}
      ${chk ''printf 'const  a = {b:1}\n' | "$out/bin/prettier" --stdin-filepath t.js'' "^const a = \\{ b: 1 \\};$"}
    ''; };
  # typescript-language-server (Apache-2.0 + MIT): the LSP server over tsserver, with nixpkgs' fallback tsserver (see the header).
  typescript-language-server = pkg { pname = "typescript-language-server"; version = "6.0.2";
    script = ''
      ${unpack (npm "typescript-language-server" "6.0.2" "d225b223a8a4764ecbd94bdba85d2ef185eaa7b9842a1a31c38c2bbe7f2fe9b9") "$out/lib/typescript-language-server"}
      ${unpack (npm "typescript" "6.0.3" "33cd0ee1beaa8c9e9d15a9da836c62ddea4c34a42d7c2d349dbc80d94165d22a") "$out/lib/node_modules/typescript"}
      f="$out/lib/typescript-language-server/lib/cli.mjs"
      [ "$(grep -c '    const fallbackVersionProvider = new TypeScriptVersionProvider(fallbackTsserverPath, this.logger);' "$f")" = 1 ] \
        || { echo "FATAL: typescript-language-server fallback anchor" >&2; exit 1; }
      sed -i "s@^    const fallbackVersionProvider = new TypeScriptVersionProvider(fallbackTsserverPath, this.logger);\$@    if (!fallbackTsserverPath) fallbackTsserverPath = \"$out/lib/node_modules/typescript/lib/tsserver.js\";\\n&@" "$f"
      ${wrapper "typescript-language-server" "$out/lib/typescript-language-server/lib/cli.mjs"}
    '';
    check = ''
      ${chk ''"$out/bin/typescript-language-server" --version'' "^6\\.0\\.2$"}
      grep -q "fallbackTsserverPath = \"$out/lib/node_modules/typescript/lib/tsserver.js\"" "$out/lib/typescript-language-server/lib/cli.mjs"
      ${chk ''${nodejs}/bin/node "$out/lib/node_modules/typescript/lib/tsc.js" --version'' "^Version 6\\.0\\.3$"}
    ''; };
}
