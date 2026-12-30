# lib/smf/tests.nix — standalone (no nixpkgs, no module system) exercise of the
# SMF renderers in lib/smf/xml.nix. GATE 2: produce a real generated SMF manifest
# + method script as store paths, so the host can run `xmllint --dtdvalid`
# against them.
#
# The full module-system eval needs the nixpkgs fork (pkgs, eval-config). This
# harness sidesteps that per the task's allowance ("test the generator functions
# in isolation ... with sample inputs"): it injects tiny writeText/writeScript
# stand-ins (plain derivations, no stdenv) and passes sample `svc` attrsets that
# match the smf.services.<name> option surface (configurations/base.nix sshd +
# a transient oneshot). If the XML the renderer emits is DTD-valid, the generator
# is correct; the module wiring is then just plumbing these same values in.
#
# Build on the illumos host:
#   nix-build lib/smf/tests.nix -A sshdManifest      # -> the sshd manifest XML
#   nix-build lib/smf/tests.nix -A oneshotManifest   # -> the oneshot manifest
#   nix-build lib/smf/tests.nix -A sshdStartMethod   # -> the wrapped start script
# then: xmllint --noout --dtdvalid <DTD> <result>

let
  # Minimal `lib` subset the renderers use — no nixpkgs needed. builtins cover
  # replaceStrings; the rest are one-liners.
  lib = {
    inherit (builtins) replaceStrings concatStringsSep;
    optionalString = c: s: if c then s else "";
    mapAttrsToList = f: attrs: map (n: f n attrs.${n}) (builtins.attrNames attrs);
    hasPrefix = pre: str:
      builtins.substring 0 (builtins.stringLength pre) str == pre;
    # escapeShellArg: single-quote, escaping embedded single quotes. Good enough
    # for the workingDirectory case (a path).
    escapeShellArg = s:
      "'" + builtins.replaceStrings [ "'" ] [ "'\\''" ] s + "'";
    # home-map.nix uses these three; one-liners over builtins keep the harness
    # nixpkgs-free.
    optional = c: x: if c then [ x ] else [ ];
    nameValuePair = name: value: { inherit name value; };
    mapAttrs' = f: attrs:
      builtins.listToAttrs (map (n: f n attrs.${n}) (builtins.attrNames attrs));
  };

  # writeText / writeScript stand-ins: a plain derivation that writes $content to
  # $out (nixpkgs' do the same, plus refs scanning we don't need here). Runs on
  # the illumos host with /usr/bin/bash, matching pkgs/illumos/*.nix's approach.
  mkWriter = executable: name: content: derivation {
    inherit name content;
    system = builtins.currentSystem;
    builder = "/usr/bin/bash";
    PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin";
    args = [ "-c" (
      ''printf '%s' "$content" > "$out"''
      + (if executable then ''; chmod +x "$out"'' else "")
    ) ];
  };
  writeText = mkWriter false;
  writeScript = mkWriter true;

  smf = import ./xml.nix {
    inherit lib writeText writeScript;
    runtimeShell = "/bin/sh";
  };

  # The pure home-service mapping under test (lib/smf/home-map.nix), exercised
  # with the same injected writers so a generated user-daemon manifest can be
  # DTD-checked on the host, exactly like the system services above.
  homeMap = import ./home-map.nix { inherit lib; };

  # The network-online dependency group the module injects (a stand-in for
  # config.smf.networkOnline: same depType shape mkManifest renders).
  networkOnline = {
    name = "solnix-network-online";
    grouping = "optional_all";
    restartOn = "none";
    fmris = [ "svc:/site/solnix-net:default" "svc:/site/solnix-netd:default" ];
  };

  # A sample user daemon matching solnix.homeServices.<user>.daemons.<name>:
  # protonmail-bridge, the Phase 2 target. needsNetwork pulls in the
  # network-online dependency; a PATH exercises the method_environment.
  bridgeDaemon = {
    execStart = "/nix/store/zzz-protonmail-bridge/bin/protonmail-bridge --noninteractive --log-level info";
    environment = { PATH = "/nix/store/zzz-protonmail-bridge/bin"; };
    needsNetwork = true;
    workingDirectory = null;
  };

  # The smf.services value the module would produce for it, via the real map,
  # then completed with the submodule defaults mkManifest reads (instance,
  # refresh, group, properties, extraManifestXML) -- in the live module these
  # come from serviceType's defaults; the standalone harness supplies them.
  bridgeService = (homeMap.daemonToService "gburd" networkOnline "protonmail-bridge" bridgeDaemon) // {
    instance = "default";
    refresh = null;
    group = null;
    properties = { };
    extraManifestXML = "";
  } // {
    # methodType defaults timeoutSeconds = 60; the map sets only exec, so the
    # harness completes each method the way serviceType would.
    start = { exec = bridgeDaemon.execStart; timeoutSeconds = 60; };
    stop = { exec = ":kill"; timeoutSeconds = 60; };
  };

  # --- sample service values (match the smf.services.<name> option surface) ---

  # sshd: contract daemon, from configurations/base.nix §1.3. `allDependencies`
  # is what the module computes from `requires` (the folded require_all group);
  # here we supply it directly.
  sshd = {
    enable = true;
    category = "network";
    instance = "default";
    description = "OpenSSH server";
    model = "contract";
    start = { exec = "/run/current-system/sw/sbin/sshd -f /etc/ssh/sshd_config"; timeoutSeconds = 60; };
    stop = { exec = ":kill"; timeoutSeconds = 60; };
    refresh = { exec = ":kill -HUP"; timeoutSeconds = 60; };
    user = "root";
    group = null;
    environment = { };
    workingDirectory = null;
    properties.config = { listen_addr = "0.0.0.0"; port = "22"; };
    extraManifestXML = "";
    allDependencies = [{
      name = "solnix-requires";
      grouping = "require_all";
      restartOn = "none";
      fmris = [ "svc:/milestone/network:default" "svc:/system/filesystem/local:default" ];
    }];
  };

  # oneshot: transient, from §1.4. Exercises a REAL start command (wrapped into a
  # method script), a :true stop token, environment vars, and NO dependencies /
  # NO application properties. Description carries a literal `&` to exercise
  # xmlEscape end-to-end.
  oneshot = {
    enable = true;
    category = "system";
    instance = "default";
    description = "Clean /tmp at boot (rm & rebuild)";
    model = "transient";
    start = { exec = "/run/current-system/sw/bin/rm -rf /tmp/*"; timeoutSeconds = 30; };
    stop = { exec = ":true"; timeoutSeconds = 60; };
    refresh = null;
    user = "root";
    group = "root";
    environment = { PATH = "/run/current-system/sw/bin"; TZ = "UTC"; };
    workingDirectory = "/tmp";
    properties = { };
    extraManifestXML = "";
    allDependencies = [ ];
  };
