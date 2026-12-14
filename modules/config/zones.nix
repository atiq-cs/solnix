# modules/config/zones.nix -- solnix.zones.<name>: declarative zones, the NixOS `containers.<name>` analog.
#   solnix.zones.web = { autoStart = true; address = "10.231.0.2/24"; cpuCap = 200; memCap = "4g"; };
#   zlogin web            # a shell in the zone (root; the zone's own /etc/passwd)
# NixOS parallels and departures:
#  - STORE: as NixOS containers (the host's /nix/store bind-mounted read-only, no daemon inside), the zone sees the GZ's
#    /nix/store through lofs ro, and its /usr /lib /sbin are the GZ's link farms (copied links, as install-be lays a BE),
#    so a zone costs no copy and runs exactly the generation's userland. NOT shared: the daemon socket. NixOS containers
#    reach the host daemon only with privateNetwork off or by bind-mounting it, and on illumos sandbox = false runs
#    build code IN THE DAEMON'S ZONE (builder-zone.nix's header), so a zone that could ask the GZ daemon for a build
#    could run code in the GZ. A zone that must build gets its own store and daemon: that is the builder zone.
#  - CONFIG: NixOS containers carry a whole NixOS config (`config = { ... }`); solnix zones are the GZ's userland plus a
#    small zone init (zone-init.sh's model: no SMF in the zone yet, the init starts its services itself). `services`
#    lists commands the zone init runs and restarts, like a container's systemd units. A full per-zone solnix config
#    (its own toplevel, SMF from nonglobal.db) is the follow-up, the way the builder zone left full SMF for later.
#  - NETWORK: privateNetwork = true is the only mode (an exclusive-IP zone on its own VNIC). The VNIC sits on an
#    etherstub with the GZ as its gateway and NAT (networking.nat: EC2 and most clouds drop frames from MACs they did
#    not assign, so a VNIC on the physical NIC reaches nothing there), or on a physical link (`link`) on a LAN that
#    takes extra MACs. allowed-address clamps the zone to its declared address (anti-spoof).
#  - LIFECYCLE: the reconciler SMF service site/solnix-zones (re)configures each declared zone, re-installs it when its
#    install spec changes (a new generation), boots autoStart zones, and halts, uninstalls and deletes zones it made
#    that the generation no longer declares (NixOS: a removed container is stopped and its unit goes). A zone's root
#    is rebuilt on every install, so state that must survive lives in bindMounts. Zones not made here (no solnix-zone
#    attr) are never touched.
#  - NVIDIA: nvidia.enable gives an lx zone NVIDIA's own Linux userspace (CUDA, NVML, the Vulkan ICD) over the host's
#    nvidia-oss RM, the NixOS hardware.nvidia-container-toolkit analog (its CDI spec grants a container the same
#    /dev/nvidia* nodes and mounts the host driver's userspace into it; hardware.nvidia's package is unfree and
#    evaluation fails without nixpkgs.config.allowUnfree, check-meta.nix).  Here the userspace is
#    pkgs.solnix.nvidiaLinuxUserspace: unfree, built on this machine from NVIDIA's .run, never served by the cache.
#    The install hook links its files into the zone root (the zone sees the GZ's store read-only); the nodes come
#    from allowedDevices.  Needs the lx brand's NVIDIA patch (0041) in the kernel.
# The brand is the `solnix` brand of builder-zone.nix (zone-brand/): one install hook for both, its per-zone settings
# from the zonecfg attr solnix-install (an env file in the store), read by the hook through zonecfg.
{ config, lib, pkgs, ... }:

