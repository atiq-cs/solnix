# modules/config/crossbow.nix -- declarative Crossbow (illumos network virtualization): etherstubs, VNICs and flows,
# applied by dladm/flowadm from SMF at boot and on every switch. NixOS parallels: networking.macvlans / networking.bridges
# (links made by a oneshot unit, network-addresses-*.service), and tc/QoS, which NixOS has no option for.
#   networking.etherstubs = [ "zstub0" ];                                    dladm create-etherstub
#   networking.vnics.zvnic0 = { link = "zstub0"; maxbw = "100M"; };         dladm create-vnic -l zstub0 -p maxbw=100M
#   networking.flows.web0 = { link = "ena0"; match = { transport = "tcp"; local_port = 80; }; maxbw = "50M"; priority = "high"; };
# Everything is TEMPORARY (-t): the boot-time service re-creates it, so the generation's config is the only source of
# truth (as NixOS re-creates its links on boot) and a removed declaration cannot linger in /etc/dladm. The service
# reconciles: it creates what is declared, changes what differs (maxbw, priority), and deletes links and flows it made
# that the generation no longer declares (/etc/svc/volatile/solnix-crossbow.state, the names it made this boot).
# It never touches a link it did not make. A zone's VNIC (solnix.zones.<n>.vnic) is declared here too (zones.nix).
{ config, lib, pkgs, ... }:

let
  cfg = config.networking;
  t = lib.types;
  # libdladm dladm_valid_linkname: < 32 chars, [A-Za-z0-9_.], no leading digit, ends in a number with no leading zero
  nameRe = "[A-Za-z_.]([A-Za-z0-9_.]{0,24}[A-Za-z_.])?(0|[1-9][0-9]{0,3})";
  linkName = t.strMatching nameRe;
  bw = t.nullOr (t.strMatching "[0-9]+(\\.[0-9]+)?[KMG]?");
  q = lib.escapeShellArg;
  vnicOpts = { name, ... }: {
    options = {
      link = lib.mkOption { type = t.str; example = "ena0"; description = "The link the VNIC sits on: a physical NIC or an etherstub."; };
      macAddress = lib.mkOption { type = t.nullOr (t.strMatching "([0-9a-fA-F]{1,2}:){5}[0-9a-fA-F]{1,2}"); default = null;
        description = "A fixed MAC address; null: dladm's random factory-style one (-m random)."; };
      vlan = lib.mkOption { type = t.nullOr (t.ints.between 1 4094); default = null; description = "A VLAN id (-v)."; };
      maxbw = lib.mkOption { type = bw; default = null; example = "100M"; description = "Bandwidth cap (linkprop maxbw), bits/s with K/M/G."; };
      priority = lib.mkOption { type = t.nullOr (t.enum [ "low" "medium" "high" ]); default = null; description = "Link priority (linkprop priority)."; };
    };
  };
  flowOpts = { name, ... }: {
    options = {
      link = lib.mkOption { type = t.str; description = "The link the flow is on."; };
      match = lib.mkOption {
        type = t.attrsOf (t.oneOf [ t.str t.int ]);
        example = { transport = "tcp"; local_port = 443; };
        description = "flowadm attributes (-a): local_ip, remote_ip, transport, local_port, remote_port, dsfield.";
      };
      maxbw = lib.mkOption { type = bw; default = null; description = "Flow bandwidth cap (flowprop maxbw)."; };
      priority = lib.mkOption { type = t.nullOr (t.enum [ "low" "medium" "high" ]); default = null; description = "Flow priority (flowprop priority)."; };
    };
  };
  props = v: lib.concatStringsSep "," (lib.optional (v.maxbw != null) "maxbw=${v.maxbw}" ++ lib.optional (v.priority != null) "priority=${v.priority}");
  # one line per object, read by crossbow.sh:  stub <name> | vnic <name> <link> <mac|-> <vlan|-> <props|-> | flow <name> <link> <attrs> <props|->
  specText = lib.concatStrings (
    map (s: "stub ${s}\n") cfg.etherstubs
    ++ lib.mapAttrsToList (n: v: "vnic ${n} ${v.link} ${if v.macAddress == null then "-" else v.macAddress} ${if v.vlan == null then "-" else toString v.vlan} ${let p = props v; in if p == "" then "-" else p}\n") cfg.vnics
    ++ lib.mapAttrsToList (n: f: "flow ${n} ${f.link} ${lib.concatStringsSep "," (lib.mapAttrsToList (k: x: "${k}=${toString x}") f.match)} ${let p = props f; in if p == "" then "-" else p}\n") cfg.flows);
  spec = pkgs.writeText "solnix-crossbow.spec" specText;
  on = cfg.etherstubs != [ ] || cfg.vnics != { } || cfg.flows != { };
in
{
  options.networking = {
    etherstubs = lib.mkOption { type = t.listOf linkName; default = [ ]; example = [ "zstub0" ];
      description = "Etherstubs: virtual switches with no physical port (dladm create-etherstub), for VNICs that talk only to each other and the host."; };
    vnics = lib.mkOption { type = t.attrsOf (t.submodule vnicOpts); default = { };
      description = "VNICs (dladm create-vnic), by name. A name must end in a number (libdladm)."; };
    flows = lib.mkOption { type = t.attrsOf (t.submodule flowOpts); default = { };
      description = "Crossbow flows (flowadm add-flow): bandwidth and priority per traffic class on a link."; };
  };

  options.system.build.crossbowSpec = lib.mkOption { type = t.str; internal = true; readOnly = true; default = specText;
    description = "The rendered spec crossbow.sh applies (one line per etherstub, VNIC and flow)."; };

  config = lib.mkIf on {
    assertions =
      lib.mapAttrsToList (n: _: { assertion = builtins.match nameRe n != null;
        message = "networking.vnics.${n}: a link name is [A-Za-z0-9_.], at most 31 chars, and ends in a number with no leading zero (dladm)."; }) cfg.vnics
      ++ lib.mapAttrsToList (n: f: { assertion = builtins.match "[a-zA-Z][a-zA-Z0-9_]{0,30}" n != null && f.match != { };
        message = "networking.flows.${n}: a flow name is [a-zA-Z][a-zA-Z0-9_]* (< 32 chars) and needs at least one match attribute."; }) cfg.flows
      ++ map (s: { assertion = !(cfg.vnics ? ${s}); message = "networking.etherstubs: ${s} is also a VNIC."; }) cfg.etherstubs;
    smf.services.solnix-crossbow = {
      enable = true;
      category = "site";
      description = "solnix declarative Crossbow links: etherstubs, VNICs and flows (networking.{etherstubs,vnics,flows})";
      model = "transient";
      # the physical links must exist (devfsadm, datalink management). Ordering before the addresses is on the consumer
      # side: solnix-net (networking.nix) and solnix-zones (zones.nix) depend on this service. Not an SMF <dependent>:
      # smf-declared's `svccfg revert last-import` on a cloned BE turns a <dependent> into a dependency of the service
      # on itself, a cycle (zones1-b1, 2026-11-16: site/solnix-crossbow in maintenance, "completes a dependency cycle").
      requires = [ "svc:/milestone/devices:default" "svc:/network/datalink-management:default" ];
      start = { exec = "/usr/bin/ksh93 ${./crossbow.sh} ${spec} start"; timeoutSeconds = 300; };
      # a switch's import of the changed manifest runs refresh, not start (zones.nix): refresh applies the new spec
      refresh = { exec = "/usr/bin/ksh93 ${./crossbow.sh} ${spec} start"; timeoutSeconds = 300; };
      stop.exec = ":true";
    };
  };
}