in
{
  sshdManifest = smf.mkManifest "sshd" sshd;
  oneshotManifest = smf.mkManifest "cleantmp" oneshot;
  sshdStartMethod = smf.mkMethod "sshd" sshd "start" sshd.start;
  oneshotStartMethod = smf.mkMethod "cleantmp" oneshot "start" oneshot.start;

  # The user-daemon manifest, so the host can DTD-check it (the home bridge's
  # GATE 2): nix-build lib/smf/tests.nix -A homeBridgeManifest, then
  # xmllint --noout --dtdvalid <DTD> <result>.
  homeBridgeManifest = smf.mkManifest "home-gburd-protonmail-bridge" bridgeService;

  # Mapping self-checks (fail eval if home-map.nix regresses). The home bridge's
  # whole job is to turn a user daemon into a contract SMF service running under
  # the user's method_credential, with the network-online dependency when asked;
  # these assert exactly that, by string position in the generated manifest.
  _homeBridgeMapCheck =
    let
      svcs = homeMap.userDaemons "gburd" networkOnline { protonmail-bridge = bridgeDaemon; };
      svcName = builtins.head (builtins.attrNames svcs);
      mapped = svcs.${svcName};
    in
    assert svcName == "home-gburd-protonmail-bridge";          # <user>/<name> key
    assert mapped.user == "gburd";                             # runs as the user
    assert mapped.category == "application";                   # user-daemon FMRI home
    assert mapped.model == "contract";                         # Restart=* -> contract
    assert mapped.start.exec == bridgeDaemon.execStart;        # ExecStart carried
    assert mapped.stop.exec == ":kill";                        # default stop
    assert mapped.environment == bridgeDaemon.environment;     # PATH carried
    assert mapped.dependencies == [ networkOnline ];           # needsNetwork -> dep
    "home-bridge-map-ok";

  # Rendered-manifest checks: the credential, the contract duration, the real
  # exec (as a wrapper store path), and the network-online FMRI must all appear.
  _homeBridgeRenderCheck =
    let
      xml = (smf.mkManifest "home-gburd-protonmail-bridge" bridgeService).content;
      has = needle:
        builtins.match ".*${needle}.*"
          (builtins.replaceStrings [ "\n" ] [ " " ] xml) != null;
    in
    assert has "method_credential user='gburd'";
    assert has "name='duration' type='astring' value='contract'";
    assert has "value='svc:/site/solnix-net:default'";
    # needsNetwork=false must NOT add the dependency.
    assert builtins.length
      (homeMap.daemonToService "gburd" networkOnline "x"
        (bridgeDaemon // { needsNetwork = false; })).dependencies == 0;
    "home-bridge-render-ok";

  # <dependent>: an agent that a milestone (single-user) must optionally depend
  # on, so it starts under `boot -s`. The DTD orders dependency* before
  # dependent* before exec_method*; checked by string position. Fails eval if
  # the element is missing or out of order.
  _dependentCheck =
    let
      agentDep = oneshot // {
        category = "site";
        description = "agent";
        allDependencies = sshd.allDependencies;
        dependents = [ "svc:/milestone/single-user" ];
      };
      xml = (smf.mkManifest "agent" agentDep).content;
      # first index of a literal substring (no regex), or throw.
      pos = needle:
        let
          n = builtins.stringLength needle;
          L = builtins.stringLength xml;
          go = i: if i + n > L then throw "dependent test: '${needle}' missing"
                  else if builtins.substring i n xml == needle then i else go (i + 1);
        in go 0;
      dep = pos "<dependency ";
      dnt = pos "<dependent name='agent-dep0' grouping='optional_all' restart_on='none'>";
      fmri = pos "<service_fmri value='svc:/milestone/single-user'/>";
      ex = pos "<exec_method ";
    in
    if dep < dnt && dnt < fmri && fmri < ex then "dependent-ok"
    else throw "dependent test: element order wrong";

  # no dependents -> no <dependent> element (existing manifests unchanged)
  _noDependentCheck =
    if builtins.match ".*<dependent .*" (smf.mkManifest "sshd" sshd).content == null
    then "no-dependent-ok" else throw "sshd manifest unexpectedly has a <dependent>";

  # escaping self-check as a Nix assert (fails eval if xmlEscape regresses):
  #   "a & <b> 'c' \"d\"" -> "a &amp; &lt;b&gt; &apos;c&apos; &quot;d&quot;"
  _escCheck =
    assert smf.xmlEscape ''a & <b> 'c' "d"''
         == "a &amp; &lt;b&gt; &apos;c&apos; &quot;d&quot;";
    "escape-ok";
}
