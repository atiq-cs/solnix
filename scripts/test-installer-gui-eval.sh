#!/usr/bin/env bash
# test-installer-gui-eval.sh -- solnix.installer.gui at EVAL time (run on floki or werk): the RBAC grant names exactly
# solnix-install's store path and reboot(8), nothing else; the daemon runs as its own user; the bus policy lets only the
# listed users call it; and fromMediaStore keeps the package out of the system closure with the daemon disabled.
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; bad=0
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1 | tail -1; }
chk() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got $2"; bad=1; fi; }
ON='{ solnix.installer.gui.enable = true; }'
LIVE='{ solnix.installer.gui = { enable = true; fromMediaStore = true; }; }'
grant='builtins.filter (l: builtins.substring 0 16 l == "solnix Installer") c.solnix.execAttr'
got=$(ev "map (l: builtins.elemAt (builtins.split \":\" l) 10) ($grant)" "$ON")
chk "the grant names solnix-install and reboot only" "$got" '["/nix/store/'"$(ev 'builtins.substring 11 32 "${c.system.build.solnixInstall}"' "$ON" | tr -d '"')"'-solnix-install","'"$(ev '"${(f.lib.mkPkgs { }).solnix.world}"' "$ON" | tr -d '"')"'/usr/sbin/reboot"]'
chk "the grant is uid=0;gid=0" "$(ev "map (l: builtins.elemAt (builtins.split \":\" l) 12) ($grant)" "$ON")" '["uid=0;gid=0","uid=0;gid=0"]'
chk "the daemon runs as cosmonaut" "$(ev '[ c.smf.services.cosmonaut-installer.user c.smf.services.cosmonaut-installer.enable ]' "$ON")" '["cosmonaut",true]'
chk "only cosmonaut holds the profile" "$(ev 'builtins.attrNames (builtins.removeAttrs c.users.users (builtins.filter (n: !(builtins.elem "solnix Installer" c.users.users.${n}.profiles)) (builtins.attrNames c.users.users)))' "$ON")" '["cosmonaut"]'
pol=$(ev '(builtins.head (builtins.filter (p: p.name == "cosmonaut-installer-dbus-policy") c.services.dbus.packages)).text' "$ON")
case "$pol" in *'policy user=\"cosmonaut\"'*'allow own='*'policy user=\"root\"'*'allow send_destination='*) echo "ok: bus policy: cosmonaut owns, root sends";; *) echo "FAIL: bus policy: $pol"; bad=1;; esac
case "$pol" in *context=*) echo "FAIL: bus policy has a default context (anyone could call)"; bad=1;; *) echo "ok: no default-context allow";; esac
chk "live: package not in systemPackages" "$(ev 'builtins.any (p: (p.pname or "") == "cosmonaut-installer") c.environment.systemPackages' "$LIVE")" false
chk "live: daemon disabled at boot" "$(ev 'c.smf.services.cosmonaut-installer.enable' "$LIVE")" false
# The disabled daemon still needs its manifest, or solnix-gui-start's svcadm enable finds no instance. The
# manifests directory is the first input of the DTD-checked copy; its build script names every manifest.
chk_drv=$(ev 'c.system.build.smfManifests.drvPath' "$LIVE" | tr -d '"')
drv=$(nix-store -q --references "$chk_drv" | grep -- '-solnix-smf-manifests\.drv$')
chk "live: the disabled daemon still gets a manifest" "$(grep -c 'cosmonaut-installer\.xml' "$drv" 2>/dev/null)" 1
# svc.startd chdirs to the method user's home before it runs the start method (exit 96 without it).
chk "the daemon's home is created before it starts" "$(ev '[ c.users.users.cosmonaut.createHome (builtins.elem "svc:/site/solnix-create-homes:default" c.smf.services.cosmonaut-installer.requires) ]' "$LIVE")" '[true,true]'
chk "a core in the install does not restart the daemon" "$(ev 'c.smf.services.cosmonaut-installer.ignoreError' "$LIVE")" '["core","signal"]'
chk "off by default" "$(ev 'builtins.hasAttr "cosmonaut-installer" c.smf.services && c.smf.services.cosmonaut-installer.enable' '{ }')" false
# The media images themselves (flake.nix solnixConfigurations).
cf() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\"; c = f.solnixConfigurations; in $1" 2>&1 | tail -1; }
chk "media store carries the installed system's profile and kernel" "$(cf 'let d = map toString c.installer-gui.config.system.extraDependencies;
  b = c.base.config.system; in map (p: builtins.elem (toString p) d) [ b.path b.build.kernelTree b.build.driversDb ]')" '[true,true,true]'
