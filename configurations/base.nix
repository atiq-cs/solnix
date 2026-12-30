# configurations/base.nix -- the minimal base solnix system.
#
# Every shipped solnix system builds on this file: cloud-ec2.nix (the published
# EC2 image) and installer.nix (the installer media's own system) import it, as
# do the laptops' configs, pgfarm.nix and kvm-test.nix. An installed system
# starts from it too: solnix-generate-config writes a flake whose first module
# is base.nix, and installer.nix carries this system's packages in its media
# store for an offline install. solnixConfigurations.base in flake.nix is this
# file alone, and lib/eval-host.nix evaluates it by default on an illumos host.
#
# It holds what every solnix machine shares: the gate's world plus the
# from-source CLI set, sshd, DHCP on ena0 by default, and the generated
# /etc/system. It defines no personal user, key or password; a machine config
# or an install adds those.
#
# The minimal bootable service set (svc.startd, manifest-import, the milestones,
# filesystem/*, console-login, loopback) comes from the *world's* stock manifests
# shipped by pkgs.illumos.*, NOT from smf.services.* here — see
# docs/design-smf-init.md §5.2. We add only what this config declares on top.

{ config, lib, pkgs, ... }:

let
  # The GNU coreutils names the illumos world has none of (timeout, stat, readlink, realpath, sha256sum, ...): NixOS
  # carries coreutils on every system (requiredPackages), and scripts expect these.  Only these: the full set would
  # replace ls/cp/dd/df on /usr/bin, which links to sw/bin, where the world's own tools must win.  coreutils is
  # already in every system's closure (perl's dependency), so this adds no bytes.
  gnuOnlyNames = [ "shred" "stat" "readlink" "realpath" "timeout" "truncate" "nproc" "seq" "tac"
                   "sha1sum" "sha256sum" "sha512sum" "md5sum" "b2sum" "base64" "numfmt" "stdbuf" "whoami" ];
  gnuOnly = pkgs.runCommand "solnix-gnu-only" { } ''
    mkdir -p $out/bin
    for t in ${lib.concatStringsSep " " gnuOnlyNames}; do
      [ -e ${pkgs.solnix.coreutils}/bin/$t ] || { echo "FATAL: coreutils has no $t" >&2; exit 1; }
      ln -s ${pkgs.solnix.coreutils}/bin/$t $out/bin/$t
    done
  '';
  # gzip, gunzip, zcat and gzcat in /usr/bin, from pkgs.solnix.gzip: NixOS's system path carries gzip too, and the
  # world has none.  illumos tar(1) runs /usr/bin/gzcat (x or t of a gzip file), /usr/bin/gzip (z on create) and
  # /usr/bin/zcat (a .Z file) by absolute path, so `tar xzf` failed on every solnix system.  GNU gzip ignores its
  # argv[0] (a gzcat link to it compresses), and its gunzip and zcat are scripts that run `gzip` from PATH, which tar's
  # caller may not have; so they are GNU's scripts with that gzip made absolute, and gzcat (Solaris's name) is zcat.
  # GNU zcat also reads .Z files, so it can stand in for the world's zcat.
  # NB: bootadm's create_ramdisk gzips the boot archive when /usr/bin/gzip exists, as it does on OpenIndiana; the
  # loader reads either form.
  gzipUsrBin = pkgs.runCommand "solnix-gzip-usrbin" { inherit (pkgs.solnix) gzip; } ''
    set -eu
    mkdir -p $out/bin $out/share/man/man1
    ln -s $gzip/bin/gzip $out/bin/gzip
    sed 's,^exec gzip -d ,exec '$gzip'/bin/gzip -d ,' $gzip/bin/gunzip > $out/bin/gunzip
    sed 's,^exec gzip -cd ,exec '$gzip'/bin/gzip -cd ,' $gzip/bin/zcat > $out/bin/zcat
    cp $out/bin/zcat $out/bin/gzcat
    chmod 555 $out/bin/gunzip $out/bin/zcat $out/bin/gzcat
    grep -q "^exec $gzip/bin/gzip -d " $out/bin/gunzip && grep -q "^exec $gzip/bin/gzip -cd " $out/bin/zcat \
      || { echo "FATAL: gzip's gunzip/zcat no longer end in 'exec gzip -d'/'exec gzip -cd'" >&2; exit 1; }
    for m in gzip gunzip zcat; do ln -s $gzip/share/man/man1/$m.1 $out/share/man/man1/$m.1; done
  '';
  # The setuid programs on every user's PATH that DEAD-END when reached as their
  # non-setuid store copy.  The store keeps no setuid bit, so the world's sw/bin
  # copy of w(1)/uptime(1) prints "failed to enable privilege bracketing: Error 0"
  # (it calls __init_suid_priv, which a non-setuid process cannot satisfy).
  # install-be lays a working setuid copy in /run/wrappers/bin, and the login PATH
  # puts that dir first -- but a program reached by its absolute sw/bin path, or by
  # a shell whose PATH does not front /run/wrappers/bin, hits the broken copy.
  # NixOS keeps setuid programs ONLY in the wrapper dir, never as a usable name on
  # the normal PATH; here sw/bin's copy must resolve to the wrapper instead.  These
  # symlinks dangle at build time (the wrapper is per-boot, like run/current-system)
  # and resolve at runtime.  buildEnv is last-wins (lib/build-env.nix), so mkAfter
  # below makes them shadow the world's copies in sw/bin.
  setuidShimNames = [ "uptime" "w" ];
  setuidShims = pkgs.runCommand "solnix-setuid-shims" { } ''
    mkdir -p $out/bin
    for t in ${lib.concatStringsSep " " setuidShimNames}; do
      ln -s /run/wrappers/bin/$t $out/bin/$t
    done
  '';
