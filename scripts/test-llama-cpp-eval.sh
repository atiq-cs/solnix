#!/usr/bin/env bash
# test-llama-cpp-eval.sh -- services.llama-cpp (modules/config/llama-cpp.nix) at EVAL time (no illumos needed; run on
# floki):
#  - off by default; on: llama-server as a contract daemon of the llama-cpp user, on 127.0.0.1:8080, --offline, the
#    model from settings, after the directories one-shot;
#  - settings render as NixOS's (one letter -x, longer --name, true a bare flag); vulkanDrivers sets VK_DRIVER_FILES;
#  - NEG: no model fails the assertion; openFirewall opens the port, and only then.
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; bad=0
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1; }
want() { # want <name> <expect-regex> <expr> <module>
  out=$(ev "$3" "$4" | tail -1)
  if echo "$out" | grep -qE -- "$2"; then echo "ok: $1"; else echo "FAIL: $1: got: $out"; bad=1; fi; }
svcs='builtins.filter (n: builtins.match "llama.*" n != null) (builtins.attrNames c.smf.services)'
d='c.smf.services.llama-cpp'; chk='c.system.assertionsChecked'
M='model = "/var/lib/llama-cpp/models/m.gguf"'
on="services.llama-cpp = { enable = true; settings.$M; }"
want "default: no llama-cpp services" '^\[\]$' "$svcs" '{ }'
want "enabled: the server and its directories one-shot" '^\["llama-cpp","llama-cpp-dirs"\]$' "$svcs" "{ $on; }"
want "start: llama-server on 127.0.0.1:8080, offline, the model, backgrounded" \
  '/bin/llama-server --host 127.0.0.1 --model /var/lib/llama-cpp/models/m.gguf --offline --port 8080 &"$' "$d.start.exec" "{ $on; }"
want "runs as llama-cpp, contract, after the network and the directories" \
  '^"llama-cpp llama-cpp contract svc:/milestone/network:default svc:/site/llama-cpp-dirs:default"$' \
  "$d.user + \" \" + $d.group + \" \" + $d.model + \" \" + builtins.concatStringsSep \" \" $d.requires" "{ $on; }"
want "user llama-cpp uid 30083, no login shell" '^"30083 /usr/bin/false"$' \
  'toString c.users.users.llama-cpp.uid + " " + c.users.users.llama-cpp.shell' "{ $on; }"
want "environment: HOME and LLAMA_CACHE, no VK_DRIVER_FILES by default" \
  '^\{"HOME":"/var/lib/llama-cpp","LLAMA_CACHE":"/var/cache/llama-cpp"\}$' "$d.environment" "{ $on; }"
want "settings: one letter -x, longer --name, true a bare flag, a number" \
  '/bin/llama-server --no-mmap -c 4096 --flash-attn on --host 127.0.0.1 --model /var/lib/llama-cpp/models/m.gguf --n-gpu-layers 99 --offline --port 8080 &"$' \
  "$d.start.exec" "{ services.llama-cpp = { enable = true; settings = { $M; n-gpu-layers = 99; c = 4096; flash-attn = \"on\"; \"--no-mmap\" = true; }; }; }"
want "vulkanDrivers: VK_DRIVER_FILES joined with :" '"VK_DRIVER_FILES":"/a/icd.json:/b/icd.json"' "$d.environment" \
  "{ $on; services.llama-cpp.vulkanDrivers = [ \"/a/icd.json\" \"/b/icd.json\" ]; }"
want "environment option merges" '"GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM":"1"' "$d.environment" \
  "{ $on; services.llama-cpp.environment.GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM = \"1\"; }"
want "assertions pass with a model" '^true$' "$chk" "{ $on; }"
want "assertions pass with models-dir" '^true$' "$chk" "{ services.llama-cpp = { enable = true; settings.models-dir = \"/m\"; }; }"
want "NEG no model rejected" 'name a model file' "$chk" '{ services.llama-cpp.enable = true; }'
want "openFirewall off (default): port 8080 not opened" '^false$' 'builtins.elem 8080 c.solnix.firewall.allowedTCPPorts' "{ $on; }"
want "openFirewall: settings.port opened" '^true$' 'builtins.elem 9090 c.solnix.firewall.allowedTCPPorts' \
  "{ services.llama-cpp = { enable = true; openFirewall = true; settings = { $M; port = 9090; }; }; }"
[ $bad = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"
exit $bad