let
  cfg = config.solnix.zones;
  t = lib.types;
  s = pkgs.solnix;
  on = config.solnix.enableZones;
  zroot = "/var/lib/solnix/zones";
  # zone names: zonecfg allows [A-Za-z0-9][A-Za-z0-9_.-]* < 64; the VNIC names derive from it, so keep them short
  zoneName = t.strMatching "[a-z][a-z0-9]{0,11}";
  hostNs = config.networking.nameservers;
  # NVIDIA's nodes, as nvidia-container-toolkit's CDI spec lists them: the control node, every GPU, UVM (CUDA's managed
  # memory) and its tools node (profilers), and NVKMS (the Vulkan ICD opens it)
  nvidiaNodes = [ "/dev/nvidiactl" "/dev/nvidia[0-9]*" "/dev/nvidia-uvm" "/dev/nvidia-uvm-tools" "/dev/nvidia-modeset" ];
  # (args.config is the zone's own config; `config` stays the system's)
  zoneOpts = args@{ name, ... }: {
    config.allowedDevices = lib.mkIf args.config.nvidia.enable (map (n: { node = n; }) nvidiaNodes);
    options = {
      autoStart = lib.mkOption { type = t.bool; default = true; description = "Boot the zone when the host boots (and on switch)."; };
      brand = lib.mkOption { type = t.enum [ "solnix" "lx" ]; default = "solnix";
        description = ''
          "solnix": the GZ's userland (link farms) and zone-init. "lx": a Linux zone (the lx brand, 0015..0017): the
          Linux root file system lxRootfs and its own init (no zone-init, so no `services`), the GZ's tools under
          /native, the GZ's /nix/store read-only at /nix/store; bindMounts and caps as for solnix zones.
        ''; };
      # NVIDIA's libraries are glibc's, so a zone with nvidia.enable defaults to the lx apps' Debian image
      lxRootfs = lib.mkOption { type = t.package;
        default = if args.config.nvidia.enable then config.solnix.lxAppsZone.image else alpineRootfs;
        defaultText = "Alpine 3.22.8 minirootfs; with nvidia.enable, solnix.lxAppsZone.image (Debian 13)";
        description = "brand = lx: the zone's root file system as an uncompressed tar (unpacked at install). Default: Alpine's minirootfs, or Debian's with nvidia.enable (NVIDIA's libraries need glibc)."; };
      lxKernelVersion = lib.mkOption { type = t.strMatching "[0-9]+\\.[0-9]+\\.[0-9]+"; default = "4.4.0";
        description = "brand = lx: the Linux version the zone reports (uname -r; the lx brand's kernel-version attr)."; };
      address = lib.mkOption { type = t.strMatching "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/[0-9]+"; example = "10.231.0.2/24";
        description = "The zone's IPv4 address with prefix (allowed-address: the zone cannot use another)."; };
      gateway = lib.mkOption { type = t.nullOr t.str; default = null;
        description = "The zone's default router. Default: the host's address on the etherstub (`hostAddress`), or none on a physical link."; };
      link = lib.mkOption { type = t.nullOr t.str; default = null;
        description = "Put the zone's VNIC on this physical link instead of the zones etherstub (no NAT; the LAN must accept the VNIC's MAC)."; };
      maxbw = lib.mkOption { type = t.nullOr t.str; default = null; example = "100M"; description = "Bandwidth cap of the zone's VNIC (Crossbow maxbw)."; };
      cpuCap = lib.mkOption { type = t.nullOr (t.ints.between 10 100000); default = null; description = "capped-cpu, percent of one CPU (200 = two CPUs)."; };
      memCap = lib.mkOption { type = t.nullOr (t.strMatching "[0-9]+[kmgt]"); default = null; example = "4g";
        description = "capped-memory swap: the zone's reserved memory (kernel-enforced; NixOS MemoryMax)."; };
      maxLwps = lib.mkOption { type = t.nullOr t.ints.positive; default = null; description = "zone.max-lwps (NixOS TasksMax)."; };
      # NixOS containers.<n>.allowedDevices takes { node, modifier } (a cgroup device rule).  A zone is granted a
      # device by path (zonecfg `add device`, match = a /dev glob), and the node's own mode decides read or write,
      # so there is no modifier.  Each match is quoted: zonecfg's parser rejects a bare `[` ("resource specification
      # incomplete").
      allowedDevices = lib.mkOption {
        type = t.listOf (t.submodule { options.node = lib.mkOption { type = t.str; description = "A /dev path or glob."; }; });
        default = [ ]; example = [ { node = "/dev/nvidiactl"; } { node = "/dev/nvidia0"; } ];
        description = "Devices the zone may open (NixOS containers.<n>.allowedDevices): one zonecfg `add device` each."; };
      nvidia.enable = lib.mkOption { type = t.bool; default = false;
        description = ''
          brand = lx: give the zone NVIDIA's Linux userspace (libcuda, NVML, nvidia-smi, the Vulkan ICD and glvnd's
          EGL pieces) and the host's /dev/nvidia* nodes, so CUDA and Vulkan compute programs run in it on the host's
          GPU (NixOS hardware.nvidia-container-toolkit).  Unfree: needs nixpkgs.config.allowUnfree (or an
          allowUnfreePredicate admitting "nvidia-linux-userspace"); the package is built on this machine from
          NVIDIA's download.  On a host that binds the GPU itself (hardware.graphics.nvidia.attachAtBoot) it also
          turns on hardware.graphics.nvidia.modeset, so the BE lays nvidia_modeset.conf and /dev/nvidia-modeset exists.
        ''; };
      # not the host's: a DHCP host declares none (the lease names them), and a VPC resolver (EC2 172.31.0.2) does not
      # answer a NATed zone's queries (zones1-b1: "no answer from 172.31.0.2"); public ones, as the builder zone uses
      nameservers = lib.mkOption { type = t.listOf t.str; default = if hostNs != [ ] then hostNs else [ "1.1.1.1" "9.9.9.9" ];
        defaultText = "the host's networking.nameservers, or 1.1.1.1 and 9.9.9.9 when it declares none";
        description = "The zone's resolv.conf."; };
      bindMounts = lib.mkOption {
        type = t.attrsOf (t.submodule ({ name, ... }: { options = {
          hostPath = lib.mkOption { type = t.str; description = "The GZ directory."; };
          isReadOnly = lib.mkOption { type = t.bool; default = true; description = "Mount read-only (NixOS containers' default)."; };
        }; }));
        default = { }; example = { "/srv/data" = { hostPath = "/tank/web"; isReadOnly = false; }; };
        description = "lofs mounts into the zone, by zone path (NixOS containers.<n>.bindMounts)."; };
      services = lib.mkOption { type = t.attrsOf t.str; default = { }; example = { web = "/usr/bin/python3 -m http.server 8080"; };
        description = "Commands the zone init runs as root and restarts 10 s after they exit (the zone's services, by name)."; };
    };
  };
  hostAddress = config.solnix.zonesNetwork.hostAddress;
  stub = config.solnix.zonesNetwork.etherstub;
  hostIp = lib.head (lib.splitString "/" hostAddress);
  ipOf = a: lib.head (lib.splitString "/" a);
  vnicOf = n: "z${n}0";
  gzVnic = "zgw0";
  # The lx zones' default root file system: Alpine's minirootfs, gunzipped in a FOD (illumos tar reads no gzip),
  # so the install hook needs only the base system's tar. The output hash is the tar LX-4 booted (lx4, 2026-11-19).
  alpineRootfs = derivation {
    name = "alpine-minirootfs-3.22.8-x86_64.tar";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "${s.gzip}/bin:/usr/bin";
    src = import <nix/fetchurl.nix> {
      url = "https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/alpine-minirootfs-3.22.8-x86_64.tar.gz";
      sha256 = "2d7f46af9b7e86ad64ebeba3fe9b75b62dd5b259e708afb2ab21268f627696e5";
    };
    outputHashMode = "flat";
    outputHashAlgo = "sha256";
    outputHash = "16507784be2fb32e3395d8c6b03437f13c33f0b9b649e14afc996dd38231b0ca";
    args = [ "-c" "gzip -dc < $src > $out" ];
  };
  # The lx brand: the world's usr/lib/brand/lx (0017: lx_boot, lxinit, lx_support, ...) linked entry by entry, plus
  # config.xml (its install hook) and platform.xml (joyent's, ./zone-brand-lx). Fails to build on a world without 0017.
  lxHook = sh "exec /usr/bin/ksh93 ${./zone-lx-install.sh} \"$@\"\n" "solnix-zone-lx-install";
  lxBrand = pkgs.runCommand "solnix-zone-brand-lx" { } ''
    w=${s.world}/usr/lib/brand/lx
    [ -x $w/lxinit ] && [ -x $w/lx_boot ] && [ -x $w/lx_support ] || { echo "FATAL: the world has no lx brand (0017)" >&2; exit 1; }
    mkdir $out
    for e in $(ls -A $w); do ln -s $w/$e $out/$e; done
    sed -e 's|@install@|${lxHook}|' ${./zone-brand-lx/config.xml.in} > $out/config.xml
    cp ${./zone-brand-lx/platform.xml} $out/platform.xml
  '';
  lxZones = lib.filterAttrs (_: z: z.brand == "lx") cfg;
  nvZones = lib.filterAttrs (_: z: z.nvidia.enable) cfg;
  nvAllowed = config.nixpkgs.config.allowUnfreePackage "nvidia-linux-userspace";
  # only forced for a zone with nvidia.enable, after the allowUnfree assertion (it throws without the opt-in)
  nvUserspace = s.nvidiaLinuxUserspace nvAllowed;
  # a resolv.conf with no nameserver is a zone with no DNS: refuse it at eval
  natted = lib.filterAttrs (_: z: z.link == null) cfg;
  sh = text: name: pkgs.writeTextFile { inherit name; executable = true; text = "#!/sbin/sh\n" + text; };
  # one zone's pieces, all store paths
  zone = n: z: rec {
    vnic = vnicOf n;
    gw = if z.gateway != null then z.gateway else if z.link == null then hostIp else null;
    services = pkgs.writeText "solnix-zone-${n}-services" (lib.concatStrings (lib.mapAttrsToList (sn: c: "${sn}\t${c}\n") z.services));
    initEnv = pkgs.writeText "solnix-zone-${n}-init.env" ''
      ZONE_LINK=${vnic} ZONE_ADDR=${z.address} ZONE_GW=${if gw == null then "" else gw} ZONE_SERVICES=${services}
    '';
    init = sh "exec /usr/bin/ksh93 ${./zone-init.sh} ${initEnv}\n" "solnix-zone-${n}-init";
    resolv = pkgs.writeText "solnix-zone-${n}-resolv.conf" (lib.concatMapStrings (x: "nameserver ${x}\n") z.nameservers);
    hosts = pkgs.writeText "solnix-zone-${n}-hosts" "127.0.0.1 localhost\n${ipOf z.address} ${n}\n";
    # read by the brand's install hook (community/zone-install.sh, ZONE_MODE=shared; zone-lx-install.sh for lx)
    installEnv = pkgs.writeText "solnix-zone-${n}-install.env" installEnvText;
    installEnvText = if z.brand == "lx" then ''
      LX_ROOTFS=${z.lxRootfs} LX_RESOLV=${resolv}${lib.optionalString z.nvidia.enable " LX_NVIDIA=${nvUserspace}"}
    '' else ''
      ZONE_MODE=shared ZONE_TOP=/run/current-system ZONE_SW=${config.system.path} ZONE_INIT=${init}
      ZONE_RESOLV=${resolv} ZONE_HOSTS=${hosts}
    '';
    zonecfg = pkgs.writeText "solnix-zone-${n}.cfg" zonecfgText;
    # lx: lxinit sets the address (allowed-address) and the default route (defrouter) itself, and the lx brand
    # takes no limitpriv beyond its platform's default set
    zonecfgText = ''
      create -F -b
      set brand=${z.brand}
      set zonepath=${zroot}/${n}
      set autoboot=false
      set ip-type=exclusive
      ${lib.optionalString (z.brand == "solnix") "set limitpriv=default\n"}add net
      set physical=${vnic}
      set allowed-address=${z.address}
      ${lib.optionalString (z.brand == "lx" && gw != null) "set defrouter=${gw}\n"}end
      ${lib.optionalString (z.brand == "lx") "add attr\nset name=kernel-version\nset type=string\nset value=${z.lxKernelVersion}\nend\n"}${lib.concatMapStrings (d: ''
      add fs
      set dir=${d}
      set special=${d}
      set type=lofs
      add options [ro,nodevices]
      end
      '') [ "/nix/store" ]}${lib.concatStrings (lib.mapAttrsToList (d: m: ''
      add fs
      set dir=${d}
      set special=${m.hostPath}
      set type=lofs
      add options [${lib.optionalString m.isReadOnly "ro,"}nodevices]
      end
      '') z.bindMounts)}${lib.optionalString (z.cpuCap != null) ''
      add capped-cpu
      set ncpus=${toString (z.cpuCap / 100)}.${lib.fixedWidthNumber 2 (lib.mod z.cpuCap 100)}
      end
      ''}${lib.optionalString (z.memCap != null) ''
      add capped-memory
      set swap=${z.memCap}
      end
      ''}${lib.optionalString (z.maxLwps != null) "set max-lwps=${toString z.maxLwps}\n"}${lib.concatMapStrings (d: "add device\nset match=\"${d.node}\"\nend\n") z.allowedDevices}add attr
      set name=solnix-zone
      set type=string
      set value=managed
      end
      add attr
      set name=solnix-install
      set type=string
      set value=${installEnv}
      end
      commit
    '';
  };
  zs = lib.mapAttrs zone cfg;
  # site/solnix-zones' spec: name, zonecfg file, install env (with the zonecfg file: the reinstall stamp), autostart
  specText = lib.concatStrings (lib.mapAttrsToList (n: z: "${n} ${zs.${n}.zonecfg} ${zs.${n}.installEnv} ${lib.boolToString z.autoStart}\n") cfg);
  spec = pkgs.writeText "solnix-zones.spec" specText;
  uplinkCsv = lib.concatStringsSep "," config.solnix.zonesNetwork.uplinks;
  startExec = "/usr/bin/ksh93 ${./zones.sh} ${spec} start ${if natted == { } then "- -" else "${gzVnic} ${hostAddress}"} ${uplinkCsv}";
  # The syseventd handler for a datalink that appears after boot (a USB-C NIC that enumerates late): execs the ksh93
  # handler with the uplink list baked in; the sysevent.conf macro appends the event's link name as the last argument.
  uplinkHandler = sh "exec /usr/bin/ksh93 ${./zones-uplink-sysevent.sh} ${uplinkCsv} \"$@\"\n" "solnix-zones-uplink-sysevent";
  # A sysevent.conf line (cmd/syseventd/etc/README): class subclass vendor publisher user reserved1 reserved2 path
  # args.  SOLNIX is this project's vendor; the $link macro expands to the EC_datalink event's link-name attribute
  # (sys/sysevent/datalink.h DATALINK_EV_LINK_NAME).  Both subclasses fire when a datalink appears: phys_add for a new
  # physical link (a late usbecmN), link_state for a link that comes up.
  uplinkSyseventConf = lib.concatMapStrings (sub:
    "EC_datalink ${sub} SOLNIX - - - - ${uplinkHandler} \$link\n")
    [ "ESC_datalink_phys_add" "ESC_datalink_link_state" ];
  # the solnix brand, shared with the builder zone (community/builder-zone.nix): the install hook reads each zone's
  # settings from its solnix-install attr ("-"), so one brand serves every zone
  hook = sh "exec /usr/bin/ksh93 ${./community/zone-install.sh} - \"$@\"\n" "solnix-zone-install";
  brand = pkgs.runCommand "solnix-zone-brand" { } ''
    mkdir $out
    sed -e 's|@install@|${hook}|' ${./community/zone-brand/config.xml.in} > $out/config.xml
    cp ${./community/zone-brand/platform.xml} $out/platform.xml
  '';
