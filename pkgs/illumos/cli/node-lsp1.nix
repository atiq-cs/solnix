# cli/node-lsp1.nix -- sql-language-server, the SQL language server of the maintainer's neovim (lspconfig sqlls; lane lsp1,
# 2026-11-28), on solnix's nodejs, as ./node-dd1.nix's lockTree packages: every package of an npm v3 lockfile unpacked at
# its lockfile path from its registry tarball (a fixed-output fetch pinned by the lockfile's sha512), with no npm.
#
# The lockfile is `npm install --package-lock-only` of sql-language-server 1.7.1 (the latest release), with one npm
# override: its `vscode-languageserver-protocol ^3.15.3` pinned to 3.16.0 (with vscode-jsonrpc 6.0.0 and
# vscode-languageserver-types 3.16.0), what upstream's own yarn.lock at v1.7.1 resolves.  The newest match, 3.18.7, has
# an `exports` map that refuses the server's require of vscode-languageserver-protocol/lib/common/protocol (measured:
# ERR_PACKAGE_PATH_NOT_EXPORTED at start).  The tree is the part of it node reaches from the server, minus six of the
# package's own dependencies that the server never loads: sqlite3 (a native addon with an install script, which
# upstream loads lazily only for a sqlite3 connection and then reports as missing), fsevents (macOS only), jest and the
# two @types packages (test and typings), and vscode-languageclient (the editor side of the protocol).  That leaves 161
# packages, none with an install script.
# nixpkgs dropped sql-language-server with nodePackages; this follows node-dd1.nix's layout.  A new file, so no served
# drv moves.
{ tools, world, nodejs }:
let
  fetchurl = import <nix/fetchurl.nix>;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  unpack = src: dir: ''mkdir -p "${dir}"; gzip -dc ${src} | tar xf - -C "${dir}" --strip-components=1 --no-same-owner'';
  lockTree = name: pkgs: builtins.concatStringsSep "\n" (map (q: unpack (fetchurl { inherit (q) url; hash = q.sha512; })
    "$out/lib/${name}/${q.path}") pkgs);
  m = "$out/lib/sql-language-server/node_modules/sql-language-server";
