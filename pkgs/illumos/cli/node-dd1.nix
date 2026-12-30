# cli/node-dd1.nix -- Node.js tools of the maintainer's nix-config (lane dd1, 2026-11-19): pyright, prettier,
# typescript-language-server, bash-language-server, yaml-language-server and markdownlint-cli, at the x86 queue jobs' (pname,
# target), on solnix's nodejs (desktop/gtk/devtools.nix). The last three have runtime dependencies: see lockTree.
#
# Departs from nixpkgs, which builds each from its git tag with pnpm or yarn (a fixed-output dependency fetch, then the project's
# bundler): solnix's nodejs ships no npm or corepack, and none of the three has a runtime dependency (each is one bundled file
# tree, measured: no `dependencies` in the published package.json; pyright's one optional dependency, fsevents, is macOS-only).
# So the first three install their published npm registry tarball -- the bundle upstream's own release builds -- pinned by sha256, in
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
  # lspInit <cmd>: an LSP `initialize` request over stdio must get a result with capabilities (the server, and every module it
  # loads at start, runs on the store node); the server is then killed
  lspInit = cmd: ''
    b='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
    { printf 'Content-Length: %d\r\n\r\n%s' "''${#b}" "$b"; sleep 8; } | $out/bin/${cmd} > "$W/lsp.out" 2> "$W/lsp.err" &
    lp=$!; sleep 10; kill $lp 2> /dev/null || :; wait $lp 2> /dev/null || :
    ${chk ''cat "$W/lsp.out"'' "\"capabilities\""}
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
  # lockTree <name> <version> <packages>: an npm v3 lockfile's node_modules tree without npm: every package's registry tarball (a
  # fixed-output fetch pinned by the lockfile's sha512 integrity) unpacked at its lockfile path under $out/lib/<name>, so node's
  # module resolution finds the exact locked tree. The lockfiles come from `npm install --package-lock-only` at the queue's version
  # (no install scripts in any of them, checked by the generator); this is nixpkgs' importNpmLock shape, minus npm.
  lockTree = name: pkgs: builtins.concatStringsSep "\n" (map (q: unpack (fetchurl { inherit (q) url; hash = q.sha512; })
    "$out/lib/${name}/${q.path}") pkgs);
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
  # typescript (Apache-2.0): the TypeScript compiler (tsc) and standalone server (tsserver).  The maintainer's
  # home runs `tsc` as the project compiler (console/claude-code).  The published npm tarball ships the prebuilt
  # bin/tsc and bin/tsserver (each `require`s a bundled lib/*.js) and declares no runtime dependency (measured:
  # `dependencies` is absent in its package.json), so there is no install step, only the tarball unpacked and a
  # wrapper that runs each entry on the store node -- the pyright/prettier shape above.  This is its own package
  # (5.9.3), distinct from the 6.0.3 tree node-dd1 unpacks for typescript-language-server's fallback tsserver.
  typescript = pkg { pname = "typescript"; version = "5.9.3";
    script = ''
      ${unpack (npm "typescript" "5.9.3" "10e108c9cf7d5f2879053dff18515fb405abf2ccef63eaaf017d9c571687a1d3") "$out/lib/typescript"}
      ${wrapper "tsc" "$out/lib/typescript/lib/tsc.js"}
      ${wrapper "tsserver" "$out/lib/typescript/lib/tsserver.js"}
    '';
    check = ''
      ${chk ''"$out/bin/tsc" --version'' "^Version 5\\.9\\.3$"}
      printf 'const a: number = 1; console.log(a);\n' > "$W/t.ts"
      ${chk ''cd "$W" && "$out/bin/tsc" --outFile out.js t.ts && cat out.js'' "var a = 1;"}
      ${chk ''printf 'const a: string = 1;\n' > "$W/bad.ts"; cd "$W" && "$out/bin/tsc" --noEmit bad.ts'' "error TS2322"}
    ''; };
  # bash-language-server (MIT): the Bash LSP server (its tree-sitter grammar is web-tree-sitter's wasm, no native module).
  bash-language-server = pkg { pname = "bash-language-server"; version = "5.8.1";
    script = ''
      ${lockTree "bash-language-server" [
    # bash-language-server: 36 packages (npm --package-lock-only, measured; no install scripts)
      { path = "node_modules/@mixmark-io/domino"; url = "https://registry.npmjs.org/@mixmark-io/domino/-/domino-2.2.0.tgz"; sha512 = "sha512-Y28PR25bHXUg88kCV7nivXrP2Nj2RueZ3/l/jdx6J9f8J4nsEGcgX0Qe6lt7Pa+J79+kPiJU3LguR6O/6zrLOw=="; }
      { path = "node_modules/@nodelib/fs.scandir"; url = "https://registry.npmjs.org/@nodelib/fs.scandir/-/fs.scandir-2.1.5.tgz"; sha512 = "sha512-vq24Bq3ym5HEQm2NKCr3yXDwjc7vTsEThRDnkp2DK9p1uqLR+DHurm/NOTo0KG7HYHU7eppKZj3MyqYuMBf62g=="; }
      { path = "node_modules/@nodelib/fs.stat"; url = "https://registry.npmjs.org/@nodelib/fs.stat/-/fs.stat-2.0.5.tgz"; sha512 = "sha512-RkhPPp2zrqDAQA/2jNhnztcPAlv64XdhIp7a7454A5ovI7Bukxgt7MX7udwAu3zg1DcpPU0rz3VV1SeaqvY4+A=="; }
      { path = "node_modules/@nodelib/fs.walk"; url = "https://registry.npmjs.org/@nodelib/fs.walk/-/fs.walk-1.2.8.tgz"; sha512 = "sha512-oGB+UxlgWcgQkgwo8GcEGwemoTFt3FIO9ababBmaGwXIoBKZ+GTy0pP185beGg7Llih/NSHSV2XAs1lnznocSg=="; }
      { path = "node_modules/@one-ini/wasm"; url = "https://registry.npmjs.org/@one-ini/wasm/-/wasm-0.2.1.tgz"; sha512 = "sha512-TUqERXGNTifZ9y2g3wPxQrw3HpHv/02DsW3D90T9x0hhonrL1ZqpSmNrU2XkoIq0fP1N6gZfVQzy2Fw1ZvGBNg=="; }
      { path = "node_modules/balanced-match"; url = "https://registry.npmjs.org/balanced-match/-/balanced-match-4.0.4.tgz"; sha512 = "sha512-BLrgEcRTwX2o6gGxGOCNyMvGSp35YofuYzw9h1IMTRmKqttAZZVU67bdb9Pr2vUHA8+j3i2tJfjO6C6+4myGTA=="; }
      { path = "node_modules/bash-language-server"; url = "https://registry.npmjs.org/bash-language-server/-/bash-language-server-5.8.1.tgz"; sha512 = "sha512-F3g0hKZhCiKbLUf9wkrST6+ZypsHvJqaJxw/+J7WK2ywhFyc8+7jSHSTU1UDYncZkyWgbKV6+eZy5qWTZtoXww=="; }
      { path = "node_modules/brace-expansion"; url = "https://registry.npmjs.org/brace-expansion/-/brace-expansion-5.0.13.tgz"; sha512 = "sha512-Vh3dmFbc4wZeox7M9I/0L9GfFd83Su4+yCck/OF9Gi/P/dAHn0RT7X4K9R7gMNMhDck3DvhR6QXsnQdjjgwNvQ=="; }
      { path = "node_modules/braces"; url = "https://registry.npmjs.org/braces/-/braces-3.0.3.tgz"; sha512 = "sha512-yQbXgO/OSZVD2IsiLlro+7Hf6Q18EJrKSEsdoMzKePKXct3gvD8oLcOQdIzGupr5Fj+EDe8gO/lxc1BzfMpxvA=="; }
      { path = "node_modules/commander"; url = "https://registry.npmjs.org/commander/-/commander-14.0.3.tgz"; sha512 = "sha512-H+y0Jo/T1RZ9qPP4Eh1pkcQcLRglraJaSLoyOtHxu6AapkjWVCy2Sit1QQ4x3Dng8qDlSsZEet7g5Pq06MvTgw=="; }
      { path = "node_modules/editorconfig"; url = "https://registry.npmjs.org/editorconfig/-/editorconfig-3.0.2.tgz"; sha512 = "sha512-T0ix8GhtxyKVfUFEcvdNDt3YGqlwkFHbD4/5bgFUDgFmxhI/cSRAeJ87/Sz//Cq8Eam6JX/e23RkoFO71P7aAA=="; }
      { path = "node_modules/fast-glob"; url = "https://registry.npmjs.org/fast-glob/-/fast-glob-3.3.3.tgz"; sha512 = "sha512-7MptL8U0cqcFdzIzwOTHoilX9x5BrNqye7Z/LuC7kCMRio1EMSyqRK3BEAUD7sXRq4iT4AzTVuZdhgQ2TCvYLg=="; }
      { path = "node_modules/fastq"; url = "https://registry.npmjs.org/fastq/-/fastq-1.20.3.tgz"; sha512 = "sha512-XKv5nnLs6nLF71NgiKJLIZFLkPyIEuOselLG7ujZnGrRfQK8HpvY+WqKhAJUAdLomwVHErVS4LfxFlPq0/FTAw=="; }
      { path = "node_modules/fill-range"; url = "https://registry.npmjs.org/fill-range/-/fill-range-7.1.1.tgz"; sha512 = "sha512-YsGpe3WHLK8ZYi4tWDg2Jy3ebRz2rXowDxnld4bkQB00cc/1Zw9AWnC0i9ztDJitivtQvaI9KaLyKrc+hBW0yg=="; }
      { path = "node_modules/fuzzy-search"; url = "https://registry.npmjs.org/fuzzy-search/-/fuzzy-search-3.2.1.tgz"; sha512 = "sha512-vAcPiyomt1ioKAsAL2uxSABHJ4Ju/e4UeDM+g1OlR0vV4YhLGMNsdLNvZTpEDY4JCSt0E4hASCNM5t2ETtsbyg=="; }
      { path = "node_modules/glob-parent"; url = "https://registry.npmjs.org/glob-parent/-/glob-parent-5.1.2.tgz"; sha512 = "sha512-AOIgSQCepiJYwP3ARnGx+5VnTu2HBYdzbGP45eLw1vr3zB3vZLeyed1sC9hnbcOc9/SrMyM5RPQrkGz4aS9Zow=="; }
      { path = "node_modules/is-extglob"; url = "https://registry.npmjs.org/is-extglob/-/is-extglob-2.1.1.tgz"; sha512 = "sha512-SbKbANkN603Vi4jEZv49LeVJMn4yGwsbzZworEoyEiutsN3nJYdbO36zfhGJ6QEDpOZIFkDtnq5JRxmvl3jsoQ=="; }
      { path = "node_modules/is-glob"; url = "https://registry.npmjs.org/is-glob/-/is-glob-4.0.3.tgz"; sha512 = "sha512-xelSayHH36ZgE7ZWhli7pW34hNbNl8Ojv5KVmkJD4hBdD3th8Tfk9vYasLM+mXWOZhFkgZfxhLSnrwRr4elSSg=="; }
      { path = "node_modules/is-number"; url = "https://registry.npmjs.org/is-number/-/is-number-7.0.0.tgz"; sha512 = "sha512-41Cifkg6e8TylSpdtTpeLVMqvSBEVzTttHvERD741+pnZ8ANv0004MRL43QKPDlK9cGvNp6NZWZUBlbGXYxxng=="; }
      { path = "node_modules/merge2"; url = "https://registry.npmjs.org/merge2/-/merge2-1.4.1.tgz"; sha512 = "sha512-8q7VEgMJW4J8tcfVPy8g09NcQwZdbwFEqhe/WZkoIzjn/3TGDwtOCYtXGxA3O8tPzpczCCDgv+P2P5y00ZJOOg=="; }
      { path = "node_modules/micromatch"; url = "https://registry.npmjs.org/micromatch/-/micromatch-4.0.8.tgz"; sha512 = "sha512-PXwfBhYu0hBCPw8Dn0E+WDYb7af3dSLVWKi3HGv84IdF4TyFoC0ysxFd0Goxw7nSv4T/PzEJQxsYsEiFCKo2BA=="; }
      { path = "node_modules/minimatch"; url = "https://registry.npmjs.org/minimatch/-/minimatch-10.2.6.tgz"; sha512 = "sha512-vpLQEs+VLCr1nU0BXS07maYoFwlDAH0gngQuuttxIwutDFEMHq2blX+8vpgxDdK3J1PwjCJiep77OitTZ4Ll1A=="; }
      { path = "node_modules/picomatch"; url = "https://registry.npmjs.org/picomatch/-/picomatch-2.3.2.tgz"; sha512 = "sha512-V7+vQEJ06Z+c5tSye8S+nHUfI51xoXIXjHQ99cQtKUkQqqO1kO/KCJUfZXuB47h/YBlDhah2H3hdUGXn8ie0oA=="; }
      { path = "node_modules/queue-microtask"; url = "https://registry.npmjs.org/queue-microtask/-/queue-microtask-1.2.3.tgz"; sha512 = "sha512-NuaNSa6flKT5JaSYQzJok04JzTL1CA6aGhv5rfLW3PgqA+M2ChpZQnAC8h8i4ZFkBS8X5RqkDBHA7r4hej3K9A=="; }
      { path = "node_modules/reusify"; url = "https://registry.npmjs.org/reusify/-/reusify-1.1.0.tgz"; sha512 = "sha512-g6QUff04oZpHs0eG5p83rFLhHeV00ug/Yf9nZM6fLeUrPguBTkTQOdpAWWspMh55TZfVQDPaN3NQJfbVRAxdIw=="; }
      { path = "node_modules/run-parallel"; url = "https://registry.npmjs.org/run-parallel/-/run-parallel-1.2.0.tgz"; sha512 = "sha512-5l4VyZR86LZ/lDxZTR6jqL8AFE2S0IFLMP26AbjsLVADxHdhB/c0GUsH+y39UfCi3dzz8OlQuPmnaJOMoDHQBA=="; }
      { path = "node_modules/semver"; url = "https://registry.npmjs.org/semver/-/semver-7.8.6.tgz"; sha512 = "sha512-9lpSSU4Mly3mrtruwLs1eLK6+gzbzqeBFwRNjIjE+9LuDpWdYctrQlQ3ej1Ilgi7gknpsTRnPoLP8DpCHqHIJw=="; }
      { path = "node_modules/to-regex-range"; url = "https://registry.npmjs.org/to-regex-range/-/to-regex-range-5.0.1.tgz"; sha512 = "sha512-65P7iz6X5yEr1cwcgvQxbbIw7Uk3gOy5dIdtZ4rDveLqhrdJP+Li/Hx6tyK0NEb+2GCyneCMJiGqrADCSNk8sQ=="; }
      { path = "node_modules/turndown"; url = "https://registry.npmjs.org/turndown/-/turndown-7.2.4.tgz"; sha512 = "sha512-I8yFsfRzmzK0WV1pNNOA4A7y4RDfFxPRxb3t+e3ui14qSGOxGtiSP6GjeX+Y6CHb7HYaFj7ECUD7VE5kQMZWGQ=="; }
      { path = "node_modules/vscode-jsonrpc"; url = "https://registry.npmjs.org/vscode-jsonrpc/-/vscode-jsonrpc-9.0.2.tgz"; sha512 = "sha512-SbQSV9yRemARxeXw6LU5sS6Zq0e9/DgCCX5yelH263ZQWukbTk8EF8fjTrr1dziasf4GwlJbvTwFnTrnQFWZXQ=="; }
      { path = "node_modules/vscode-languageserver"; url = "https://registry.npmjs.org/vscode-languageserver/-/vscode-languageserver-10.1.1.tgz"; sha512 = "sha512-/cG04Fiq99rEtoDrfPpv0k6NyUFlck5GNtZLQZv1rxkBkc/4FrJNvEKTN5k1Si3O1hRguP++ciYlX9cdjdYxFQ=="; }
      { path = "node_modules/vscode-languageserver-protocol"; url = "https://registry.npmjs.org/vscode-languageserver-protocol/-/vscode-languageserver-protocol-3.18.3.tgz"; sha512 = "sha512-DF49+WeV5py4zO5hhobp60jjsDSK0lAqA0OuKBLBvp423HPWQcCbhZz3JgyfIewsEz2f8U+X75xNIFHdiXZm2w=="; }
      { path = "node_modules/vscode-languageserver-textdocument"; url = "https://registry.npmjs.org/vscode-languageserver-textdocument/-/vscode-languageserver-textdocument-1.0.14.tgz"; sha512 = "sha512-EQyqJMi552E4ZTf46izQ4Fj6XquqxCySR3J5ZSD1SisMf6RfpeOWHxGBE8Gr6V0/3GHIGdAzDn8F8+1nTGCnoQ=="; }
      { path = "node_modules/vscode-languageserver-types"; url = "https://registry.npmjs.org/vscode-languageserver-types/-/vscode-languageserver-types-3.18.3.tgz"; sha512 = "sha512-XIlzJ7Qp/jzSI1ds7/FwPAWrPeTZA7pAtlW4hdJ1J6xXWJL6dR9QYnDhJOdLzdKhUQ5Mm6mvUMw+3DcOQQasPw=="; }
      { path = "node_modules/web-tree-sitter"; url = "https://registry.npmjs.org/web-tree-sitter/-/web-tree-sitter-0.27.0.tgz"; sha512 = "sha512-XK08gj6RwTMQatAG7uVRP8MunqotL/XC19vHgkSPKmELgbGPBj4ECvB8haHOUnyj6ls2B8t42UTro14zxGgAHg=="; }
      { path = "node_modules/zod"; url = "https://registry.npmjs.org/zod/-/zod-3.25.76.tgz"; sha512 = "sha512-gzUt/qt81nXsFGKIFcC3YnfEAx5NkunCfnDlvuBSSFS02bcXu4Lmea0AFIUwbLWxWPx3d9p8S5QoaujKcNQxcQ=="; }

      ]}
      ${wrapper "bash-language-server" "$out/lib/bash-language-server/node_modules/bash-language-server/out/cli.js"}
    '';
    check = ''
      ${chk ''"$out/bin/bash-language-server" --version'' "^5\\.8\\.1"}
      ${lspInit "bash-language-server start"}
    ''; };
  # yaml-language-server (MIT): Red Hat's YAML LSP server.
  yaml-language-server = pkg { pname = "yaml-language-server"; version = "2.0.0";
    script = ''
      ${lockTree "yaml-language-server" [
    # yaml-language-server: 21 packages (npm --package-lock-only, measured; no install scripts)
      { path = "node_modules/@vscode/l10n"; url = "https://registry.npmjs.org/@vscode/l10n/-/l10n-0.0.18.tgz"; sha512 = "sha512-KYSIHVmslkaCDyw013pphY+d7x1qV8IZupYfeIfzNA+nsaWHbn5uPuQRvdRFsa9zFzGeudPuoGoZ1Op4jrJXIQ=="; }
      { path = "node_modules/ajv"; url = "https://registry.npmjs.org/ajv/-/ajv-8.20.0.tgz"; sha512 = "sha512-Thbli+OlOj+iMPYFBVBfJ3OmCAnaSyNn4M1vz9T6Gka5Jt9ba/HIR56joy65tY6kx/FCF5VXNB819Y7/GUrBGA=="; }
      { path = "node_modules/ajv-draft-04"; url = "https://registry.npmjs.org/ajv-draft-04/-/ajv-draft-04-1.0.0.tgz"; sha512 = "sha512-mv00Te6nmYbRp5DCwclxtt7yV/joXJPGS7nM+97GdxvuttCOfgI3K4U25zboyeX0O+myI8ERluxQe5wljMmVIw=="; }
      { path = "node_modules/ajv-i18n"; url = "https://registry.npmjs.org/ajv-i18n/-/ajv-i18n-4.2.0.tgz"; sha512 = "sha512-v/ei2UkCEeuKNXh8RToiFsUclmU+G57LO1Oo22OagNMENIw+Yb8eMwvHu7Vn9fmkjJyv6XclhJ8TbuigSglPkg=="; }
      { path = "node_modules/fast-deep-equal"; url = "https://registry.npmjs.org/fast-deep-equal/-/fast-deep-equal-3.1.3.tgz"; sha512 = "sha512-f3qQ9oQy9j2AhBe/H9VC91wLmKBCCU/gDOnKNAYG5hswO7BLKj09Hc5HYNz9cGI++xlpDCIgDaitVs03ATR84Q=="; }
      { path = "node_modules/fast-uri"; url = "https://registry.npmjs.org/fast-uri/-/fast-uri-3.1.9.tgz"; sha512 = "sha512-hS/0Wt3Ya043oKXs0sIxrMpKQITXhMLIrVAKKXi4gozGC9v7YRWVnXIZzjNPTO02M9BdxLCWqK1yRXgNziVyJQ=="; }
      { path = "node_modules/json-schema-traverse"; url = "https://registry.npmjs.org/json-schema-traverse/-/json-schema-traverse-1.0.0.tgz"; sha512 = "sha512-NM8/P9n3XjXhIZn1lLhkFaACTOURQXjWhV4BA/RnOv8xvgqtqpAX9IO4mRQxSx1Rlo4tqzeqb0sOlruaOy3dug=="; }
      { path = "node_modules/jsonc-parser"; url = "https://registry.npmjs.org/jsonc-parser/-/jsonc-parser-3.3.1.tgz"; sha512 = "sha512-HUgH65KyejrUFPvHFPbqOY0rsFip3Bo5wb4ngvdi1EpCYWUQDC5V+Y7mZws+DLkr4M//zQJoanu1SP+87Dv1oQ=="; }
      { path = "node_modules/picomatch"; url = "https://registry.npmjs.org/picomatch/-/picomatch-4.0.7.tgz"; sha512 = "sha512-qcJu88Q2IWqJsDD529JKMdwGm/dvInW4HvQnRwiH9JtihJvzGOscDtHE3x1pBKeUOTysQ8kVmLnJ2kJu7yhcGA=="; }
      { path = "node_modules/prettier"; url = "https://registry.npmjs.org/prettier/-/prettier-3.10.1.tgz"; sha512 = "sha512-70vp3ZUYoPlFbF9uiTdXHUUCGEIp7d4+6p+8DYbkm2jP7x/3i/paXVF6dopSI3zd/CEitrZN1rc4i85xWmmXlg=="; }
      { path = "node_modules/request-light"; url = "https://registry.npmjs.org/request-light/-/request-light-0.5.8.tgz"; sha512 = "sha512-3Zjgh+8b5fhRJBQZoy+zbVKpAQGLyka0MPgW3zruTF4dFFJ8Fqcfu9YsAvi/rvdcaTeWG3MkbZv4WKxAn/84Lg=="; }
      { path = "node_modules/require-from-string"; url = "https://registry.npmjs.org/require-from-string/-/require-from-string-2.0.2.tgz"; sha512 = "sha512-Xf0nWe6RseziFMu+Ap9biiUbmplq6S9/p+7w7YXP/JBHhrUDDUhwa+vANyubuqfZWTveU//DYVGsDG7RKL/vEw=="; }
      { path = "node_modules/vscode-jsonrpc"; url = "https://registry.npmjs.org/vscode-jsonrpc/-/vscode-jsonrpc-9.0.3.tgz"; sha512 = "sha512-qETYf9PCl1lVfwR+oBmMfc4vP2nqLNA35ABxorw3j06+xlKRgDVxbLgKm4Y/xPL0YWdeDjLoI4ImICIT3nB0zQ=="; }
      { path = "node_modules/vscode-languageserver"; url = "https://registry.npmjs.org/vscode-languageserver/-/vscode-languageserver-10.1.2.tgz"; sha512 = "sha512-pXPWde3RytdeBVEs6PulOOT5OpeXC5GkWRpcT11f5rNn41jviQsAYPyAqJ/0oVGETQLKPJtYbHNiMPlfLb0NTQ=="; }
      { path = "node_modules/vscode-languageserver-protocol"; url = "https://registry.npmjs.org/vscode-languageserver-protocol/-/vscode-languageserver-protocol-3.18.4.tgz"; sha512 = "sha512-CCXbyr99dafRJzJH/0Ryk7ly5T8XPmSR0//OuF2w4m+9JiOin7zcAT5iET8GRE7Z9taFBejb3GbM0a0mbjdbrg=="; }
      { path = "node_modules/vscode-languageserver-protocol/node_modules/vscode-languageserver-types"; url = "https://registry.npmjs.org/vscode-languageserver-types/-/vscode-languageserver-types-3.18.4.tgz"; sha512 = "sha512-nQsacoiijvl0fRf2q28uFDrAVwRhdCa3QveiF7/CX0r18mLR5FU/1WskSsCKOjmEbtteKUnY8x8Yzxop+k0zwg=="; }
      { path = "node_modules/vscode-languageserver-textdocument"; url = "https://registry.npmjs.org/vscode-languageserver-textdocument/-/vscode-languageserver-textdocument-1.0.16.tgz"; sha512 = "sha512-qeNEuOi9a3qkqRf7Gfez2WL2VwlBTLCNekHBGO9kxPVUp9XuY15yfTJ9jwvOwKI0I2MhUUfZq95NSp+LK1CLQg=="; }
      { path = "node_modules/vscode-languageserver-types"; url = "https://registry.npmjs.org/vscode-languageserver-types/-/vscode-languageserver-types-3.18.5.tgz"; sha512 = "sha512-kPd6+JQNz3HMJvjKlqUxERSlZHAntl/aGpsk7ImwIh0ewDKDcjgAEyVSYciPiOJD3ftbK9IrfiqUeTZLSbCizw=="; }
      { path = "node_modules/vscode-uri"; url = "https://registry.npmjs.org/vscode-uri/-/vscode-uri-3.2.0.tgz"; sha512 = "sha512-m2gXo3bn0G1kT9InzMf07fTbqMbGtyckj3bH5ktLO+1Ssv+yiATZ4dhwaQv9UZWxJh6E9IFGnQyjgWVDWVBDrg=="; }
      { path = "node_modules/yaml"; url = "https://registry.npmjs.org/yaml/-/yaml-2.8.3.tgz"; sha512 = "sha512-AvbaCLOO2Otw/lW5bmh9d/WEdcDFdQp2Z2ZUH3pX9U2ihyUY0nvLv7J6TrWowklRGPYbB/IuIMfYgxaCPg5Bpg=="; }
      { path = "node_modules/yaml-language-server"; url = "https://registry.npmjs.org/yaml-language-server/-/yaml-language-server-2.0.0.tgz"; sha512 = "sha512-vT6ZEMTkXJA9Ixo07ByLgPkkt/L22fJdVDGAoB3EpPq3DCfKkMYeEeZdK5ECU6alwFUofhETo94/OV8GUxGuBg=="; }

      ]}
      ${wrapper "yaml-language-server" "$out/lib/yaml-language-server/node_modules/yaml-language-server/bin/yaml-language-server"}
    '';
    check = ''
      ${chk ''"$out/bin/yaml-language-server" --version'' "^2\\.0\\.0$"}
      ${lspInit "yaml-language-server --stdio"}
    ''; };
  # markdownlint-cli (MIT): the markdownlint command line.
  markdownlint-cli = pkg { pname = "markdownlint-cli"; version = "0.50.0";
    script = ''
      ${lockTree "markdownlint-cli" [
    # markdownlint-cli: 76 packages (npm --package-lock-only, measured; no install scripts)
      { path = "node_modules/@types/debug"; url = "https://registry.npmjs.org/@types/debug/-/debug-4.1.13.tgz"; sha512 = "sha512-KSVgmQmzMwPlmtljOomayoR89W4FynCAi3E8PPs7vmDVPe84hT+vGPKkJfThkmXs0x0jAaa9U8uW8bbfyS2fWw=="; }
      { path = "node_modules/@types/katex"; url = "https://registry.npmjs.org/@types/katex/-/katex-0.16.8.tgz"; sha512 = "sha512-trgaNyfU+Xh2Tc+ABIb44a5AYUpicB3uwirOioeOkNPPbmgRNtcWyDeeFRzjPZENO9Vq8gvVqfhaaXWLlevVwg=="; }
      { path = "node_modules/@types/ms"; url = "https://registry.npmjs.org/@types/ms/-/ms-2.1.0.tgz"; sha512 = "sha512-GsCCIZDE/p3i96vtEqx+7dBUGXrc7zeSK3wwPHIaRThS+9OhWIXRqzs4d6k1SVU8g91DrNRWxWUGhp5KXQb2VA=="; }
      { path = "node_modules/@types/unist"; url = "https://registry.npmjs.org/@types/unist/-/unist-2.0.11.tgz"; sha512 = "sha512-CmBKiL6NNo/OqgmMn95Fk9Whlp2mtvIv+KNpQKN2F4SjvrEesubTRWGYSg+BnWZOnlCaSTU1sMpsBOzgbYhnsA=="; }
      { path = "node_modules/ansi-regex"; url = "https://registry.npmjs.org/ansi-regex/-/ansi-regex-6.6.0.tgz"; sha512 = "sha512-XZ5apbzreCbXSKwPjJstu8R0zOi247w3XYwWxtwBXgpZrCyc1Ka7p9/xY0A9/diMewmHbEKz+FIraWaEWjlN5g=="; }
      { path = "node_modules/argparse"; url = "https://registry.npmjs.org/argparse/-/argparse-3.0.4.tgz"; sha512 = "sha512-fwWK3Zq22l4XJJjx5mcBHGikIk+hJqO+32dPm0Jur7+rtG5x1scOjSfdT9ZKeWHPpsya/l0HHK4tDImBkTrtvA=="; }
      { path = "node_modules/balanced-match"; url = "https://registry.npmjs.org/balanced-match/-/balanced-match-4.0.4.tgz"; sha512 = "sha512-BLrgEcRTwX2o6gGxGOCNyMvGSp35YofuYzw9h1IMTRmKqttAZZVU67bdb9Pr2vUHA8+j3i2tJfjO6C6+4myGTA=="; }
      { path = "node_modules/brace-expansion"; url = "https://registry.npmjs.org/brace-expansion/-/brace-expansion-5.0.13.tgz"; sha512 = "sha512-Vh3dmFbc4wZeox7M9I/0L9GfFd83Su4+yCck/OF9Gi/P/dAHn0RT7X4K9R7gMNMhDck3DvhR6QXsnQdjjgwNvQ=="; }
      { path = "node_modules/character-entities"; url = "https://registry.npmjs.org/character-entities/-/character-entities-2.0.2.tgz"; sha512 = "sha512-shx7oQ0Awen/BRIdkjkvz54PnEEI/EjwXDSIZp86/KKdbafHh1Df/RYGBhn4hbe2+uKC9FnT5UCEdyPz3ai9hQ=="; }
      { path = "node_modules/character-entities-legacy"; url = "https://registry.npmjs.org/character-entities-legacy/-/character-entities-legacy-3.0.0.tgz"; sha512 = "sha512-RpPp0asT/6ufRm//AJVwpViZbGM/MkjQFxJccQRHmISF/22NBtsHqAWmL+/pmkPWoIUJdWyeVleTl1wydHATVQ=="; }
      { path = "node_modules/character-reference-invalid"; url = "https://registry.npmjs.org/character-reference-invalid/-/character-reference-invalid-2.0.1.tgz"; sha512 = "sha512-iBZ4F4wRbyORVsu0jPV7gXkOsGYjGHPmAyv+HiHG8gi5PtC9KI2j1+v8/tlibRvjoWX027ypmG/n0HtO5t7unw=="; }
      { path = "node_modules/commander"; url = "https://registry.npmjs.org/commander/-/commander-15.0.0.tgz"; sha512 = "sha512-z67u4ZhzCL/Tydu1lJARtEZYWbWaN7oYLHbsuzocr6y4N6WZAagG3RQ4FW61V1/0+jImpj293XfrcYnd1qxtPg=="; }
      { path = "node_modules/debug"; url = "https://registry.npmjs.org/debug/-/debug-4.4.3.tgz"; sha512 = "sha512-RGwwWnwQvkVfavKVt22FGLw+xYSdzARwm0ru6DhTVA3umU5hZc28V3kO4stgYryrTlLpuvgI9GiijltAjNbcqA=="; }
      { path = "node_modules/decode-named-character-reference"; url = "https://registry.npmjs.org/decode-named-character-reference/-/decode-named-character-reference-1.3.0.tgz"; sha512 = "sha512-GtpQYB283KrPp6nRw50q3U9/VfOutZOe103qlN7BPP6Ad27xYnOIWv4lPzo8HCAL+mMZofJ9KEy30fq6MfaK6Q=="; }
      { path = "node_modules/deep-extend"; url = "https://registry.npmjs.org/deep-extend/-/deep-extend-0.6.0.tgz"; sha512 = "sha512-LOHxIOaPYdHlJRtCQfDIVZtfw/ufM8+rVj649RIHzcm/vGwQRXFt6OPqIFWsm2XEMrNIEtWR64sY1LEKD2vAOA=="; }
      { path = "node_modules/dequal"; url = "https://registry.npmjs.org/dequal/-/dequal-2.0.3.tgz"; sha512 = "sha512-0je+qPKHEMohvfRTCEo3CrPG6cAzAYgmzKyxRiYSSDkS6eGJdyVJm7WaYA5ECaAD9wLB2T4EEeymA5aFVcYXCA=="; }
      { path = "node_modules/devlop"; url = "https://registry.npmjs.org/devlop/-/devlop-1.1.0.tgz"; sha512 = "sha512-RWmIqhcFf1lRYBvNmr7qTNuyCt/7/ns2jbpp1+PalgE/rDQcBT0fioSMUpJ93irlUhC5hrg4cYqe6U+0ImW0rA=="; }
      { path = "node_modules/entities"; url = "https://registry.npmjs.org/entities/-/entities-8.1.0.tgz"; sha512 = "sha512-kxL7msIffSuh9aaFAMD7rxAIuTRMAHMeBtgHW2yUdWw732ZNh4MehkF2gdjvtdmikkaIP9bFDDJOPlsvm7avrA=="; }
      { path = "node_modules/fdir"; url = "https://registry.npmjs.org/fdir/-/fdir-6.5.0.tgz"; sha512 = "sha512-tIbYtZbucOs0BRGqPJkshJUYdL+SDH7dVM8gjy+ERp3WAUjLEFJE+02kanyHtwjWOnwrKYBiwAmM0p4kLJAnXg=="; }
      { path = "node_modules/get-east-asian-width"; url = "https://registry.npmjs.org/get-east-asian-width/-/get-east-asian-width-1.7.0.tgz"; sha512 = "sha512-XjH1AECxf0giL2V1aU8vKyRR2ppRUb5c0EvT7zuJTokQ74bNo52zOtghqdWIqrhUD79fo3x0WfKZdOqxF6LG1Q=="; }
      { path = "node_modules/ignore"; url = "https://registry.npmjs.org/ignore/-/ignore-7.0.16.tgz"; sha512 = "sha512-52N+Y4HRMOJmbLmr+DqO4iSRyyB7N52gm7PWCT6h0p978+oKbqHCB7gIJIwZvBUsjlSdWbrBFqUSmIFNZMpn0A=="; }
      { path = "node_modules/ini"; url = "https://registry.npmjs.org/ini/-/ini-7.0.0.tgz"; sha512 = "sha512-ifK0CgjALofS5bkrcTy4RaQ9Vx2Knf/eLeIO+NaswQEpH1UblrtTSCIvN71qQDMq0PeQ/SSPojvEJp9vvvfr+w=="; }
      { path = "node_modules/is-alphabetical"; url = "https://registry.npmjs.org/is-alphabetical/-/is-alphabetical-2.0.1.tgz"; sha512 = "sha512-FWyyY60MeTNyeSRpkM2Iry0G9hpr7/9kD40mD/cGQEuilcZYS4okz8SN2Q6rLCJ8gbCt6fN+rC+6tMGS99LaxQ=="; }
      { path = "node_modules/is-alphanumerical"; url = "https://registry.npmjs.org/is-alphanumerical/-/is-alphanumerical-2.0.1.tgz"; sha512 = "sha512-hmbYhX/9MUMF5uh7tOXyK/n0ZvWpad5caBA17GsC6vyuCqaWliRG5K1qS9inmUhEMaOBIW7/whAnSwveW/LtZw=="; }
      { path = "node_modules/is-decimal"; url = "https://registry.npmjs.org/is-decimal/-/is-decimal-2.0.1.tgz"; sha512 = "sha512-AAB9hiomQs5DXWcRB1rqsxGUstbRroFOPPVAomNk/3XHR5JyEZChOyTWe2oayKnsSsr/kcGqF+z6yuH6HHpN0A=="; }
      { path = "node_modules/is-hexadecimal"; url = "https://registry.npmjs.org/is-hexadecimal/-/is-hexadecimal-2.0.1.tgz"; sha512 = "sha512-DgZQp241c8oO6cA1SbTEWiXeoxV42vlcJxgH+B3hi1AiqqKruZR3ZGF8In3fj4+/y/7rHvlOZLZtgJ/4ttYGZg=="; }
      { path = "node_modules/js-yaml"; url = "https://registry.npmjs.org/js-yaml/-/js-yaml-5.5.0.tgz"; sha512 = "sha512-paNr4LFIFPjeeSmwNYdrb8FafLLG/Cr2Af3GjbsHJ5CxIjH4r0c2emlmRdAtpPAieP1gRVzk6buBbVP5gBMGAg=="; }
      { path = "node_modules/jsonc-parser"; url = "https://registry.npmjs.org/jsonc-parser/-/jsonc-parser-3.3.1.tgz"; sha512 = "sha512-HUgH65KyejrUFPvHFPbqOY0rsFip3Bo5wb4ngvdi1EpCYWUQDC5V+Y7mZws+DLkr4M//zQJoanu1SP+87Dv1oQ=="; }
      { path = "node_modules/jsonpointer"; url = "https://registry.npmjs.org/jsonpointer/-/jsonpointer-5.0.1.tgz"; sha512 = "sha512-p/nXbhSEcu3pZRdkW1OfJhpsVtW1gd4Wa1fnQc9YLiTfAjn0312eMKimbdIQzuZl9aa9xUGaRlP9T/CJE/ditQ=="; }
      { path = "node_modules/katex"; url = "https://registry.npmjs.org/katex/-/katex-0.16.47.tgz"; sha512 = "sha512-Eeo8Ys1doU1z+x8AZsPpQu+p/QcZBI5PeOo7QGQdy2x2m0MU/hYagBbGOmXwr5KVbEfVuWv9LpnQWeehogurjg=="; }
      { path = "node_modules/katex/node_modules/commander"; url = "https://registry.npmjs.org/commander/-/commander-8.3.0.tgz"; sha512 = "sha512-OkTL9umf+He2DZkUq8f8J9of7yL6RJKI24dVITBmNfZBmri9zYZQrKkuXiKhyfPSu8tUhnVBB1iKXevvnlR4Ww=="; }
      { path = "node_modules/linkify-it"; url = "https://registry.npmjs.org/linkify-it/-/linkify-it-6.1.0.tgz"; sha512 = "sha512-wJ/TwpSDTLepCrQoYWYIExIKg5Zchex2Nn5yk2mFnB+6PtdkHtyLx742md9csRjjOnGkKIS/RrbY7l8D6gT9Vw=="; }
      { path = "node_modules/markdown-it"; url = "https://registry.npmjs.org/markdown-it/-/markdown-it-15.0.3.tgz"; sha512 = "sha512-+Az7Ojz3iRGu8KYMvJ6xVhvrxP3eE+vEtJX75Ow88XBpcQNV/0lGX5ZynIIBftREo4DC2jsveAMDaeltmm8QvQ=="; }
      { path = "node_modules/markdownlint"; url = "https://registry.npmjs.org/markdownlint/-/markdownlint-0.42.2.tgz"; sha512 = "sha512-IhlUBVT+kHBX+u3EjEsQdFB4q0Rl0Hx+JsGsvVkonNut1/n8Kv8yXzwk0pazC9uF35JlwMZ+LxV4CQ9YNAbG8w=="; }
      { path = "node_modules/markdownlint-cli"; url = "https://registry.npmjs.org/markdownlint-cli/-/markdownlint-cli-0.50.0.tgz"; sha512 = "sha512-4GqP/CqpF74ihrlLTOPc3I5b/tZabiiKnIVQ27xTzsS4hjU3oIHKg1YBzWP7fsa9AH48LPF0KcmCqDccpSeMEg=="; }
      { path = "node_modules/mdurl"; url = "https://registry.npmjs.org/mdurl/-/mdurl-2.1.0.tgz"; sha512 = "sha512-1+HBaOx0zi/dQWht8rNv9MYf9qqpqL/kxI0hXImU6Y547zM6Sni8BQibt7ifgMcYtQg41ao3Ivd6cnSM86inpg=="; }
      { path = "node_modules/micromark"; url = "https://registry.npmjs.org/micromark/-/micromark-4.0.3.tgz"; sha512 = "sha512-oGYfQzHSG5dOMovQcJ3fyTmZlWAWpi0XA0sJwJs+i6OT88o1+Jtw/8z0CmdowSLxGhhFK89rQ/oXph/wN02PNw=="; }
      { path = "node_modules/micromark-core-commonmark"; url = "https://registry.npmjs.org/micromark-core-commonmark/-/micromark-core-commonmark-2.0.4.tgz"; sha512 = "sha512-wxEeE8v8XVvOrxn1TZj74qYhAtTQsSqufHVS3uNVyT1MupXxhyaHk8/9xDNPh9BmL77QNDgWTkZ3RsYHB2ry7w=="; }
      { path = "node_modules/micromark-extension-directive"; url = "https://registry.npmjs.org/micromark-extension-directive/-/micromark-extension-directive-4.0.0.tgz"; sha512 = "sha512-/C2nqVmXXmiseSSuCdItCMho7ybwwop6RrrRPk0KbOHW21JKoCldC+8rFOaundDoRBUWBnJJcxeA/Kvi34WQXg=="; }
      { path = "node_modules/micromark-extension-gfm-autolink-literal"; url = "https://registry.npmjs.org/micromark-extension-gfm-autolink-literal/-/micromark-extension-gfm-autolink-literal-2.1.0.tgz"; sha512 = "sha512-oOg7knzhicgQ3t4QCjCWgTmfNhvQbDDnJeVu9v81r7NltNCVmhPy1fJRX27pISafdjL+SVc4d3l48Gb6pbRypw=="; }
      { path = "node_modules/micromark-extension-gfm-footnote"; url = "https://registry.npmjs.org/micromark-extension-gfm-footnote/-/micromark-extension-gfm-footnote-2.1.0.tgz"; sha512 = "sha512-/yPhxI1ntnDNsiHtzLKYnE3vf9JZ6cAisqVDauhp4CEHxlb4uoOTxOCJ+9s51bIB8U1N1FJ1RXOKTIlD5B/gqw=="; }
      { path = "node_modules/micromark-extension-gfm-table"; url = "https://registry.npmjs.org/micromark-extension-gfm-table/-/micromark-extension-gfm-table-2.1.2.tgz"; sha512 = "sha512-pRzm4kDTu0MjlmBkxmS9yYhw60nncfcEwu9NNdPFSQEFXS95ZKyIIyTSHu/o3ReBUrLKYEq+7YaXCRn/bPB4MA=="; }
      { path = "node_modules/micromark-extension-math"; url = "https://registry.npmjs.org/micromark-extension-math/-/micromark-extension-math-3.1.0.tgz"; sha512 = "sha512-lvEqd+fHjATVs+2v/8kg9i5Q0AP2k85H0WUOwpIVvUML8BapsMvh1XAogmQjOCsLpoKRCVQqEkQBB3NhVBcsOg=="; }
      { path = "node_modules/micromark-factory-destination"; url = "https://registry.npmjs.org/micromark-factory-destination/-/micromark-factory-destination-2.0.1.tgz"; sha512 = "sha512-Xe6rDdJlkmbFRExpTOmRj9N3MaWmbAgdpSrBQvCFqhezUn4AHqJHbaEnfbVYYiexVSs//tqOdY/DxhjdCiJnIA=="; }
      { path = "node_modules/micromark-factory-label"; url = "https://registry.npmjs.org/micromark-factory-label/-/micromark-factory-label-2.0.1.tgz"; sha512 = "sha512-VFMekyQExqIW7xIChcXn4ok29YE3rnuyveW3wZQWWqF4Nv9Wk5rgJ99KzPvHjkmPXF93FXIbBp6YdW3t71/7Vg=="; }
      { path = "node_modules/micromark-factory-space"; url = "https://registry.npmjs.org/micromark-factory-space/-/micromark-factory-space-2.1.0.tgz"; sha512 = "sha512-fS8hnLIjnjvdQIj39Geug8wWsR0HrYZ43KShKxNfwT7t2LOHo/LbWZEzEaSOjwtjdCsjoE6syHhonEzW0zv0+Q=="; }
      { path = "node_modules/micromark-factory-title"; url = "https://registry.npmjs.org/micromark-factory-title/-/micromark-factory-title-2.0.1.tgz"; sha512 = "sha512-5bZ+3CjhAd9eChYTHsjy6TGxpOFSKgKKJPJxr293jTbfry2KDoWkhBb6TcPVB4NmzaPhMs1Frm9AZH7OD4Cjzw=="; }
      { path = "node_modules/micromark-factory-whitespace"; url = "https://registry.npmjs.org/micromark-factory-whitespace/-/micromark-factory-whitespace-2.0.1.tgz"; sha512 = "sha512-Ob0nuZ3PKt/n0hORHyvoD9uZhr+Za8sFoP+OnMcnWK5lngSzALgQYKMr9RJVOWLqQYuyn6ulqGWSXdwf6F80lQ=="; }
      { path = "node_modules/micromark-util-character"; url = "https://registry.npmjs.org/micromark-util-character/-/micromark-util-character-2.1.1.tgz"; sha512 = "sha512-wv8tdUTJ3thSFFFJKtpYKOYiGP2+v96Hvk4Tu8KpCAsTMs6yi+nVmGh1syvSCsaxz45J6Jbw+9DD6g97+NV67Q=="; }
      { path = "node_modules/micromark-util-chunked"; url = "https://registry.npmjs.org/micromark-util-chunked/-/micromark-util-chunked-2.0.1.tgz"; sha512 = "sha512-QUNFEOPELfmvv+4xiNg2sRYeS/P84pTW0TCgP5zc9FpXetHY0ab7SxKyAQCNCc1eK0459uoLI1y5oO5Vc1dbhA=="; }
      { path = "node_modules/micromark-util-classify-character"; url = "https://registry.npmjs.org/micromark-util-classify-character/-/micromark-util-classify-character-2.0.1.tgz"; sha512 = "sha512-K0kHzM6afW/MbeWYWLjoHQv1sgg2Q9EccHEDzSkxiP/EaagNzCm7T/WMKZ3rjMbvIpvBiZgwR3dKMygtA4mG1Q=="; }
      { path = "node_modules/micromark-util-combine-extensions"; url = "https://registry.npmjs.org/micromark-util-combine-extensions/-/micromark-util-combine-extensions-2.0.1.tgz"; sha512 = "sha512-OnAnH8Ujmy59JcyZw8JSbK9cGpdVY44NKgSM7E9Eh7DiLS2E9RNQf0dONaGDzEG9yjEl5hcqeIsj4hfRkLH/Bg=="; }
      { path = "node_modules/micromark-util-decode-numeric-character-reference"; url = "https://registry.npmjs.org/micromark-util-decode-numeric-character-reference/-/micromark-util-decode-numeric-character-reference-2.0.2.tgz"; sha512 = "sha512-ccUbYk6CwVdkmCQMyr64dXz42EfHGkPQlBj5p7YVGzq8I7CtjXZJrubAYezf7Rp+bjPseiROqe7G6foFd+lEuw=="; }
      { path = "node_modules/micromark-util-edit-map"; url = "https://registry.npmjs.org/micromark-util-edit-map/-/micromark-util-edit-map-1.0.0.tgz"; sha512 = "sha512-Pa2ljlsEL6sVwFaYeyrOLSYbQt73JvGbPOYFq+9AElXiSnfI5Q4465RRZ1sHv7lDjDOnGRDDaqPXqClqWK/q1Q=="; }
      { path = "node_modules/micromark-util-encode"; url = "https://registry.npmjs.org/micromark-util-encode/-/micromark-util-encode-2.0.1.tgz"; sha512 = "sha512-c3cVx2y4KqUnwopcO9b/SCdo2O67LwJJ/UyqGfbigahfegL9myoEFoDYZgkT7f36T0bLrM9hZTAaAyH+PCAXjw=="; }
      { path = "node_modules/micromark-util-html-tag-name"; url = "https://registry.npmjs.org/micromark-util-html-tag-name/-/micromark-util-html-tag-name-2.0.1.tgz"; sha512 = "sha512-2cNEiYDhCWKI+Gs9T0Tiysk136SnR13hhO8yW6BGNyhOC4qYFnwF1nKfD3HFAIXA5c45RrIG1ub11GiXeYd1xA=="; }
      { path = "node_modules/micromark-util-normalize-identifier"; url = "https://registry.npmjs.org/micromark-util-normalize-identifier/-/micromark-util-normalize-identifier-2.0.1.tgz"; sha512 = "sha512-sxPqmo70LyARJs0w2UclACPUUEqltCkJ6PhKdMIDuJ3gSf/Q+/GIe3WKl0Ijb/GyH9lOpUkRAO2wp0GVkLvS9Q=="; }
      { path = "node_modules/micromark-util-resolve-all"; url = "https://registry.npmjs.org/micromark-util-resolve-all/-/micromark-util-resolve-all-2.0.1.tgz"; sha512 = "sha512-VdQyxFWFT2/FGJgwQnJYbe1jjQoNTS4RjglmSjTUlpUMa95Htx9NHeYW4rGDJzbjvCsl9eLjMQwGeElsqmzcHg=="; }
      { path = "node_modules/micromark-util-sanitize-uri"; url = "https://registry.npmjs.org/micromark-util-sanitize-uri/-/micromark-util-sanitize-uri-2.0.1.tgz"; sha512 = "sha512-9N9IomZ/YuGGZZmQec1MbgxtlgougxTodVwDzzEouPKo3qFWvymFHWcnDi2vzV1ff6kas9ucW+o3yzJK9YB1AQ=="; }
      { path = "node_modules/micromark-util-subtokenize"; url = "https://registry.npmjs.org/micromark-util-subtokenize/-/micromark-util-subtokenize-2.1.0.tgz"; sha512 = "sha512-XQLu552iSctvnEcgXw6+Sx75GflAPNED1qx7eBJ+wydBb2KCbRZe+NwvIEEMM83uml1+2WSXpBAcp9IUCgCYWA=="; }
      { path = "node_modules/micromark-util-symbol"; url = "https://registry.npmjs.org/micromark-util-symbol/-/micromark-util-symbol-2.0.1.tgz"; sha512 = "sha512-vs5t8Apaud9N28kgCrRUdEed4UJ+wWNvicHLPxCa9ENlYuAY31M0ETy5y1vA33YoNPDFTghEbnh6efaE8h4x0Q=="; }
      { path = "node_modules/micromark-util-types"; url = "https://registry.npmjs.org/micromark-util-types/-/micromark-util-types-2.0.3.tgz"; sha512 = "sha512-oxB2Ik03hI0gv+VNn9tnh1t1YEe9MDPptViAEgfdf3YQHsn0pzGTgCdlSCJXcwhqm8phaEuM7zeEu3QQzVBrPg=="; }
      { path = "node_modules/minimatch"; url = "https://registry.npmjs.org/minimatch/-/minimatch-10.2.6.tgz"; sha512 = "sha512-vpLQEs+VLCr1nU0BXS07maYoFwlDAH0gngQuuttxIwutDFEMHq2blX+8vpgxDdK3J1PwjCJiep77OitTZ4Ll1A=="; }
      { path = "node_modules/minimist"; url = "https://registry.npmjs.org/minimist/-/minimist-1.2.8.tgz"; sha512 = "sha512-2yyAR8qBkN3YuheJanUpWC5U3bb5osDywNB8RzDVlDwDHbocAJveqqj1u8+SVD7jkWT4yvsHCpWqqWqAxb0zCA=="; }
      { path = "node_modules/ms"; url = "https://registry.npmjs.org/ms/-/ms-2.1.3.tgz"; sha512 = "sha512-6FlzubTLZG3J2a/NVCAleEhjzq5oxgHyaCU9yYXvcLsvoVaHJq/s5xXI6/XXP6tz7R9xAOtHnSO/tXtF3WRTlA=="; }
      { path = "node_modules/parse-entities"; url = "https://registry.npmjs.org/parse-entities/-/parse-entities-4.0.2.tgz"; sha512 = "sha512-GG2AQYWoLgL877gQIKeRPGO1xF9+eG1ujIb5soS5gPvLQ1y2o8FL90w2QWNdf9I361Mpp7726c+lj3U0qK1uGw=="; }
      { path = "node_modules/picomatch"; url = "https://registry.npmjs.org/picomatch/-/picomatch-4.0.7.tgz"; sha512 = "sha512-qcJu88Q2IWqJsDD529JKMdwGm/dvInW4HvQnRwiH9JtihJvzGOscDtHE3x1pBKeUOTysQ8kVmLnJ2kJu7yhcGA=="; }
      { path = "node_modules/punycode.js"; url = "https://registry.npmjs.org/punycode.js/-/punycode.js-2.3.1.tgz"; sha512 = "sha512-uxFIHU0YlHYhDQtV4R9J6a52SLx28BCjT+4ieh7IGbgwVJWO+km431c4yRlREUAsAmt/uMjQUyQHNEPf0M39CA=="; }
      { path = "node_modules/re2js"; url = "https://registry.npmjs.org/re2js/-/re2js-2.9.1.tgz"; sha512 = "sha512-JIT3bEEUZTOR2YS1walNEIfH4cF/cQeZcBUFq7ldqO6lR6g0X5CBq/S8rsa9omzZcsNf8qc36jCkWpKKtncrZg=="; }
      { path = "node_modules/run-con"; url = "https://registry.npmjs.org/run-con/-/run-con-1.3.3.tgz"; sha512 = "sha512-Lb7OKM9aaykzyoNiHGhSVCjZsvbyy6qDMp2vDXL+MoCfz3GfNJtHYH7uYsU3QNMyInBk++xx+EZ8xZ8Sxs5fNQ=="; }
      { path = "node_modules/smol-toml"; url = "https://registry.npmjs.org/smol-toml/-/smol-toml-1.9.1.tgz"; sha512 = "sha512-j7WyPdf0CJoutMzMoPLF/bVXHtKZIT9Rb4eGeEbWw8X2t5oirjPgpL+OpaENZrILYaXqYwnVH+qgUwVbl+pUJQ=="; }
      { path = "node_modules/string-width"; url = "https://registry.npmjs.org/string-width/-/string-width-8.3.0.tgz"; sha512 = "sha512-ZbmZM0JCihQN91dWnxoipT2KOEyHqEyfRXUyjuRhW8b/xnqPDoq4gWEVApTVa9db2wN8mmoikgFBbjh71+cGeQ=="; }
      { path = "node_modules/strip-ansi"; url = "https://registry.npmjs.org/strip-ansi/-/strip-ansi-7.2.0.tgz"; sha512 = "sha512-yDPMNjp4WyfYBkHnjIRLfca1i6KMyGCtsVgoKe/z1+6vukgaENdgGBZt+ZmKPc4gavvEZ5OgHfHdrazhgNyG7w=="; }
      { path = "node_modules/strip-json-comments"; url = "https://registry.npmjs.org/strip-json-comments/-/strip-json-comments-3.1.1.tgz"; sha512 = "sha512-6fPc+R4ihwqP6N/aIv2f1gMH8lOVtWQHoqC4yK6oSDVVocumAsfCqjkXnqiYMhmMwS/mEHLp7Vehlt3ql6lEig=="; }
      { path = "node_modules/tinyglobby"; url = "https://registry.npmjs.org/tinyglobby/-/tinyglobby-0.2.17.tgz"; sha512 = "sha512-wXR/dYpcqKmfWpEdZjiKJOwCNFndD0DMnrW/cYjVGttEkBfVgcLFHoNrlj47mjOVic9yyNu65alsgF4NQyTa2g=="; }
      { path = "node_modules/uc.micro"; url = "https://registry.npmjs.org/uc.micro/-/uc.micro-3.0.0.tgz"; sha512 = "sha512-U3PppEkleoTnIfi8BozMx3yju3qc/L6SwqWo2Sw+54PX+PX0q9I+r1Um5HCmqD7n9VDX5/v3vQH/AjA6deDdtw=="; }

      ]}
      ${wrapper "markdownlint" "$out/lib/markdownlint-cli/node_modules/markdownlint-cli/markdownlint.js"}
      # katex's font/metrics build helpers (#!/usr/bin/perl; never run by markdownlint): data, not programs
      chmod -x "$out"/lib/markdownlint-cli/node_modules/katex/src/fonts/make* "$out"/lib/markdownlint-cli/node_modules/katex/src/metrics/*.pl
    '';
    check = ''
      ${chk ''"$out/bin/markdownlint" --version'' "^0\\.50\\.0$"}
      printf '# t\n\n\n\ntext\n' > "$W/t.md"
      ${chk ''"$out/bin/markdownlint" "$W/t.md"'' "MD012"}
    ''; };
}