in
{
  options.solnix.zones = lib.mkOption {
    type = t.attrsOf (t.submodule zoneOpts);
    default = { };
    description = "Declarative zones (solnix brand), by name: the NixOS containers.<name> analog. See modules/config/zones.nix.";
  };
  options.system.build.solnixZoneBrand = lib.mkOption { type = t.package; internal = true; readOnly = true; default = brand;
    description = "The solnix zone brand (config.xml + platform.xml), for system.zoneBrands.solnix."; };
  options.system.build.zonecfgs = lib.mkOption { type = t.attrsOf t.str; internal = true; readOnly = true;
    default = lib.mapAttrs (_: z: z.zonecfgText) zs; description = "Each zone's rendered zonecfg command file."; };
  options.system.build.zoneInstallEnvs = lib.mkOption { type = t.attrsOf t.str; internal = true; readOnly = true;
    default = lib.mapAttrs (_: z: z.installEnvText) zs; description = "Each zone's rendered install env (read by its brand's install hook)."; };
  options.system.build.zonesSpec = lib.mkOption { type = t.str; internal = true; readOnly = true; default = specText;
    description = "The rendered spec zones.sh applies (one line per zone)."; };
  # NixOS boot.enableContainers (default true): the machinery is there whether or not a container is declared. Here
  # that is load-bearing: site/solnix-zones must exist in the generation that REMOVES the last zone, or the cloned BE's
  # repository keeps the previous generation's service (smf-declared leaves undeclared services alone), whose start
  # method names the old spec and would re-create the zone at boot; and uninstall needs the brand.
  options.solnix.enableZones = lib.mkOption { type = t.bool; default = true;
    description = "Ship the solnix zone brand and the site/solnix-zones reconciler (NixOS boot.enableContainers). With no solnix.zones declared it removes the zones it made earlier and does nothing else."; };
  options.solnix.lxDrivers = lib.mkOption { type = t.bool; default = false; internal = true;
    description = "Render the lx brand's five drivers into the driver DB (set when a zone has brand = lx)."; };
  options.solnix.zonesNetwork = {
    etherstub = lib.mkOption { type = t.str; default = "zstub0"; description = "The etherstub the zones' VNICs sit on (the zones' private switch)."; };
    hostAddress = lib.mkOption { type = t.str; default = "10.231.0.1/24";
      description = "The GZ's address on the zones etherstub (its VNIC zgw0): the zones' gateway, NATed out of `uplinks`."; };
    uplinks = lib.mkOption { type = t.listOf t.str; default = lib.attrNames config.networking.interfaces;
      defaultText = "the host's networking.interfaces";
      description = ''
        Interfaces the zones are NATed and forwarded out of (networking.nat.externalInterface).  The default is the
        host's networking.interfaces names (ena0 on EC2).  A host whose real uplink networking.interfaces does not name
        (a laptop on wifi: iwx0 is brought up by the wireless service, not here) sets this to that NIC, e.g.
        [ "iwx0" ].  An uplink the host turns out not to have is skipped at bringup (the zones' gateway still comes up,
        so the service stays online); it does not fail the way a hardcoded ena0 did on non-EC2 hosts.
      ''; };
  };

  config = lib.mkMerge [ { assertions = [ { assertion = config.solnix.enableZones || cfg == { };
    message = "solnix.zones is set but solnix.enableZones is false."; } ]; } (lib.mkIf on {
    assertions = lib.mapAttrsToList (n: _: { assertion = builtins.match "[a-z][a-z0-9]{0,11}" n != null;
        message = "solnix.zones.${n}: a zone name is [a-z][a-z0-9]*, at most 12 characters (its VNIC is z<name>0)."; }) cfg
      ++ [ { assertion = natted == { } || config.solnix.firewall.enable;
             message = "solnix.zones: NATed zones need solnix.firewall.enable (ipnat is ipfilter's)."; }
           { assertion = lib.all (z: z.services == { }) (lib.attrValues lxZones);
             message = "solnix.zones.<name>.services: an lx zone runs its own Linux init, not zone-init; start services there."; }
           { assertion = lib.all (z: z.brand == "lx") (lib.attrValues nvZones);
             message = "solnix.zones.<name>.nvidia.enable: NVIDIA's userspace is Linux's; the zone needs brand = \"lx\"."; }
           { assertion = nvZones == { } || nvAllowed;
             message = "solnix.zones.<name>.nvidia.enable installs NVIDIA's proprietary userspace (nvidia-linux-userspace, unfree): set nixpkgs.config.allowUnfree = true, or an allowUnfreePredicate that admits it."; }
           { assertion = lib.all (z: z.nameservers != [ ]) (lib.attrValues cfg);
             message = "solnix.zones.<name>.nameservers is empty: the zone would have no DNS."; }
           { assertion = natted == { } || config.solnix.zonesNetwork.uplinks != [ ];
             message = "solnix.zones: no uplink to NAT the zones out of: set solnix.zonesNetwork.uplinks (networking.useDHCP names no interface; NixOS networking.nat.externalInterface)."; } ];
    system.zoneBrands.solnix = brand;  # builder-zone.nix sets the same path (system.build.solnixZoneBrand)
    system.zoneBrands.lx = lib.mkIf (lxZones != { }) lxBrand;
    # nvidia_modeset.conf in the BE (without it devfsadm can't attach the pseudo node, nvlx1), when this host binds the GPU
    hardware.graphics.nvidia.modeset = lib.mkIf (nvZones != { } && config.hardware.graphics.nvidia.attachAtBoot) (lib.mkDefault true);
    # the lx modules' drivers (omnios's IPS driver actions), rendered into the driver DB (wireless-iwx.nix's chain)
    solnix.lxDrivers = lxZones != { };
    # the links: an etherstub with the GZ's gateway VNIC, and a VNIC per zone (Crossbow module, made at boot)
    networking.etherstubs = lib.optional (natted != { }) stub;
    networking.vnics = lib.optionalAttrs (natted != { }) { ${gzVnic} = { link = stub; }; }
      // lib.mapAttrs' (n: z: lib.nameValuePair (vnicOf n) { link = if z.link == null then stub else z.link; inherit (z) maxbw; }) cfg;
    # NAT out of every uplink, and forwarding on the zones' gateway VNIC and the uplinks only (IFF_ROUTER per interface)
    environment.generatedEtc."ipf/ipnat.conf" = lib.mkIf (natted != { }) (lib.concatMapStrings (u:
      "map ${u} ${hostAddress} -> 0/32 portmap tcp/udp auto\nmap ${u} ${hostAddress} -> 0/32\n") config.solnix.zonesNetwork.uplinks);
    # syseventd handler: a uplink that plumbs after boot (a USB-C NIC that enumerates late) refreshes site/solnix-zones,
    # whose reconcile re-applies forwarding (IFF_ROUTER) to the now-present uplink.  syseventd reads this at startup, so
    # the handler is registered before the late datalink event fires.
    environment.generatedEtc."sysevent/config/SOLNIX,EC_datalink,sysevent.conf" = lib.mkIf (natted != { }) uplinkSyseventConf;
    # in on the gateway VNIC: the zones may go anywhere but to the GZ itself (no GZ service is reachable from a zone).
    # `to <uplink>/32` is the uplink's current address (a DHCP one too); ipf resolves an interface name as an address
    # only when the rule names it (`on zgw0,<uplink>`: the packet is matched against the first, fil.c fr_ifa)
    solnix.firewall.extraRules = lib.mkIf (natted != { }) ''
      # solnix zones (zones.nix): from the zones' subnet out through the GZ, never to the GZ's own addresses
      block in log quick on ${gzVnic} from any to ${hostIp}/32
      ${lib.concatMapStrings (u: "block in log quick on ${gzVnic},${u} from any to ${u}/32\n") config.solnix.zonesNetwork.uplinks}
      pass in quick on ${gzVnic} from ${hostAddress} to any keep state
      block in log quick on ${gzVnic} all
    '';
    smf.services.solnix-zones = {
      enable = true;
      category = "site";
      description = "solnix declarative zones (solnix.zones.<name>): configure, install, boot; remove the undeclared";
      model = "transient";
      requires = [ "svc:/system/zones:default" "svc:/milestone/network:default" "svc:/system/filesystem/local:default" ]
        ++ lib.optional (cfg != { }) "svc:/site/solnix-crossbow:default" ++ lib.optional (natted != { }) "svc:/network/ipfilter:default";
      # the gateway VNIC's address is zones.sh's (IPv4 only, by ifconfig), not solnix-net's (ipadm would plumb IPv6 too)
      start = { exec = startExec; timeoutSeconds = 1800; };
      # a switch imports the changed manifest, and SMF runs refresh (not start) on it: refresh reconciles too, with the
      # NEW generation's spec (svccfg import of a changed transient service ran its new refresh method, zones1-b1)
      refresh = { exec = startExec; timeoutSeconds = 1800; };
      stop.exec = "/usr/bin/ksh93 ${./zones.sh} ${spec} stop";
    };
  }) ];
}