in {
  # sql-language-server (MIT): the SQL language server (PostgreSQL, MySQL, BigQuery; sqlite3 needs the native addon).
  sql-language-server = derivation {
    pname = "sql-language-server"; version = "1.7.1"; name = "sql-language-server-1.7.1";
    inherit tools world; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    args = [ "-c" ''
      set -eu; export PATH="$tools/bin:$world/bin:$world/usr/bin"; /usr/bin/bash ${../path-gate.sh}
      W=$PWD; export HOME=$W; mkdir -p "$out/bin" "$out/lib"
      ${lockTree "sql-language-server" [
      { path = "node_modules/@google-cloud/bigquery"; url = "https://registry.npmjs.org/@google-cloud/bigquery/-/bigquery-5.12.0.tgz"; sha512 = "sha512-UaIvvuKpyJhCRBkxEJXnJwvxOxkGoZHvSs9IsS0MNUS4YphcbWYOyzRMufV5gxdsr7XNSd+36Nj/n/7vyZiCqQ=="; }
      { path = "node_modules/@google-cloud/common"; url = "https://registry.npmjs.org/@google-cloud/common/-/common-3.10.0.tgz"; sha512 = "sha512-XMbJYMh/ZSaZnbnrrOFfR/oQrb0SxG4qh6hDisWCoEbFcBHV0qHQo4uXfeMCzolx2Mfkh6VDaOGg+hyJsmxrlw=="; }
      { path = "node_modules/@google-cloud/paginator"; url = "https://registry.npmjs.org/@google-cloud/paginator/-/paginator-3.0.7.tgz"; sha512 = "sha512-jJNutk0arIQhmpUUQJPJErsojqo834KcyB6X7a1mxuic8i1tKXxde8E69IZxNZawRIlZdIK2QY4WALvlK5MzYQ=="; }
      { path = "node_modules/@google-cloud/projectify"; url = "https://registry.npmjs.org/@google-cloud/projectify/-/projectify-2.1.1.tgz"; sha512 = "sha512-+rssMZHnlh0twl122gXY4/aCrk0G1acBqkHFfYddtsqpYXGxA29nj9V5V9SfC+GyOG00l650f6lG9KL+EpFEWQ=="; }
      { path = "node_modules/@google-cloud/promisify"; url = "https://registry.npmjs.org/@google-cloud/promisify/-/promisify-2.0.4.tgz"; sha512 = "sha512-j8yRSSqswWi1QqUGKVEKOG03Q7qOoZP6/h2zN2YO+F5h2+DHU0bSrHCK9Y7lo2DI9fBd8qGAw795sf+3Jva4yA=="; }
      { path = "node_modules/@joe-re/sql-parser"; url = "https://registry.npmjs.org/@joe-re/sql-parser/-/sql-parser-1.7.1.tgz"; sha512 = "sha512-N2L7Z3HNa4plB28Vw92tWc3AAtnPGGz8iUKMzEgdcCeRW9RWtn7f/8EnknXmQZE15H5nhmnyqT//icVufA4Fhg=="; }
      { path = "node_modules/abort-controller"; url = "https://registry.npmjs.org/abort-controller/-/abort-controller-3.0.0.tgz"; sha512 = "sha512-h8lQ8tacZYnR3vNQTgibj+tODHI5/+l06Au2Pcriv/Gmet0eaj4TwWH41sO9wnHDiQsEj19q0drzdWdeAHtweg=="; }
      { path = "node_modules/agent-base"; url = "https://registry.npmjs.org/agent-base/-/agent-base-6.0.2.tgz"; sha512 = "sha512-RZNwNclF7+MS/8bDg70amg32dyeZGZxiDuQmZxKLAlQjr3jGyLx+4Kkk58UO7D2QdgFIQCovuSuZESne6RG6XQ=="; }
      { path = "node_modules/ajv"; url = "https://registry.npmjs.org/ajv/-/ajv-6.15.0.tgz"; sha512 = "sha512-fgFx7Hfoq60ytK2c7DhnF8jIvzYgOMxfugjLOSMHjLIPgenqa7S7oaagATUq99mV6IYvN2tRmC0wnTYX6iPbMw=="; }
      { path = "node_modules/ansi-regex"; url = "https://registry.npmjs.org/ansi-regex/-/ansi-regex-5.0.1.tgz"; sha512 = "sha512-quJQXlTSUGL2LH9SUXo8VwsY4soanhgo6LNSm84E1LBcE8s3O0wpdiRzyR9z/ZZJMlMWv37qOOb9pdJlMUEKFQ=="; }
      { path = "node_modules/ansi-styles"; url = "https://registry.npmjs.org/ansi-styles/-/ansi-styles-4.3.0.tgz"; sha512 = "sha512-zbB9rCJAT1rbjiVDb2hqKFHNYLxgtk8NURxZ3IZwD3F6NtxbXZQCnnSi1Lkx+IDohdPlFp222wVALIheZJQSEg=="; }
      { path = "node_modules/ansicolors"; url = "https://registry.npmjs.org/ansicolors/-/ansicolors-0.3.2.tgz"; sha512 = "sha512-QXu7BPrP29VllRxH8GwB7x5iX5qWKAAMLqKQGWTeLWVlNHNOpVMJ91dsxQAIWXpjuW5wqvxu3Jd/nRjrJ+0pqg=="; }
      { path = "node_modules/argparse"; url = "https://registry.npmjs.org/argparse/-/argparse-1.0.10.tgz"; sha512 = "sha512-o5Roy6tNG4SL/FOkCAN6RzjiakZS25RLYFrcMttJqbdd8BWrnA+fGz57iN5Pb06pvBGvl5gQ0B48dJlslXvoTg=="; }
      { path = "node_modules/arrify"; url = "https://registry.npmjs.org/arrify/-/arrify-2.0.1.tgz"; sha512 = "sha512-3duEwti880xqi4eAMN8AyR4a0ByT90zoYdLlevfrvU43vb0YZwZVfxOgxWrLXXXpyugL0hNZc9G6BiB5B3nUug=="; }
      { path = "node_modules/asn1"; url = "https://registry.npmjs.org/asn1/-/asn1-0.2.6.tgz"; sha512 = "sha512-ix/FxPn0MDjeyJ7i/yoHGFt/EX6LyNbxSEhPPXODPL+KB0VPk86UYfL0lMdy+KCnv+fmvIzySwaK5COwqVbWTQ=="; }
      { path = "node_modules/base64-js"; url = "https://registry.npmjs.org/base64-js/-/base64-js-1.5.1.tgz"; sha512 = "sha512-AKpaYlHn8t4SVbOHCy+b5+KKgvR4vrsD8vbvrbiQJps7fKDTkjkDry6ji0rUJjC0kzbNePLwzxq8iypo41qeWA=="; }
      { path = "node_modules/bcrypt-pbkdf"; url = "https://registry.npmjs.org/bcrypt-pbkdf/-/bcrypt-pbkdf-1.0.2.tgz"; sha512 = "sha512-qeFIXtP4MSoi6NLqO12WfqARWWuCKi2Rn/9hJLEmtB5yTNr9DqFWkJRCf2qShWzPeAMRnOgCrq0sg/KLv5ES9w=="; }
      { path = "node_modules/big.js"; url = "https://registry.npmjs.org/big.js/-/big.js-6.2.2.tgz"; sha512 = "sha512-y/ie+Faknx7sZA5MfGA2xKlu0GDv8RWrXGsmlteyJQ2lvoKv9GBK/fpRMc2qlSoBAgNxrixICFCBefIq8WCQpQ=="; }
      { path = "node_modules/bignumber.js"; url = "https://registry.npmjs.org/bignumber.js/-/bignumber.js-9.3.1.tgz"; sha512 = "sha512-Ko0uX15oIUS7wJ3Rb30Fs6SkVbLmPBAKdlm7q9+ak9bbIeFf0MwuBsQV6z7+X768/cHsfg+WlysDWJcmthjsjQ=="; }
      { path = "node_modules/buffer-equal-constant-time"; url = "https://registry.npmjs.org/buffer-equal-constant-time/-/buffer-equal-constant-time-1.0.1.tgz"; sha512 = "sha512-zRpUiDwd/xk6ADqPMATG8vc9VPrkck7T07OIx0gnjmJAnHnTVXNQG3vfvWNuiZIkwu9KrKdA1iJKfsfTVxE6NA=="; }
      { path = "node_modules/call-bind-apply-helpers"; url = "https://registry.npmjs.org/call-bind-apply-helpers/-/call-bind-apply-helpers-1.0.2.tgz"; sha512 = "sha512-Sp1ablJ0ivDkSzjcaJdxEunN5/XvksFJ2sMBFfq6x0ryhQV/2b/KwFe21cMpmHtPOSij8K99/wSfoEuTObmuMQ=="; }
      { path = "node_modules/call-bound"; url = "https://registry.npmjs.org/call-bound/-/call-bound-1.0.4.tgz"; sha512 = "sha512-+ys997U96po4Kx/ABpBCqhA9EuxJaQWDQg7295H4hBphv3IZg0boBKuwYpt4YXp6MZ5AmZQnU/tyMTlRpaSejg=="; }
      { path = "node_modules/cardinal"; url = "https://registry.npmjs.org/cardinal/-/cardinal-2.1.1.tgz"; sha512 = "sha512-JSr5eOgoEymtYHBjNWyjrMqet9Am2miJhlfKNdqLp6zoeAh0KN5dRAcxlecj5mAJrmQomgiOBj35xHLrFjqBpw=="; }
      { path = "node_modules/chalk"; url = "https://registry.npmjs.org/chalk/-/chalk-4.1.2.tgz"; sha512 = "sha512-oKnbhFyRIXpUuez8iBMmyEa4nbj4IOQyuhc/wy9kY7/WVPcwIO9VA668Pu8RkO7+0G76SLROeyw9CpQ061i4mA=="; }
      { path = "node_modules/cliui"; url = "https://registry.npmjs.org/cliui/-/cliui-8.0.1.tgz"; sha512 = "sha512-BSeNnyus75C4//NQ9gQt1/csTXyo/8Sb+afLAkzAptFuMsod9HFokGNudZpi/oQV73hnVK+sR+5PVRMd+Dr7YQ=="; }
      { path = "node_modules/color-convert"; url = "https://registry.npmjs.org/color-convert/-/color-convert-2.0.1.tgz"; sha512 = "sha512-RRECPsj7iu/xb5oKYcsFHSppFNnsj/52OVTRKb4zP5onXwVF3zVmmToNcOfGC+CRDpfK/U584fMg38ZHCaElKQ=="; }
      { path = "node_modules/color-name"; url = "https://registry.npmjs.org/color-name/-/color-name-1.1.4.tgz"; sha512 = "sha512-dOy+3AuW3a2wNbZHIuMZpTcgjGuLU/uBL/ubcZF9OXbDo8ff4O8yVp5Bf0efS8uEoYo5q4Fx7dY9OgQGXgAsQA=="; }
      { path = "node_modules/commander"; url = "https://registry.npmjs.org/commander/-/commander-10.0.1.tgz"; sha512 = "sha512-y4Mg2tXshplEbSGzx7amzPwKKOCGuoSRP/CjEdwwk0FOGlUbq6lKuoyDZTNZkmxHdJtp54hdfY/JUrdL7Xfdug=="; }
      { path = "node_modules/date-format"; url = "https://registry.npmjs.org/date-format/-/date-format-4.0.14.tgz"; sha512 = "sha512-39BOQLs9ZjKh0/patS9nrT8wc3ioX3/eA/zgbKNopnF2wCqJEoxywwwElATYvRsXdnOxA/OQeQoFZ3rFjVajhg=="; }
      { path = "node_modules/debug"; url = "https://registry.npmjs.org/debug/-/debug-4.4.3.tgz"; sha512 = "sha512-RGwwWnwQvkVfavKVt22FGLw+xYSdzARwm0ru6DhTVA3umU5hZc28V3kO4stgYryrTlLpuvgI9GiijltAjNbcqA=="; }
      { path = "node_modules/denque"; url = "https://registry.npmjs.org/denque/-/denque-2.1.0.tgz"; sha512 = "sha512-HVQE3AAb/pxF8fQAoiqpvg9i3evqug3hoiwakOyZAwJm+6vZehbkYXZ0l4JxS+I3QxM97v5aaRNhj8v5oBhekw=="; }
      { path = "node_modules/dunder-proto"; url = "https://registry.npmjs.org/dunder-proto/-/dunder-proto-1.0.1.tgz"; sha512 = "sha512-KIN/nDJBQRcXw0MLVhZE9iQHmG68qAVIBg9CqmUYjmQIhgij9U5MFvrqkUL5FbtyyzZuOeOt0zdeRe4UY7ct+A=="; }
      { path = "node_modules/duplexify"; url = "https://registry.npmjs.org/duplexify/-/duplexify-4.1.3.tgz"; sha512 = "sha512-M3BmBhwJRZsSx38lZyhE53Csddgzl5R7xGJNk7CVddZD6CcmwMCH8J+7AprIrQKH7TonKxaCjcv27Qmf+sQ+oA=="; }
      { path = "node_modules/ecdsa-sig-formatter"; url = "https://registry.npmjs.org/ecdsa-sig-formatter/-/ecdsa-sig-formatter-1.0.11.tgz"; sha512 = "sha512-nagl3RYrbNv6kQkeJIpt6NJZy8twLB/2vtz6yN9Z4vRKHN4/QZJIEbqohALSgwKdnksuY3k5Addp5lg8sVoVcQ=="; }
      { path = "node_modules/emoji-regex"; url = "https://registry.npmjs.org/emoji-regex/-/emoji-regex-8.0.0.tgz"; sha512 = "sha512-MSjYzcWNOA0ewAHpz0MxpYFvwg6yjy1NG3xteoqz644VCo/RPgnr1/GGt+ic3iJTzQ8Eu3TdM14SawnVUmGE6A=="; }
      { path = "node_modules/end-of-stream"; url = "https://registry.npmjs.org/end-of-stream/-/end-of-stream-1.4.5.tgz"; sha512 = "sha512-ooEGc6HP26xXq/N+GCGOT0JKCLDGrq2bQUZrQ7gyrJiZANJ/8YDTxTpQBXGMn+WbIQXNVpyWymm7KYVICQnyOg=="; }
      { path = "node_modules/ent"; url = "https://registry.npmjs.org/ent/-/ent-2.2.2.tgz"; sha512 = "sha512-kKvD1tO6BM+oK9HzCPpUdRb4vKFQY/FPTFmurMvh6LlN68VMrdj77w8yp51/kDbpkFOS9J8w5W6zIzgM2H8/hw=="; }
      { path = "node_modules/es-define-property"; url = "https://registry.npmjs.org/es-define-property/-/es-define-property-1.0.1.tgz"; sha512 = "sha512-e3nRfgfUZ4rNGL232gUgX06QNyyez04KdjFrF+LTRoOXmrOgFKDg4BCdsjW8EnT69eqdYGmRpJwiPVYNrCaW3g=="; }
      { path = "node_modules/es-errors"; url = "https://registry.npmjs.org/es-errors/-/es-errors-1.3.0.tgz"; sha512 = "sha512-Zf5H2Kxt2xjTvbJvP2ZWLEICxA6j+hAmMzIlypy4xcBg1vKVnx89Wy0GbS+kf5cwCVFFzdCFh2XSCFNULS6csw=="; }
      { path = "node_modules/es-object-atoms"; url = "https://registry.npmjs.org/es-object-atoms/-/es-object-atoms-1.1.2.tgz"; sha512 = "sha512-HWcBoN6NileqtSydK2FqHbS/LoDd2pqrnQHLyJzBj4kOp/ky2MWMN694xOfkK8/SnUsW2DH7EfyVlydKCsm1Zw=="; }
      { path = "node_modules/escalade"; url = "https://registry.npmjs.org/escalade/-/escalade-3.2.0.tgz"; sha512 = "sha512-WUj2qlxaQtO4g6Pq5c29GTcWGDyd8itL8zTlipgECz3JesAiiOKotd8JU6otB3PACgG6xkJUyVhboMS+bje/jA=="; }
      { path = "node_modules/esprima"; url = "https://registry.npmjs.org/esprima/-/esprima-4.0.1.tgz"; sha512 = "sha512-eGuFFw7Upda+g4p+QHvnW0RyTX/SVeJBDM/gCtMARO0cLuT2HcEKnTPvhjV6aGeqrCB/sbNop0Kszm0jsaWU4A=="; }
      { path = "node_modules/event-target-shim"; url = "https://registry.npmjs.org/event-target-shim/-/event-target-shim-5.0.1.tgz"; sha512 = "sha512-i/2XbnSz/uxRCU6+NdVJgKWDTM427+MqYbkQzD321DuCQJUqOuJKIA0IM2+W2xtYHdKOmZ4dR6fExsd4SXL+WQ=="; }
      { path = "node_modules/extend"; url = "https://registry.npmjs.org/extend/-/extend-3.0.2.tgz"; sha512 = "sha512-fjquC59cD7CyW6urNXK0FBufkZcoiGG80wTuPujX590cB5Ttln20E2UB4S/WARVqhXffZl2LNgS+gQdPIIim/g=="; }
      { path = "node_modules/fast-deep-equal"; url = "https://registry.npmjs.org/fast-deep-equal/-/fast-deep-equal-3.1.3.tgz"; sha512 = "sha512-f3qQ9oQy9j2AhBe/H9VC91wLmKBCCU/gDOnKNAYG5hswO7BLKj09Hc5HYNz9cGI++xlpDCIgDaitVs03ATR84Q=="; }
      { path = "node_modules/fast-json-stable-stringify"; url = "https://registry.npmjs.org/fast-json-stable-stringify/-/fast-json-stable-stringify-2.1.0.tgz"; sha512 = "sha512-lhd/wF+Lk98HZoTCtlVraHtfh5XYijIjalXck7saUtuanSDyLMxnHhSXEDJqHxD7msR8D0uCmqlkwjCV8xvwHw=="; }
      { path = "node_modules/fast-text-encoding"; url = "https://registry.npmjs.org/fast-text-encoding/-/fast-text-encoding-1.0.6.tgz"; sha512 = "sha512-VhXlQgj9ioXCqGstD37E/HBeqEGV/qOD/kmbVG8h5xKBYvM1L3lR1Zn4555cQ8GkYbJa8aJSipLPndE1k6zK2w=="; }
      { path = "node_modules/flatted"; url = "https://registry.npmjs.org/flatted/-/flatted-3.4.4.tgz"; sha512 = "sha512-5+ybhBZANEJxaH3X5evAFatUxLfEHSr7n6kYJ+1Qd0mUqr4eu9gIf6GDbWHf8RJijHrjjO8G+la14SlL2SeS1Q=="; }
      { path = "node_modules/fs-extra"; url = "https://registry.npmjs.org/fs-extra/-/fs-extra-8.1.0.tgz"; sha512 = "sha512-yhlQgA6mnOJUKOsRUFsgJdQCvkKhcz8tlZG5HBQfReYZy46OwLcY+Zia0mtdHsOo9y/hP+CxMN0TU9QxoOtG4g=="; }
      { path = "node_modules/function-bind"; url = "https://registry.npmjs.org/function-bind/-/function-bind-1.1.2.tgz"; sha512 = "sha512-7XHNxH7qX9xG5mIwxkhumTox/MIRNcOgDrxWsMt2pAr23WHp6MrRlN7FBSFpCpr+oVO0F744iUgR82nJMfG2SA=="; }
      { path = "node_modules/gaxios"; url = "https://registry.npmjs.org/gaxios/-/gaxios-4.3.3.tgz"; sha512 = "sha512-gSaYYIO1Y3wUtdfHmjDUZ8LWaxJQpiavzbF5Kq53akSzvmVg0RfyOcFDbO1KJ/KCGRFz2qG+lS81F0nkr7cRJA=="; }
      { path = "node_modules/gcp-metadata"; url = "https://registry.npmjs.org/gcp-metadata/-/gcp-metadata-4.3.1.tgz"; sha512 = "sha512-x850LS5N7V1F3UcV7PoupzGsyD6iVwTVvsh3tbXfkctZnBnjW5yu5z1/3k3SehF7TyoTIe78rJs02GMMy+LF+A=="; }
      { path = "node_modules/generate-function"; url = "https://registry.npmjs.org/generate-function/-/generate-function-2.3.1.tgz"; sha512 = "sha512-eeB5GfMNeevm/GRYq20ShmsaGcmI81kIX2K9XQx5miC8KdHaC6Jm0qQ8ZNeGOi7wYB8OsdxKs+Y2oVuTFuVwKQ=="; }
      { path = "node_modules/get-caller-file"; url = "https://registry.npmjs.org/get-caller-file/-/get-caller-file-2.0.5.tgz"; sha512 = "sha512-DyFP3BM/3YHTQOCUL/w0OZHR0lpKeGrxotcHWcqNEdnltqFwXVfhEBQ94eIo34AfQpo0rGki4cyIiftY06h2Fg=="; }
      { path = "node_modules/get-intrinsic"; url = "https://registry.npmjs.org/get-intrinsic/-/get-intrinsic-1.3.0.tgz"; sha512 = "sha512-9fSjSaos/fRIVIp+xSJlE6lfwhES7LNtKaCBIamHsjr2na1BiABJPo0mOjjz8GJDURarmCPGqaiVg5mfjb98CQ=="; }
      { path = "node_modules/get-proto"; url = "https://registry.npmjs.org/get-proto/-/get-proto-1.0.1.tgz"; sha512 = "sha512-sTSfBjoXBp89JvIKIefqw7U2CCebsc74kiY6awiGogKtoSGbgjYE/G/+l9sF3MWFPNc9IcoOC4ODfKHfxFmp0g=="; }
      { path = "node_modules/google-auth-library"; url = "https://registry.npmjs.org/google-auth-library/-/google-auth-library-7.14.1.tgz"; sha512 = "sha512-5Rk7iLNDFhFeBYc3s8l1CqzbEBcdhwR193RlD4vSNFajIcINKI8W8P0JLmBpwymHqqWbX34pJDQu39cSy/6RsA=="; }
      { path = "node_modules/google-p12-pem"; url = "https://registry.npmjs.org/google-p12-pem/-/google-p12-pem-3.1.4.tgz"; sha512 = "sha512-HHuHmkLgwjdmVRngf5+gSmpkyaRI6QmOg77J8tkNBHhNEI62sGHyw4/+UkgyZEI7h84NbWprXDJ+sa3xOYFvTg=="; }
      { path = "node_modules/gopd"; url = "https://registry.npmjs.org/gopd/-/gopd-1.2.0.tgz"; sha512 = "sha512-ZUKRh6/kUFoAiTAtTYPZJ3hw9wNxx+BIBOijnlG9PnrJsCcSjs1wyyD6vJpaYtgnzDrKYRSqf3OO6Rfa93xsRg=="; }
      { path = "node_modules/graceful-fs"; url = "https://registry.npmjs.org/graceful-fs/-/graceful-fs-4.2.12.tgz"; sha512 = "sha512-iuyGF2E4oafQfPsRrG2wtY2ILupMhvtdrhzrxB+0VcjsPpSPttpfYdjnGFGsTi5MaJFjI1jOKHPQ6UTbTj9TAw=="; }
      { path = "node_modules/gtoken"; url = "https://registry.npmjs.org/gtoken/-/gtoken-5.3.2.tgz"; sha512 = "sha512-gkvEKREW7dXWF8NV8pVrKfW7WqReAmjjkMBh6lNCCGOM4ucS0r0YyXXl0r/9Yj8wcW/32ISkfc8h5mPTDbtifQ=="; }
      { path = "node_modules/has-flag"; url = "https://registry.npmjs.org/has-flag/-/has-flag-4.0.0.tgz"; sha512 = "sha512-EykJT/Q1KjTWctppgIAgfSO0tKVuZUjhgMr17kqTumMl6Afv3EISleU7qZUzoXDFTAHTDC4NOoG/ZxU3EvlMPQ=="; }
      { path = "node_modules/has-symbols"; url = "https://registry.npmjs.org/has-symbols/-/has-symbols-1.1.0.tgz"; sha512 = "sha512-1cDNdwJ2Jaohmb3sg4OmKaMBwuC48sYni5HUw2DvsC8LjGTLK9h+eb1X6RyuOHe4hT0ULCW68iomhjUoKUqlPQ=="; }
      { path = "node_modules/has-tostringtag"; url = "https://registry.npmjs.org/has-tostringtag/-/has-tostringtag-1.0.2.tgz"; sha512 = "sha512-NqADB8VjPFLM2V0VvHUewwwsw0ZWBaIdgo+ieHtK3hasLz4qeCRjYcqfB6AQrBggRKppKF8L52/VqdVsO47Dlw=="; }
      { path = "node_modules/hasown"; url = "https://registry.npmjs.org/hasown/-/hasown-2.0.4.tgz"; sha512 = "sha512-T2UbfbBEF32wiepXIsMlTW9+dDYC6wMh/t/vYA4tuOMKqWz/n3vr1NFSxQiyP+zk2mXsoMA/i/7qV6LKut1t1A=="; }
      { path = "node_modules/https-proxy-agent"; url = "https://registry.npmjs.org/https-proxy-agent/-/https-proxy-agent-5.0.1.tgz"; sha512 = "sha512-dFcAjpTQFgoLMzC2VwU+C/CbS7uRL0lWmxDITmqm7C+7F0Odmj6s9l6alZc6AELXhrnggM2CeWSXHGOdX2YtwA=="; }
      { path = "node_modules/iconv-lite"; url = "https://registry.npmjs.org/iconv-lite/-/iconv-lite-0.6.3.tgz"; sha512 = "sha512-4fCk79wshMdzMp2rH06qWrJE4iolqLhCUH+OiuIgU++RB0+94NlDL81atO7GX55uUKueo0txHNtvEyI6D7WdMw=="; }
      { path = "node_modules/inherits"; url = "https://registry.npmjs.org/inherits/-/inherits-2.0.4.tgz"; sha512 = "sha512-k/vGaX4/Yla3WzyMCvTQOXYeIHvqOKtnqBduzTHpzpQZzAskKMhZ2K+EnBiSM9zGSoIFeMpXKxa4dYeZIQqewQ=="; }
      { path = "node_modules/is"; url = "https://registry.npmjs.org/is/-/is-3.3.2.tgz"; sha512 = "sha512-a2xr4E3s1PjDS8ORcGgXpWx6V+liNs+O3JRD2mb9aeugD7rtkkZ0zgLdYgw0tWsKhsdiezGYptSiMlVazCBTuQ=="; }
      { path = "node_modules/is-fullwidth-code-point"; url = "https://registry.npmjs.org/is-fullwidth-code-point/-/is-fullwidth-code-point-3.0.0.tgz"; sha512 = "sha512-zymm5+u+sCsSWyD9qNaejV3DFvhCKclKdizYaJUuHA83RLjb7nSuGnddCHGv0hk+KY7BMAlsWeK4Ueg6EV6XQg=="; }
      { path = "node_modules/is-property"; url = "https://registry.npmjs.org/is-property/-/is-property-1.0.2.tgz"; sha512 = "sha512-Ks/IoX00TtClbGQr4TWXemAnktAQvYB7HzcCxDGqEZU6oCmb2INHuOoKxbtR+HFkmYWBKv/dOZtGRiAjDhj92g=="; }
      { path = "node_modules/is-regex"; url = "https://registry.npmjs.org/is-regex/-/is-regex-1.2.1.tgz"; sha512 = "sha512-MjYsKHO5O7mCsmRGxWcLWheFqN9DJ/2TmngvjKXihe6efViPqc274+Fx/4fYj/r03+ESvBdTXK0V6tA3rgez1g=="; }
      { path = "node_modules/is-stream"; url = "https://registry.npmjs.org/is-stream/-/is-stream-2.0.1.tgz"; sha512 = "sha512-hFoiJiTl63nn+kstHGBtewWSKnQLpyb155KHheA1l39uvtO9nWIop1p3udqPcUd/xbF1VLMO4n7OI6p7RbngDg=="; }
      { path = "node_modules/js-yaml"; url = "https://registry.npmjs.org/js-yaml/-/js-yaml-3.15.2.tgz"; sha512 = "sha512-6EuL879VkRA+1Cz578mKMiKvjPNEuk6+r1JaFzoSWejZmtf7xWbIyw1e3KkxlkzTIt9Taw6JBhEppG7utc1P+w=="; }
      { path = "node_modules/json-bigint"; url = "https://registry.npmjs.org/json-bigint/-/json-bigint-1.0.0.tgz"; sha512 = "sha512-SiPv/8VpZuWbvLSMtTDU8hEfrZWg/mH/nV/b4o0CYbSxu1UIQPLdwKOCIyLQX+VIPO5vrLX3i8qtqFyhdPSUSQ=="; }
      { path = "node_modules/json-schema-traverse"; url = "https://registry.npmjs.org/json-schema-traverse/-/json-schema-traverse-0.4.1.tgz"; sha512 = "sha512-xbbCH5dCYU5T8LcEhhuh7HJ88HXuW3qsI3Y0zOZFKfZEHcpWiHU/Jxzk629Brsab/mMiHQti9wMP+845RPe3Vg=="; }
      { path = "node_modules/jsonfile"; url = "https://registry.npmjs.org/jsonfile/-/jsonfile-4.0.0.tgz"; sha512 = "sha512-m6F1R3z8jjlf2imQHS2Qez5sjKWQzbuuhuJ/FKYFRZvPE3PuHcSMVZzfsLhGVOkfd20obL5SWEBew5ShlquNxg=="; }
      { path = "node_modules/jwa"; url = "https://registry.npmjs.org/jwa/-/jwa-2.0.1.tgz"; sha512 = "sha512-hRF04fqJIP8Abbkq5NKGN0Bbr3JxlQ+qhZufXVr0DvujKy93ZCbXZMHDL4EOtodSbCWxOqR8MS1tXA5hwqCXDg=="; }
      { path = "node_modules/jws"; url = "https://registry.npmjs.org/jws/-/jws-4.0.1.tgz"; sha512 = "sha512-EKI/M/yqPncGUUh44xz0PxSidXFr/+r0pA70+gIYhjv+et7yxM+s29Y+VGDkovRofQem0fs7Uvf4+YmAdyRduA=="; }
      { path = "node_modules/log4js"; url = "https://registry.npmjs.org/log4js/-/log4js-6.9.1.tgz"; sha512 = "sha512-1somDdy9sChrr9/f4UlzhdaGfDR2c/SaD2a4T7qEkG4jTS57/B3qmnjLYePwQ8cqWnUHZI0iAKxMBpCZICiZ2g=="; }
      { path = "node_modules/long"; url = "https://registry.npmjs.org/long/-/long-4.0.0.tgz"; sha512 = "sha512-XsP+KhQif4bjX1kbuSiySJFNAehNxgLb6hPRGJ9QsUr8ajHkuXGdrHmFUTUUXhDwVX2R5bY4JNZEwbUiMhV+MA=="; }
      { path = "node_modules/lru-cache"; url = "https://registry.npmjs.org/lru-cache/-/lru-cache-6.0.0.tgz"; sha512 = "sha512-Jo6dJ04CmSjuznwJSS3pUeWmd/H0ffTlkXXgwZi+eq1UCmqQwCh+eLsYOYCwY991i2Fah4h1BEMCx4qThGbsiA=="; }
      { path = "node_modules/lru.min"; url = "https://registry.npmjs.org/lru.min/-/lru.min-1.1.5.tgz"; sha512 = "sha512-5J9ysMYUpYIg9RF2vJpy9SinEmSviFSe0GyPpCQ4L5QSkLAgeLXlTAOu2ZwWUU5m+0SBl6gUU1R1ZQB3aKypfA=="; }
      { path = "node_modules/math-intrinsics"; url = "https://registry.npmjs.org/math-intrinsics/-/math-intrinsics-1.1.0.tgz"; sha512 = "sha512-/IXtbwEk5HTPyEwyKX6hGkYXxM9nbj64B+ilVJnC/R6B0pH5G4V3b0pVbL7DBj4tkhBAppbQUlf6F6Xl9LHu1g=="; }
      { path = "node_modules/ms"; url = "https://registry.npmjs.org/ms/-/ms-2.1.3.tgz"; sha512 = "sha512-6FlzubTLZG3J2a/NVCAleEhjzq5oxgHyaCU9yYXvcLsvoVaHJq/s5xXI6/XXP6tz7R9xAOtHnSO/tXtF3WRTlA=="; }
      { path = "node_modules/mysql2"; url = "https://registry.npmjs.org/mysql2/-/mysql2-2.3.3.tgz"; sha512 = "sha512-wxJUev6LgMSgACDkb/InIFxDprRa6T95+VEoR+xPvtngtccNH2dGjEB/fVZ8yg1gWv1510c9CvXuJHi5zUm0ZA=="; }
      { path = "node_modules/named-placeholders"; url = "https://registry.npmjs.org/named-placeholders/-/named-placeholders-1.1.6.tgz"; sha512 = "sha512-Tz09sEL2EEuv5fFowm419c1+a/jSMiBjI9gHxVLrVdbUkkNUUfjsVYs9pVZu5oCon/kmRh9TfLEObFtkVxmY0w=="; }
      { path = "node_modules/node-fetch"; url = "https://registry.npmjs.org/node-fetch/-/node-fetch-2.7.0.tgz"; sha512 = "sha512-c4FRfUm/dbcWZ7U+1Wq0AwCyFL+3nt2bEw05wfxSz+DWpWsitgmSgYmy2dQdWyKC1694ELPqMs/YzUSNozLt8A=="; }
      { path = "node_modules/node-fetch/node_modules/tr46"; url = "https://registry.npmjs.org/tr46/-/tr46-0.0.3.tgz"; sha512 = "sha512-N3WMsuqV66lT30CrXNbEjx4GEwlow3v6rr4mCcv6prnfwhS01rkgyFdjPNBYd9br7LpXV1+Emh01fHnq2Gdgrw=="; }
      { path = "node_modules/node-fetch/node_modules/webidl-conversions"; url = "https://registry.npmjs.org/webidl-conversions/-/webidl-conversions-3.0.1.tgz"; sha512 = "sha512-2JAn3z8AR6rjK8Sm8orRC0h/bcl/DqL7tRPdGZ4I1CjdF+EaMLmYxBHyXuKL849eucPFhvBoxMsflfOb8kxaeQ=="; }
      { path = "node_modules/node-fetch/node_modules/whatwg-url"; url = "https://registry.npmjs.org/whatwg-url/-/whatwg-url-5.0.0.tgz"; sha512 = "sha512-saE57nupxk6v3HY35+jzBwYa0rKSy0XR8JSxZPwgLr7ys0IBzhGviA1/TUGJLmSVqs8pb9AnvICXEuOHLprYTw=="; }
      { path = "node_modules/node-forge"; url = "https://registry.npmjs.org/node-forge/-/node-forge-1.4.4.tgz"; sha512 = "sha512-T6VRRpF3+czIGcXW/LOeoD7Ej28d8CF1UMEAbJyJRUtYMvyXAgxUPW2kbUibumvV9LiUQAznJOFyeYclzSJMMg=="; }
      { path = "node_modules/node-ssh-forward"; url = "https://registry.npmjs.org/node-ssh-forward/-/node-ssh-forward-0.6.3.tgz"; sha512 = "sha512-iGO0N7zB66mo1sVF9kP6b81TGATMURfwWEUK6P2nimgG/jDR9Q7nHbMUFjNqd+VuWgMqWzURF1jRJwcVM2s8yg=="; }
      { path = "node_modules/once"; url = "https://registry.npmjs.org/once/-/once-1.4.0.tgz"; sha512 = "sha512-lNaJgI+2Q5URQBkccEKHTQOPaXdUxnZZElQTZY0MFUAuaEqe1E+Nyvgdz/aIyNi6Z9MzO5dv1H8n58/GELp3+w=="; }
      { path = "node_modules/p-event"; url = "https://registry.npmjs.org/p-event/-/p-event-4.2.0.tgz"; sha512 = "sha512-KXatOjCRXXkSePPb1Nbi0p0m+gQAwdlbhi4wQKJPI1HsMQS9g+Sqp2o+QHziPr7eYJyOZet836KoHEVM1mwOrQ=="; }
      { path = "node_modules/p-finally"; url = "https://registry.npmjs.org/p-finally/-/p-finally-1.0.0.tgz"; sha512 = "sha512-LICb2p9CB7FS+0eR1oqWnHhp0FljGLZCWBE9aix0Uye9W8LTQPwMTYVGWQWIw9RdQiDg4+epXQODwIYJtSJaow=="; }
      { path = "node_modules/p-timeout"; url = "https://registry.npmjs.org/p-timeout/-/p-timeout-3.2.0.tgz"; sha512 = "sha512-rhIwUycgwwKcP9yTOOFK/AKsAopjjCakVqLHePO3CC6Mir1Z99xT+R63jZxAT5lFZLa2inS5h+ZS2GvR99/FBg=="; }
      { path = "node_modules/peggy"; url = "https://registry.npmjs.org/peggy/-/peggy-3.0.2.tgz"; sha512 = "sha512-n7chtCbEoGYRwZZ0i/O3t1cPr6o+d9Xx4Zwy2LYfzv0vjchMBU0tO+qYYyvZloBPcgRgzYvALzGWHe609JjEpg=="; }
      { path = "node_modules/pg"; url = "https://registry.npmjs.org/pg/-/pg-8.23.1.tgz"; sha512 = "sha512-aL96AHANtWjPLDOLqnhx+ngp9+UK7ETEU8VJrDCGvsSSi/mGLcWYsS6Herg7lmaBJe4uwrfqsa7gTEFaSizDoQ=="; }
      { path = "node_modules/pg-cloudflare"; url = "https://registry.npmjs.org/pg-cloudflare/-/pg-cloudflare-1.4.1.tgz"; sha512 = "sha512-6PQbsFWZcp9EmJEwy5cGQ2La+AMWpP46lgbb8X+U/XsHIUweYDNCpeuKck5RxL2MdVFi7krbbEi5nX4Zh7JhrQ=="; }
      { path = "node_modules/pg-connection-string"; url = "https://registry.npmjs.org/pg-connection-string/-/pg-connection-string-2.14.1.tgz"; sha512 = "sha512-qR3kGNPBLpCNtz0evbKA0Y/MRFXwSSdT+pTJvYp/bXTcReZbvX1kzF0IyTc1QnxqF7AZbOeBhNL8R5mYQZV/MA=="; }
      { path = "node_modules/pg-int8"; url = "https://registry.npmjs.org/pg-int8/-/pg-int8-1.0.1.tgz"; sha512 = "sha512-WCtabS6t3c8SkpDBUlb1kjOs7l66xsGdKpIPZsg4wR+B3+u9UAum2odSsF9tnvxg80h4ZxLWMy4pRjOsFIqQpw=="; }
      { path = "node_modules/pg-pool"; url = "https://registry.npmjs.org/pg-pool/-/pg-pool-3.14.0.tgz"; sha512 = "sha512-gKtPkFdQPU3DksooVLi9LsjZxrsBUZIpa+7aVx+LV5pNh0KzP4Zleud2po+ConrxbuXGBJ6Hfer6hdgpIBpBaw=="; }
      { path = "node_modules/pg-protocol"; url = "https://registry.npmjs.org/pg-protocol/-/pg-protocol-1.16.1.tgz"; sha512 = "sha512-p9VOFMiHB/ZbJATetbg+99PxssTVSQRnyuPSQ67mN1+1KBOjZaZ83ZQzltnxPhJwSsC3nwVjJ10DVJlerbFzLg=="; }
      { path = "node_modules/pg-types"; url = "https://registry.npmjs.org/pg-types/-/pg-types-2.2.0.tgz"; sha512 = "sha512-qTAAlrEsl8s4OiEQY69wDvcMIdQN6wdz5ojQiOy6YRMuynxenON0O5oCpJI6lshc6scgAY8qvJ2On/p+CXY0GA=="; }
      { path = "node_modules/pgpass"; url = "https://registry.npmjs.org/pgpass/-/pgpass-1.0.5.tgz"; sha512 = "sha512-FdW9r/jQZhSeohs1Z3sI1yxFQNFvMcnmfuj4WBMUTxOrAyLMaTcE1aAMBiTlbMNaXvBCQuVi0R7hd8udDSP7ug=="; }
      { path = "node_modules/postgres-array"; url = "https://registry.npmjs.org/postgres-array/-/postgres-array-2.0.0.tgz"; sha512 = "sha512-VpZrUqU5A69eQyW2c5CA1jtLecCsN2U/bD6VilrFDWq5+5UIEVO7nazS3TEcHf1zuPYO/sqGvUvW62g86RXZuA=="; }
      { path = "node_modules/postgres-bytea"; url = "https://registry.npmjs.org/postgres-bytea/-/postgres-bytea-1.0.1.tgz"; sha512 = "sha512-5+5HqXnsZPE65IJZSMkZtURARZelel2oXUEO8rH83VS/hxH5vv1uHquPg5wZs8yMAfdv971IU+kcPUczi7NVBQ=="; }
      { path = "node_modules/postgres-date"; url = "https://registry.npmjs.org/postgres-date/-/postgres-date-1.0.7.tgz"; sha512 = "sha512-suDmjLVQg78nMK2UZ454hAG+OAW+HQPZ6n++TNDUX+L0+uUlLywnoxJKDou51Zm+zTCjrCl0Nq6J9C5hP9vK/Q=="; }
      { path = "node_modules/postgres-interval"; url = "https://registry.npmjs.org/postgres-interval/-/postgres-interval-1.2.0.tgz"; sha512 = "sha512-9ZhXKM/rw350N1ovuWHbGxnGh/SNJ4cnxHiM0rxE4VN41wsg8P8zWn9hv/buK00RP4WvlOyr/RBDiptyxVbkZQ=="; }
      { path = "node_modules/punycode"; url = "https://registry.npmjs.org/punycode/-/punycode-1.4.1.tgz"; sha512 = "sha512-jmYNElW7yvO7TV33CjSmvSiE2yco3bV2czu/OzDKdMNVZQWfxCblURLhf+47syQRBntjfLdd/H0egrzIG+oaFQ=="; }
      { path = "node_modules/readable-stream"; url = "https://registry.npmjs.org/readable-stream/-/readable-stream-3.6.2.tgz"; sha512 = "sha512-9u/sniCrY3D5WdsERHzHE4G2YCXqoG5FTHUiCC4SIbr6XcLZBY05ya9EKjYek9O5xOAwjGq+1JdGBAS7Q9ScoA=="; }
      { path = "node_modules/redeyed"; url = "https://registry.npmjs.org/redeyed/-/redeyed-2.1.1.tgz"; sha512 = "sha512-FNpGGo1DycYAdnrKFxCMmKYgo/mILAqtRYbkdQD8Ep/Hk2PQ5+aEAEx+IU713RTDmuBaH0c8P5ZozurNu5ObRQ=="; }
      { path = "node_modules/require-directory"; url = "https://registry.npmjs.org/require-directory/-/require-directory-2.1.1.tgz"; sha512 = "sha512-fGxEI7+wsG9xrvdjsrlmL22OMTTiHRwAMroiEeMgq8gzoLC/PQr7RsRDSTLUg/bZAZtF+TVIkHc6/4RIKrui+Q=="; }
      { path = "node_modules/retry-request"; url = "https://registry.npmjs.org/retry-request/-/retry-request-4.2.2.tgz"; sha512 = "sha512-xA93uxUD/rogV7BV59agW/JHPGXeREMWiZc9jhcwY4YdZ7QOtC7qbomYg0n4wyk2lJhggjvKvhNX8wln/Aldhg=="; }
      { path = "node_modules/rfdc"; url = "https://registry.npmjs.org/rfdc/-/rfdc-1.4.1.tgz"; sha512 = "sha512-q1b3N5QkRUWUl7iyylaaj3kOpIT0N2i9MqIEQXP73GVsN9cw3fdx8X63cEmWhJGi2PPCF23Ijp7ktmd39rawIA=="; }
      { path = "node_modules/safe-buffer"; url = "https://registry.npmjs.org/safe-buffer/-/safe-buffer-5.2.1.tgz"; sha512 = "sha512-rp3So07KcdmmKbGvgaNxQSJr7bGVSVk5S9Eq1F+ppbRo70+YeaDxkw5Dd8NPN+GD6bjnYm2VuPuCXmpuYvmCXQ=="; }
      { path = "node_modules/safe-regex-test"; url = "https://registry.npmjs.org/safe-regex-test/-/safe-regex-test-1.1.0.tgz"; sha512 = "sha512-x/+Cz4YrimQxQccJf5mKEbIa1NzeCRNI5Ecl/ekmlYaampdNLPalVyIcCZNNH3MvmqBugV5TMYZXv0ljslUlaw=="; }
      { path = "node_modules/safer-buffer"; url = "https://registry.npmjs.org/safer-buffer/-/safer-buffer-2.1.2.tgz"; sha512 = "sha512-YZo3K82SD7Riyi0E1EQPojLz7kpepnSQI9IyPbHHg1XXXevb5dJI7tpyN2ADxGcQbHG7vcyRHk0cbwqcQriUtg=="; }
      { path = "node_modules/seq-queue"; url = "https://registry.npmjs.org/seq-queue/-/seq-queue-0.0.5.tgz"; sha512 = "sha512-hr3Wtp/GZIc/6DAGPDcV4/9WoZhjrkXsi5B/07QgX8tsdc6ilr7BFM6PM6rbdAX1kFSDYeZGLipIZZKyQP0O5Q=="; }
      { path = "node_modules/source-map-generator"; url = "https://registry.npmjs.org/source-map-generator/-/source-map-generator-0.8.0.tgz"; sha512 = "sha512-psgxdGMwl5MZM9S3FWee4EgsEaIjahYV5AzGnwUvPhWeITz/j6rKpysQHlQ4USdxvINlb8lKfWGIXwfkrgtqkA=="; }
      { path = "node_modules/split2"; url = "https://registry.npmjs.org/split2/-/split2-4.2.0.tgz"; sha512 = "sha512-UcjcJOWknrNkF6PLX83qcHM6KHgVKNkV62Y8a5uYDVv9ydGQVwAHMKqHdJje1VTWpljG0WYpCDhrCdAOYH4TWg=="; }
      { path = "node_modules/sprintf-js"; url = "https://registry.npmjs.org/sprintf-js/-/sprintf-js-1.0.3.tgz"; sha512 = "sha512-D9cPgkvLlV3t3IzL0D0YLvGA9Ahk4PcvVwUbN0dSGr1aP0Nrt4AEnTUbuGvquEC0mA64Gqt1fzirlRs5ibXx8g=="; }
      { path = "node_modules/sql-language-server"; url = "https://registry.npmjs.org/sql-language-server/-/sql-language-server-1.7.1.tgz"; sha512 = "sha512-HiS8siZQJD9EzkMhY7Jnz3XBbu/rZ99VSmCJE0+gF2CHEtlQCeA+X4Dee0BNjpbJ3dVFMAXmEw4tsM5Y6GbU0w=="; }
      { path = "node_modules/sqlint"; url = "https://registry.npmjs.org/sqlint/-/sqlint-1.7.1.tgz"; sha512 = "sha512-13zRFQR+Cf1cJiGLgWzl/X1wKVR2zOAMfTLYYeTsGIb9KPmrPbYGW+vqSvNvt2186LiNHqUuq3mqnScCMaDclA=="; }
      { path = "node_modules/sqlstring"; url = "https://registry.npmjs.org/sqlstring/-/sqlstring-2.3.3.tgz"; sha512 = "sha512-qC9iz2FlN7DQl3+wjwn3802RTyjCx7sDvfQEXchwa6CWOx07/WVfh91gBmQ9fahw8snwGEWU3xGzOt4tFyHLxg=="; }
      { path = "node_modules/ssh2"; url = "https://registry.npmjs.org/ssh2/-/ssh2-0.8.9.tgz"; sha512 = "sha512-GmoNPxWDMkVpMFa9LVVzQZHF6EW3WKmBwL+4/GeILf2hFmix5Isxm7Amamo8o7bHiU0tC+wXsGcUXOxp8ChPaw=="; }
      { path = "node_modules/ssh2-streams"; url = "https://registry.npmjs.org/ssh2-streams/-/ssh2-streams-0.4.10.tgz"; sha512 = "sha512-8pnlMjvnIZJvmTzUIIA5nT4jr2ZWNNVHwyXfMGdRJbug9TpI3kd99ffglgfSWqujVv/0gxwMsDn9j9RVst8yhQ=="; }
      { path = "node_modules/stream-events"; url = "https://registry.npmjs.org/stream-events/-/stream-events-1.0.5.tgz"; sha512 = "sha512-E1GUzBSgvct8Jsb3v2X15pjzN1tYebtbLaMg+eBOUOAxgbLoSbT2NS91ckc5lJD1KfLjId+jXJRgo0qnV5Nerg=="; }
      { path = "node_modules/stream-shift"; url = "https://registry.npmjs.org/stream-shift/-/stream-shift-1.0.3.tgz"; sha512 = "sha512-76ORR0DO1o1hlKwTbi/DM3EXWGf3ZJYO8cXX5RJwnul2DEg2oyoZyjLNoQM8WsvZiFKCRfC1O0J7iCvie3RZmQ=="; }
      { path = "node_modules/streamroller"; url = "https://registry.npmjs.org/streamroller/-/streamroller-3.1.5.tgz"; sha512 = "sha512-KFxaM7XT+irxvdqSP1LGLgNWbYN7ay5owZ3r/8t77p+EtSUAfUgtl7be3xtqtOmGUl9K9YPO2ca8133RlTjvKw=="; }
      { path = "node_modules/streamsearch"; url = "https://registry.npmjs.org/streamsearch/-/streamsearch-0.1.2.tgz"; sha512 = "sha512-jos8u++JKm0ARcSUTAZXOVC0mSox7Bhn6sBgty73P1f3JGf7yG2clTbBNHUdde/kdvP2FESam+vM6l8jBrNxHA=="; }
      { path = "node_modules/string-width"; url = "https://registry.npmjs.org/string-width/-/string-width-4.2.3.tgz"; sha512 = "sha512-wKyQRQpjJ0sIp62ErSZdGsjMJWsap5oRNihHhu6G7JVO/9jIB6UyevL+tXuOqrng8j/cxKTWyWUwvSTriiZz/g=="; }
      { path = "node_modules/string_decoder"; url = "https://registry.npmjs.org/string_decoder/-/string_decoder-1.4.0.tgz"; sha512 = "sha512-r8azg21Y67ckRmeG0hHol5CeDXMs4ZFkFT6eXMO39hX7khvJcopBcYTCeWZ0rQXkMoPh8lVdbjmsOMGL8krxRQ=="; }
      { path = "node_modules/strip-ansi"; url = "https://registry.npmjs.org/strip-ansi/-/strip-ansi-6.0.1.tgz"; sha512 = "sha512-Y38VPSHcqkFrCpFnQ9vuSXmquuv5oXOKpGeT6aGrr3o3Gc9AlVa6JBfUSOCnbxGGZF+/0ooI7KrPuUSztUdU5A=="; }
      { path = "node_modules/stubs"; url = "https://registry.npmjs.org/stubs/-/stubs-3.0.0.tgz"; sha512 = "sha512-PdHt7hHUJKxvTCgbKX9C1V/ftOcjJQgz8BZwNfV5c4B6dcGqlpelTbJ999jBGZ2jYiPAwcX5dP6oBwVlBlUbxw=="; }
      { path = "node_modules/supports-color"; url = "https://registry.npmjs.org/supports-color/-/supports-color-7.2.0.tgz"; sha512 = "sha512-qpCAvRl9stuOHveKsn7HncJRvv501qIacKzQlO/+Lwxc9+0q2wLyv4Dfvt80/DPn2pqOBsJdDiogXGR9+OvwRw=="; }
      { path = "node_modules/teeny-request"; url = "https://registry.npmjs.org/teeny-request/-/teeny-request-7.2.0.tgz"; sha512 = "sha512-SyY0pek1zWsi0LRVAALem+avzMLc33MKW/JLLakdP4s9+D7+jHcy5x6P+h94g2QNZsAqQNfX5lsbd3WSeJXrrw=="; }
      { path = "node_modules/teeny-request/node_modules/@tootallnate/once"; url = "https://registry.npmjs.org/@tootallnate/once/-/once-2.0.1.tgz"; sha512 = "sha512-HqmEUIGRJ5fSXchkVgR5F7qn48bDBzv0kWj/Kfu5e6uci4UlEeng4331LnBkWffb++Ei3FOVLxo8JJWMFBDMeQ=="; }
      { path = "node_modules/teeny-request/node_modules/http-proxy-agent"; url = "https://registry.npmjs.org/http-proxy-agent/-/http-proxy-agent-5.0.0.tgz"; sha512 = "sha512-n2hY8YdoRE1i7r6M0w9DIw5GgZN0G25P8zLCRQ8rjXtTU3vsNFBI/vWK/UIeE6g5MUUz6avwAPXmL6Fy9D/90w=="; }
      { path = "node_modules/tweetnacl"; url = "https://registry.npmjs.org/tweetnacl/-/tweetnacl-0.14.5.tgz"; sha512 = "sha512-KXXFFdAbFXY4geFIwoyNK+f5Z1b7swfXABfL7HXCmoIWMKU3dmS26672A4EeQtDzLKy7SXmfBu51JolvEKwtGA=="; }
      { path = "node_modules/universalify"; url = "https://registry.npmjs.org/universalify/-/universalify-0.1.2.tgz"; sha512 = "sha512-rBJeI5CXAlmy1pV+617WB9J63U6XcazHHF2f2dbJix4XzpUF0RS3Zbj0FGIOCAva5P/d/GBOYaACQ1w+0azUkg=="; }
      { path = "node_modules/uri-js"; url = "https://registry.npmjs.org/uri-js/-/uri-js-4.4.1.tgz"; sha512 = "sha512-7rKUyy33Q1yc98pQ1DAmLtwX109F7TIfWlW1Ydo8Wl1ii1SeHieeh0HHfPeL2fMXK6z0s8ecKs9frCuLJvndBg=="; }
      { path = "node_modules/uri-js/node_modules/punycode"; url = "https://registry.npmjs.org/punycode/-/punycode-2.3.1.tgz"; sha512 = "sha512-vYt7UD1U9Wg6138shLtLOvdAu+8DsC/ilFtEVHcH+wydcSpNE20AfSOduf6MkRFahL5FY7X1oU7nKVZFtfq8Fg=="; }
      { path = "node_modules/util-deprecate"; url = "https://registry.npmjs.org/util-deprecate/-/util-deprecate-1.0.2.tgz"; sha512 = "sha512-EPD5q1uXyFxJpCrLnCc1nHnq3gOa6DZBocAIiI2TaSCA7VCJ1UJDMagCzIkXNsUYfD1daK//LTEQ8xiIbrHtcw=="; }
      { path = "node_modules/uuid"; url = "https://registry.npmjs.org/uuid/-/uuid-8.3.2.tgz"; sha512 = "sha512-+NYs2QeMWy+GWFOEm9xnn6HCDp0l7QBD7ml8zLUmJ+93Q5NF0NocErnwkTkXVFNiX3/fpC6afS8Dhb/gz7R7eg=="; }
      { path = "node_modules/vscode-jsonrpc"; url = "https://registry.npmjs.org/vscode-jsonrpc/-/vscode-jsonrpc-6.0.0.tgz"; sha512 = "sha512-wnJA4BnEjOSyFMvjZdpiOwhSq9uDoK8e/kpRJDTaMYzwlkrhG1fwDIZI94CLsLzlCK5cIbMMtFlJlfR57Lavmg=="; }
      { path = "node_modules/vscode-languageserver"; url = "https://registry.npmjs.org/vscode-languageserver/-/vscode-languageserver-8.0.0-next.8.tgz"; sha512 = "sha512-Gq0uqKbOgw7YNwPxMoNCeh7mHKMhG5j6EuoSh+w5pnKd7Eu9a74cagqf9aZDVFWW6GRpqR/Z+1o6EXqDK+g2Tg=="; }
      { path = "node_modules/vscode-languageserver-protocol"; url = "https://registry.npmjs.org/vscode-languageserver-protocol/-/vscode-languageserver-protocol-3.16.0.tgz"; sha512 = "sha512-sdeUoAawceQdgIfTI+sdcwkiK2KU+2cbEYA0agzM2uqaUy2UpnnGHtWTHVEtS0ES4zHU0eMFRGN+oQgDxlD66A=="; }
      { path = "node_modules/vscode-languageserver-textdocument"; url = "https://registry.npmjs.org/vscode-languageserver-textdocument/-/vscode-languageserver-textdocument-1.0.16.tgz"; sha512 = "sha512-qeNEuOi9a3qkqRf7Gfez2WL2VwlBTLCNekHBGO9kxPVUp9XuY15yfTJ9jwvOwKI0I2MhUUfZq95NSp+LK1CLQg=="; }
      { path = "node_modules/vscode-languageserver-types"; url = "https://registry.npmjs.org/vscode-languageserver-types/-/vscode-languageserver-types-3.16.0.tgz"; sha512 = "sha512-k8luDIWJWyenLc5ToFQQMaSrqCHiLwyKPHKPQZ5zz21vM+vIVUSvsRpcbiECH4WR88K2XZqc4ScRcZ7nk/jbeA=="; }
      { path = "node_modules/vscode-languageserver/node_modules/vscode-jsonrpc"; url = "https://registry.npmjs.org/vscode-jsonrpc/-/vscode-jsonrpc-8.0.0-next.6.tgz"; sha512 = "sha512-6Ld3RYjygn5Ih7CkAtcAwiDQC+rakj2O+PnASfNyYv3sLmm44eJpEKzuPUN30Iy2UB09AZg8T6LBKWTJTEJDVw=="; }
      { path = "node_modules/vscode-languageserver/node_modules/vscode-languageserver-protocol"; url = "https://registry.npmjs.org/vscode-languageserver-protocol/-/vscode-languageserver-protocol-3.17.0-next.14.tgz"; sha512 = "sha512-iangobY8dL6sFZkOx4OhRPJM9gN0I1caUsOVR+MnPozsqQUtwMXmbIcfaIf0Akp0pd3KhJDPf/tdwRX68QGeeA=="; }
      { path = "node_modules/vscode-languageserver/node_modules/vscode-languageserver-types"; url = "https://registry.npmjs.org/vscode-languageserver-types/-/vscode-languageserver-types-3.17.0-next.7.tgz"; sha512 = "sha512-KH4zdG1qBXxoso61ChgpeoZYyHGJo8bV7Jv4I+fwQ1Ryy59JAxoZ9GAbhR5TeeafHctLcg6RFvY3m8Jqfu17cg=="; }
      { path = "node_modules/wrap-ansi"; url = "https://registry.npmjs.org/wrap-ansi/-/wrap-ansi-7.0.0.tgz"; sha512 = "sha512-YVGIj2kamLSTxw6NsZjoBxfSwsn0ycdesmc4p+Q21c5zPuZ1pl+NfxVdxPtdHvmNVOQ6XSYG4AUtyt/Fi7D16Q=="; }
      { path = "node_modules/wrappy"; url = "https://registry.npmjs.org/wrappy/-/wrappy-1.0.2.tgz"; sha512 = "sha512-l4Sp/DRseor9wL6EvV2+TuQn63dMkPjZ/sp9XkghTEbV9KlPS1xUsZ3u7/IQO4wxtcFB4bgpQPRcR3QCvezPcQ=="; }
      { path = "node_modules/xtend"; url = "https://registry.npmjs.org/xtend/-/xtend-4.0.2.tgz"; sha512 = "sha512-LKYU1iAXJXUgAXn9URjiu+MWhyUXHsvfp7mcuYm9dSUKK0/CjtrUwFAxD82/mCWbtLsGjFIad0wIsod4zrTAEQ=="; }
      { path = "node_modules/y18n"; url = "https://registry.npmjs.org/y18n/-/y18n-5.0.8.tgz"; sha512 = "sha512-0pfFzegeDWJHJIAmTLRP2DwHjdF5s7jo9tuztdQxAhINCdvS+3nGINqPd00AphqJR/0LhANUS6/+7SCb98YOfA=="; }
      { path = "node_modules/yallist"; url = "https://registry.npmjs.org/yallist/-/yallist-4.0.0.tgz"; sha512 = "sha512-3wdGidZyq5PB084XLES5TpOSRA3wjXAlIWMhum2kRcv/41Sn2emQ0dycQW4uZXLejwKvg6EsvbdlVL+FYEct7A=="; }
      { path = "node_modules/yargs"; url = "https://registry.npmjs.org/yargs/-/yargs-17.7.3.tgz"; sha512 = "sha512-GZtjxm/J/4TSxuL3FNYjCmLktBTnIw/rVmKSIyKeYAZpmJB2ig9VauCC5xsa82GNKVKDAqpOn3KVzNt0zmrU0g=="; }
      { path = "node_modules/yargs-parser"; url = "https://registry.npmjs.org/yargs-parser/-/yargs-parser-21.1.1.tgz"; sha512 = "sha512-tVpsJW7DdjecAiFpbIB1e3qxIQsE6NoPc5/eTdrbbIC4h0LVsWhnoa3g+m2HclBIujHzsxZ4VJVA+GUuc2/LBw=="; }
      ]}
      # Files the server never loads, removed because the publish gate (B18) rejects the private keys among them: ssh2's and
      # ssh2-streams' test/ (their fixtures are real RSA, DSA, EC, ed25519 and PuTTY keys), node-forge's dist/ (browser
      # bundles; node loads lib/), and the package's VS Code extension bundle with the stub that requires it.
      n="$out/lib/sql-language-server/node_modules"
      for d in ssh2/test ssh2-streams/test node-forge/dist; do [ -d "$n/$d" ] || { echo "FATAL: no $n/$d" >&2; exit 1; }; done
      chmod -R u+w "$n/ssh2" "$n/ssh2-streams" "$n/node-forge" "${m}/dist"
      rm -r "$n/ssh2/test" "$n/ssh2-streams/test" "$n/node-forge/dist"
      rm "${m}"/dist/vscodeExtensionServer.js "${m}"/dist/bin/vscodeExtensionServer.*
      # bin/sql-language-server runs the server's own npm_bin/cli.js on the store node (nixpkgs' makeWrapper --add-flags)
      printf '#!/bin/sh\nexec %s %s "$@"\n' "${nodejs}/bin/node" "${m}/npm_bin/cli.js" > "$out/bin/sql-language-server"
      chmod 755 "$out/bin/sql-language-server"
      ${chk ''"$out/bin/sql-language-server" --version'' "^1\\.7\\.1$"}
      # an LSP initialize request over stdio gets a result with capabilities; the server is then killed
      b='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
      { printf 'Content-Length: %d\r\n\r\n%s' "''${#b}" "$b"; sleep 8; } \
        | "$out/bin/sql-language-server" up --method stdio > "$W/lsp.out" 2> "$W/lsp.err" &
      lp=$!; sleep 10; kill $lp 2> /dev/null || :; wait $lp 2> /dev/null || :
      ${chk ''cat "$W/lsp.out"'' "\"capabilities\""}
    '' ];
  };
}