in
{
  # Target platform. Canonical Nix system is x86_64-solaris; "illumos" is
  # branding at the attribute layer. See docs/design-nixpkgs-illumos.md §1.
  # This is currently informational — the real nixpkgs.system/pkgs
  # wiring lands with the fork (P1.3). Recorded so the config is self-describing.
  # nixpkgs.system = "x86_64-solaris";

  networking.hostName = lib.mkDefault "solnix";

  # The userland: the gate's whole userland (pkgs.solnix.world, seeded by
  # modules/config/system-path.nix) plus the from-source packages. Every one is
  # a derivation built in this repo. The 12 cache-only starter packages that
  # used to be listed here are in configurations/extra-userland.nix (opt-in):
  # docs/cache-integrity-audit.md found cache-only paths that are not
  # installable (phantom narinfos, missing NARs), and they are not built here.
  # vi/ex/view (the gate's POSIX vi), less, htop and top (= htop): the interactive
  # basics a NixOS base has on PATH. A compiler is NOT here (NixOS's base has
  # none); pkgs.solnix.solnix-dev provides one on demand.
  #
  # The maintainer-required CLI set on every shipped system (incl. the public
  # AMI, which imports this via cloud-ec2.nix): curl + wget (file transfer),
  # tree, nano, and the vi/less/htop/top above. Each is a real from-source
  # pkgs.solnix derivation and ships its own man page under share/man, so with
  # documentation.man.enable (default true) `man curl`, `man wget`, `man tree`,
  # `man nano`, `man vi`, `man fetch`, ... all work. bsdfetch is FreeBSD fetch(1).
  # nvi (nvi2) is the vi: its bin/vi, ex and view replace the
  # gate's XPG4 ones, so `vi` and `nvi` are the same editor, as on the BSDs.
  #
  # git: nix 2.24 fetches git+https flake inputs by running the git CLI, and the
  # system registry maps nixpkgs/solnix to git+https://git.solnix.io/solnix.git.
  # Without git on PATH, `nix build nixpkgs#<x>` fails with "resolving Git
  # reference '26.11': revspec not found" (measured on the dde2cbe AMI, 2026-10-23).
  # NixOS gets git through its nix package's runtime closure; this is the same need.
  # `man -k` / apropos / whatis: the index built into sw/share/man at system build time (NixOS's
  # documentation.man.cache.enable, off by default there; on here because getting help is a requirement).
  documentation.man.cache.enable = lib.mkDefault true;

  environment.systemPackages = lib.mkMerge [
    (with pkgs.solnix; [
      openssh bash nvi less htop top
      nixChain.curl wget bsdfetch tree nano git
      # NixOS puts xz on every system (requiredPackages); the world has none.  nix links liblzma, so this adds no
      # bytes.  perl, NixOS's default package, is environment.defaultPackages below.
      xz
    ] ++ [ gnuOnly ])
    # Last, so its gunzip, zcat and zcat.1 win over every other package's: the installer's live.gzip (GNU's own
    # scripts, which run gzip from PATH) and the world's zcat page (illumos's LZW zcat).
    # setuidShims is also mkAfter so w/uptime in sw/bin resolve to the working /run/wrappers/bin copy.
    (lib.mkAfter [ gzipUsrBin setuidShims ])
  ];

  # perl on every system's PATH, as in NixOS's environment.defaultPackages.  An installed system with info pages
  # already carries it (texinfo needs perl); the live installer ramdisk has neither, and empties this list.
  environment.defaultPackages = lib.mkDefault [ pkgs.solnix.perl ];

  # /etc/system is generated, NixOS-style: this is its only source, so each
  # tunable is set exactly once. The emulated i8254 PIT is unreliable under some
  # hypervisors; see modules/config/solnix-nitro-pit.system.d for the measurement.
  environment.generatedEtc."system" = ''
    * /etc/system -- generated by configurations/base.nix. Do not edit.
    set pit_is_broken = 1
  '';

  # X1 Carbon (and other USB-HID laptops): illumos hidparser cannot parse some
  # internal-keyboard report descriptors and hid retries forever, printing an L1
  # message per retry to the console. hid_errlevel=0 suppresses it (hid.c:66-67);
  # harmless on hardware without the defect.
  environment.generatedEtc."system.d/solnix-hid-quiet" = ''
    set hid:hid_errlevel = 0
  '';

  # USB devices with several configurations get the FIRST one any driver takes
  # (hubdi.c hubd_create_child loops configs; usb_mid takes "usb,device"). Realtek
  # RTL8153 gigabit dongles (0bda:8153, e.g. the "uni" USB-C adapter) expose a
  # vendor config 1 (Linux r8152 only) and a standard CDC-ECM config 2; illumos has
  # no RTL8153 driver but usbecm drives CDC-ECM. cfgndx is the 0-based config
  # INDEX (config value 2 = index 1); parsed by usba_devdb.c. Runtime alternative:
  # cfgadm -x usb_config -o config=1 <ap_id>. Selecting the config is half of it:
  # usbecm must also bind the whole device (driver alias usbbda,8153.2, see
  # pkgs/illumos/data/drivers/README), or it cannot claim the data interface.
  environment.generatedEtc."usb/config_map.conf" = ''
    # generated by configurations/base.nix -- USB configuration preferences
    selection=enable idvendor=0x0bda idproduct=0x8153 cfgndx=1;
  '';

  # Declarative networking (T2.9): the primary NIC via DHCP. This GENERATES the
  # illumos bringup (ipadm create-if/create-addr with the legacy-ifconfig
  # fallback the gate ena driver needs, gotcha #15) as an SMF transient oneshot,
  # replacing the ad-hoc solnix-netcfg in oi-make-be.sh. "ena0" is the EC2 Nitro
  # NIC; on other hardware set the matching datalink name (dladm show-phys).
  # No nameservers, as NixOS declares none: the bringup writes /etc/resolv.conf
  # from the DHCP lease (EC2's lease names the VPC resolver).
  networking.interfaces.ena0.dhcp = lib.mkDefault true;

  # Declarative users (T2.9): a login user + root, both with the maintainer's
  # ssh key. This GENERATES /etc/{passwd,shadow,group} entries (illumos format)
  # merged over the base system accounts, and /etc/ssh/authorized_keys.d/<user>.
  #
  # IDENTITY-FREE DEFAULT: base.nix defines NO personal user, key, or password
  # (matching NixOS's identity-free installer image). The public AMI/ISO/IMG ship
  # with root (RBAC/pfexec-capable) + no baked personal login; the installer/
  # first-boot creates the operator's user. A maintainer's personal test build
  # adds a user via a SEPARATE overlay (e.g. a configurations/<user>.nix) that is
  # NEVER included in any public image.

  # Two example SMF services exercise the generator (T1.11) end-to-end: each
  # renders to a DTD-valid manifest in system.build.toplevel, which make-be
  # stages at /lib/svc/manifest/solnix and activation imports via svccfg.
  #
  # sshd from source (pkgs.solnix.openssh). UsePAM yes: without it OpenSSH on
  # illumos accepts any password (docs/sshd-pam-fail-open.md). Host keys are
  # generated on first start, as NixOS's sshd pre-start does.
  smf.services.sshd = {
    enable = true;
    category = "network";
    description = "OpenSSH server";
    model = "contract";
    requires = [
      "svc:/milestone/network:default"
      "svc:/system/filesystem/local:default"
    ];
    start.exec = "/run/current-system/sw/bin/ssh-keygen -A; ${pkgs.solnix.openssh}/sbin/sshd -f /etc/ssh/sshd_config";
    stop.exec = ":kill";
    refresh.exec = ":kill -HUP";
  };
  # AuthorizedKeysFile: NixOS's default (sshd.nix authorizedKeysFiles): the user's
  # own file, then the declared keys users.nix renders into /etc (never into a home).
  # PrintMotd no: /etc/profile prints /etc/motd for every login shell, so sshd
  # printing it too showed it twice per ssh login (NixOS's sshd defaults
  # PrintMotd to false for the same reason; pam_motd/the shell owns it).
  # The defaults land in services.openssh.settings (modules/config/openssh.nix), each
  # mkDefault, so a config overrides one key (PasswordAuthentication = false) without
  # restating the file.  The module renders /etc/ssh/sshd_config from them.
  services.openssh.settings = {
    UsePAM = lib.mkDefault true;
    KbdInteractiveAuthentication = lib.mkDefault true;
    PasswordAuthentication = lib.mkDefault true;
    PrintMotd = lib.mkDefault false;
    PermitRootLogin = lib.mkDefault "prohibit-password";
    AuthorizedKeysFile = lib.mkDefault [ ".ssh/authorized_keys" "/etc/ssh/authorized_keys.d/%u" ];
    Subsystem = lib.mkDefault "sftp ${pkgs.solnix.openssh}/libexec/sftp-server";
  };

  # A transient oneshot (design-smf-init §1.4): the smallest ENABLED
  # config-generated service that actually runs on-target and reaches online
  # (transient = start method returning OK means done). Proves the whole path:
  # generate -> toplevel -> make-be stage -> manifest-import -> svc.startd runs
  # it -> online. Uses only proto-shipped tools so it has no external dep.
  smf.services.solnix-marker = {
    enable = true;
    category = "site";
    description = "solnix config-generated marker (T2.8 toplevel proof)";
    model = "transient";
    requires = [ "svc:/system/filesystem/local:default" ];
    start.exec = "/usr/bin/echo solnix config-generated service online";
    start.timeoutSeconds = 30;
    stop.exec = ":true";
  };

  # T2.5 GATE A witness: a SECOND transient oneshot, added by the config change
  # under test. Its presence live (svcs shows site/solnix-switch-witness online)
  # after `switch-to-configuration switch <newtop>` — with no reboot — is the
  # proof that the live SMF reconcile (svccfg import + svcadm) took effect.
  # Toggle via SOLNIX_WITNESS at eval; enabled by default so the built toplevel
  # carries it. Harmless if it stays (transient oneshot, no port, proto tools).
  smf.services.solnix-switch-witness = {
    enable = true;
    category = "site";
    description = "solnix T2.5 live-switch witness oneshot";
    model = "transient";
    requires = [ "svc:/system/filesystem/local:default" ];
    start.exec = "/usr/bin/echo solnix switch-to-configuration live-switch witness online";
    start.timeoutSeconds = 30;
    stop.exec = ":true";
  };

  # Networking + users are now declarative (T2.9, above). Remaining config-
  # surface (filesystems, more services) grows as those modules land.

  # Binary cache: pull prebuilt pkgs.illumos.* / image closures from solnix.io
  # instead of rebuilding (see .kiro/steering/dev-environment.md + docs/cache.md).
  # The cache is the solnix-cache bucket on solnix.io's S3-compatible endpoint,
  # served path-style over plain HTTPS (no credentials needed for reads) as a
  # standard Nix binary cache: nix-cache-info + <hash>.narinfo + nar/*.nar.xz.
  # Signed with cache.solnix.io-1 (secret in secrets/cache-signing.yaml, sops).
  # Publish side: scripts/oi-cache-publish.sh. Verified: T2.3 gate fetched the
  # system-path closure through this URL into a fresh store with require-sigs.
  # Read endpoint: the durable public cache cache.solnix.io (Cloudflare -> B2),
  # NixOS-style. Uploads go to the TRANSIENT s3.solnix.io inbox (rustfs); a
  # b2-mirror reconciler drains the inbox to B2 (~10min) then deletes from the
  # inbox -- so package objects correctly vanish from s3.solnix.io and live
  # permanently at cache.solnix.io. Consumers read cache.solnix.io ONLY.
  # Intel AX2xx wireless. The installer opts in to Intel's proprietary firmware
  # by default: this laptop class has no ethernet jack, so refusing the blob
  # means the machine cannot be installed over the network at all.
  #
  # ⚠️ The DRIVER is not finished. Claim ladder (src/ports/wifi/iwx/STATUS.md):
  # the mbuf/mlist layers compile + link and the net80211 802.11 layer now
  # compiles (18/18 files, 0 errors) and partial-links (ld -r), but the full iwx
  # module still does NOT link (122 undefined: net80211 GLDv3/stack adapters +
  # shim decls), does NOT load, and does NOT attach. So nothing associates yet.
  #
  # Enabling this STAGES the firmware blobs into the closure so they are present
  # the moment the driver reaches load+attach. It does NOT make wifi work today;
  # USB ethernet (ASIX AX88772 -> axf) remains the working answer. Staged (not
  # false-working) so the image already carries what a loadable driver needs.
  #
  # OFF in the base: pkgs/illumos/iwx-firmware.nix is a nixpkgs stdenvNoCC
  # derivation with `hash = lib.fakeHash`, so it cannot evaluate on the illumos
  # build host (measured: "attribute 'callPackage' missing") nor fetch anywhere.
  # A config for that laptop enables it once the derivation is real.
  hardware.wirelessIwx = {
    enable = lib.mkDefault false;
    allowUnfreeFirmware = true;
  };
}