# base's toplevel reaches the channel copy (/etc), which the media must not carry (installer.nix nix.channel.enable)
chk "but not its toplevel" "$(cf 'builtins.elem (toString c.base.config.system.build.toplevel) (map toString c.installer-gui.config.system.extraDependencies)')" false
chk "the ramdisk does not" "$(cf 'c.installer-live-gui.config.system.extraDependencies')" '[]'
# the toplevel's own derivation names them, so they are in the closure nix copy puts on the media
chk "the media toplevel references them" "$(cf 'builtins.elem (toString c.base.config.system.path) (map toString c.installer-gui.config.system.build.toplevel.extraDependencies)')" true
chk "fonts: media has fontconfig, ramdisk not, same conf tree" "$(cf 'let g = c.installer-gui.config; l = c.installer-live-gui.config; in
  [ g.fonts.fontconfig.enable l.fonts.fontconfig.enable ("${g.system.build.fontconfigConf}" == "${l.system.build.fontconfigConf}") ]')" '[true,false,true]'
chk "fonts: the faces libcosmic names" "$(cf 'map (p: p.name) c.installer-gui.config.fonts.packages')" '["open-sans-1.11","noto-sans-2.015","noto-sans-mono-2.014","fira-4.301"]'
chk "i915 is bound at boot on the ramdisk, and its service starts the session" "$(cf 'let g = c.installer-live-gui.config; in
  [ g.hardware.graphics.i915.attachAtBoot g.smf.services.solnix-gui.enable ]')" '[true,true]'
chk "the text editions bind no GPU" "$(cf 'map (n: c.${n}.config.hardware.graphics.i915.attachAtBoot) [ "installer" "installer-live" ]')" '[false,false]'
# the engine turns COSMIC on where the live desktop ran; the media must then carry all of that system but its small
# per-host pieces, or the install compiles the rest. A package only a service runs is in no profile (solnix-timedate).
tgt='(f.lib.solnixSystem { system = "x86_64-solaris"; pkgs = f.lib.mkPkgs { }; modules = [ (f + "/configurations/base.nix")
  ({ pkgs, ... }: { hardware.graphics.i915.attachAtBoot = true; services.desktopManager.cosmic.enable = true;
    environment.systemPackages = [ pkgs.solnix.cosmic-initial-setup ]; }) ]; }).config.system.build.toplevel.drvPath'
drvs() { nix-store -qR "$1" 2>/dev/null | grep '\.drv$' | sort; }
missing=$(comm -23 <(drvs "$(cf "$tgt" | tr -d '"')") <(drvs "$(cf 'c.installer-gui.config.system.build.toplevel.drvPath' | tr -d '"')") \
  | sed 's/.*store.\{34\}//' | grep -vE '^(smf-)?solnix-(system|smf|site|etc|create-homes|channel|activate)' | tr '\n' ' ')
chk "media store lacks no package of the installed desktop" "$missing" ""
# the copy is a plain source path, not a derivation, so look at every path the media's derivation reaches
chk "and carries no source copy" "$(nix-store -qR "$(cf 'c.installer-gui.config.system.build.toplevel.drvPath' | tr -d '"')" | grep -c -- '-solnix-channel')" 0
# the boot medium's unsigned store is trusted in solnix-install's substituter URL only, never in a configuration
chk "installed system and media trust only the two caches, signed" "$(cf 'map (n: let s = c.${n}.config.nix.settings; in
  [ s.require-sigs s.substituters (map (k: builtins.head (builtins.split ":" k)) s.trusted-public-keys) ]) [ "base" "installer-live-gui" ]')" \
  '[[true,["https://cache.solnix.io","https://cache.nixos.org"],["cache.solnix.io-1","cache.nixos.org-1"]],[true,["https://cache.solnix.io","https://cache.nixos.org"],["cache.solnix.io-1","cache.nixos.org-1"]]]'
[ $bad = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"; exit $bad
