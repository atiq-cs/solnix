# Package metadata written by hand, for pnames ./packages.json does not cover (solnix's own programs, the
# illumos components, and the drivers), and corrections to generated entries.  Each field overrides the
# generated one; see ./default.nix.  Descriptions follow each recipe's header comment, licences its
# source tree: illumos-gate is CDDL-1.0, the OpenBSD-derived drivers ISC, solnix's own programs MIT.
{ licenses }:
let
  inherit (licenses) cddl isc mit bsd2 bsd2Patent bsd3 agpl3Plus ofl;
  gate = { homepage = "https://illumos.org"; license = cddl; };
  solnix = { homepage = "https://solnix.io"; license = mit; };
  cosmicApp = { license = licenses.gpl3Only; };
  gateLibs = gate // { description = "illumos libraries from the gate proto that a package links, with their NEEDED closure"; };
  # LLVM's licence as nixpkgs' llvmPackages give it: Apache-2.0 WITH LLVM-exception, plus NCSA.
  llvm = [ licenses.ncsa { licenseType = "exception"; operator = "WITH"; license = licenses.asl20; exception = licenses.llvm-exception; } ];
in
{
  # The illumos components: slices of the illumos-gate build (pkgs/illumos/slices.nix, default.nix).
  illumos-gate-proto = gate // { description = "The illumos-gate build proto: headers and link-time libraries"; };
  illumos-userland = gate // { description = "The illumos userland: the commands and libraries of the base system"; };
  illumos-kernel = gate // { description = "The illumos kernel and its modules"; };
  illumos-kernel-nd = gate // { description = "The non-debug illumos kernel, built from illumos-gate source"; };
  illumos-early = gate // { description = "The illumos early-boot slice: the shell, zfs and autopush the boot runs before /nix mounts"; };
  illumos-core-utils = gate // { description = "Core illumos utilities, sliced from the illumos-gate proto"; };
  illumos-oamuser = gate // { description = "illumos account administration: useradd, usermod, passwd and friends"; };
  illumos-halt = gate // { description = "illumos halt, reboot and poweroff"; };
  illumos-smf = gate // { description = "The illumos Service Management Facility: svcadm, svccfg, svcs and svc.startd"; };
  illumos-zfs = gate // { description = "ZFS on illumos: zpool, zfs and the boot-environment tools"; };
  illumos-libc-extra = gate // { description = "illumos libraries the libc slice does not carry (libthread, libkstat, libposix4)"; };
  illumos-stock-etc-var = gate // { description = "The illumos stock /etc and /var templates"; };
  illumos-world-man = gate // { description = "Manual pages of the illumos base system"; };
  illumos-vi = gate // { description = "The illumos vi, ex and view"; mainProgram = "vi"; };
  illumos-driver-db-iwm = gate // { description = "Driver database entries that bind iwm to the Intel AC 7260-9560"; };
  illumos-driver-db-iwm-unbound = gate // { description = "Driver database entries for iwm that bind no device at boot (installer media)"; };
  illumos-bhyve = { homepage = "https://illumos.org"; license = bsd2; description = "bhyve, the illumos hypervisor"; mainProgram = "bhyve"; };
  libc = gate // { description = "The illumos C library"; };
  rtld = gate // { description = "The illumos runtime linker, ld.so.1"; };
  ld = gate // { description = "The illumos link editor, usr/bin/ld"; };
  sys = gate // { description = "The illumos kernel: platform unix, genunix and the kernel module tree"; };
  base-tools = gate // { description = "illumos base tools: init, the SMF tools and the commands the boot runs"; };
  system-path = solnix // { description = "The minimal illumos world as one tree: /usr, /lib, /sbin, /kernel and /platform"; };

  # Drivers: OpenBSD drivers on illumos glue (ISC), Linux nouveau and NVIDIA's open modules (MIT).
  iwm-driver = { homepage = "https://solnix.io"; license = isc; description = "Intel AC 7260-9560 wireless driver (OpenBSD iwm and net80211)"; };
  iwx-driver = { homepage = "https://solnix.io"; license = isc; description = "Intel AX2xx wireless driver (OpenBSD iwx and net80211)"; };
  dmabuf-xtest = solnix // { description = "Test-only dma-buf importer pseudo-driver and nouveau PRIME export test"; };
  dmabuf-module = solnix // { description = "Shared dma-buf table for the illumos DRM drivers (PRIME between GPUs)"; };
  i915-driver = { homepage = "https://solnix.io"; license = mit; description = "Intel integrated GPU kernel module (OpenBSD inteldrm and drm)"; };
  touchpad-driver = {
    homepage = "https://solnix.io";
    license = isc;
    description = "I2C HID touchpad drivers dwiic and ihid (OpenBSD dwiic and ihidev)";
  };
  nouveau-driver = {
    homepage = "https://solnix.io";
    license = mit;
    description = "Linux nouveau, the NVIDIA GPU kernel module, on the OpenBSD drm core";
  };
  nvidia-drm-driver = solnix // { description = "DRM kernel module for NVIDIA GPUs on illumos"; };
  tphkey-driver = solnix // { description = "ThinkPad HKEY hotkeys as an evdev keyboard"; };
  dgputemp = solnix // { description = "The ThinkPad X1 Extreme's dGPU temperature as a kstat"; };
  wpa-pmk = solnix // { description = "Derive a WPA2 PMK from a passphrase and SSID"; };

  # solnix's own programs (src/, MIT).
  solnix-accounts = solnix // { description = "org.freedesktop.Accounts for COSMIC over illumos passwd, shadow and user_attr"; };
  solnix-nm = solnix // { description = "The org.freedesktop.NetworkManager D-Bus subset COSMIC calls, over illumos dladm and ipadm"; };
  solnix-power = solnix // { description = "org.freedesktop.UPower and PowerProfiles for COSMIC, over illumos acpi_drv kstats"; };
  solnix-timedate = solnix // { description = "org.freedesktop.timedate1 for COSMIC over the illumos zone files"; };
  solnix-login1 = solnix // { description = "The org.freedesktop.login1 subset COSMIC calls (suspend, power off, inhibitor locks, the lid), over illumos uadmin and acpi_drv"; };
  solnix-dockerd = solnix // { description = "A Docker Engine API subset over illumos zones"; };
  solnix-sandbox = solnix // {
    description = "Run a helper with a reduced privilege set: solnix's stand-in for bubblewrap";
    mainProgram = "solnix-sandbox-exec";
  };
  solnix-chvt = solnix // { description = "Show a virtual console, or print the active one"; mainProgram = "solnix-chvt"; };
  solnix-cputemp = solnix // { description = "Print the CPU package and hottest core temperature from the coretemp sensors"; };
  solnix-loudness = solnix // { description = "A loudness leveller and true-peak limiter LADSPA plugin for PipeWire"; };
  solnix-help = solnix // { description = "Open the solnix manual and man pages from the COSMIC desktop"; };
  solnix-torrent = {
    homepage = "https://solnix.io";
    license = bsd3;
    description = "The BitTorrent client the solnix cache proxy and seeder use (libtorrent-rasterbar)";
  };
  libfuse-solnix = solnix // { description = "The FUSE 3 low-level API over a loopback NFSv3 server, for illumos"; };
  libudev-solnix = solnix // { description = "The part of libudev libinput and COSMIC need, from /dev/input and devinfo"; };
  nvrun = solnix // { description = "Run a Vulkan app on the NVIDIA dGPU (nouveau and NVK) and show it in COSMIC"; };
  hcitest = { homepage = "https://solnix.io"; license = bsd2; description = "NetBSD's netbt HCI core in userland over ugen: unit up and inquiry"; };
  btintelfw = { homepage = "https://solnix.io"; license = bsd2; description = "Intel Bluetooth firmware loader over ugen (FreeBSD iwmbtfw)"; };

  # solnix build tools and bootstrap pieces.
  solnix-dev = solnix // { description = "A C/C++ toolchain for nix-shell and nix profile: the wrapped gcc, gas and GNU make"; };
  solnix-dev-full = solnix // { description = "solnix-dev plus pkg-config, enough to rebuild autotools, meson and cargo packages"; };
  solnix-seed-build-tools = solnix // { description = "The seed stage's build tools (GNU make, tar, grep, sed, gzip, xz, strip) as one tree"; };
  solnix-gtk-build-tools = solnix // { description = "The store build tools of the GTK stack's recipes"; };
  solnix-hostfix-tools = solnix // { description = "The store tools the cargo builders put first on PATH"; };
  solnix-a64-build-tools = solnix // { description = "The aarch64 stage0 build tools as one tree"; };
  illumos-build-tools = gate // { description = "illumos tools recipes run by name (awk, nm, ar, getconf), from the gate proto"; };
  cc-store-names = solnix // { description = "gcc, cc, g++ and c++ by name, for build scripts that call the compiler bare"; };
  sh-store = solnix // { description = "sh by name: the store bash"; };
  seed-tar-alias = solnix // { description = "GNU tar under the name gnutar"; };
  ld-reloc-order = gate // { description = "Checks that the gate's link editor orders output relocations the same on every host"; };
  rust-seed-stage = {
    homepage = "https://www.rust-lang.org";
    license = [ mit licenses.asl20 ];
    description = "The OpenIndiana rustc 1.97.1 tree that stage0 of solnix's Rust bootstrap starts from";
  };
  illumos-src-patched = gate // { description = "The illumos-gate kernel source (usr/src/uts, usr/src/common) with the kernel's patches applied, for out-of-tree modules"; };
  illumos-aarch64-gate-proto = gate // { description = "The aarch64 illumos-gate build proto: headers and link-time libraries"; };
  illumos-gate-hwdata = gate // { description = "The PCI and USB id databases from illumos-gate"; };
  # The aarch64 set's slices of gate libraries, each the NEEDED closure of a few roots a recipe links.
  illumos-gate-libs = gateLibs; illumos-gate-libs-home = gateLibs; illumos-gate-libs-dbus = gateLibs;
  illumos-gate-libs-fastfetch = gateLibs; illumos-gate-libs-iperf3 = gateLibs; illumos-gate-libs-lsof = gateLibs;
  illumos-gate-libs-pciaccess = gateLibs; illumos-gate-libs-redir = gateLibs; illumos-gate-libs-ruby = gateLibs;
  illumos-gate-libs-screen = gateLibs; illumos-gate-libs-ssh = gateLibs;
  hostname-f = solnix // { description = "hostname with -f (the name plus the DNS domain), for home-manager's flake lookup"; };
  libdrm-tests = {
    homepage = "https://gitlab.freedesktop.org/mesa/drm";
    license = mit;
    description = "libdrm's modetest, the KMS test-pattern tool";
  };
  tinymesa = {
    homepage = "https://github.com/tinygrad/tinymesa";
    license = mit;
    description = "NIR and NAK as one shared library, the shader compiler tinygrad's NV backend loads";
  };
  firefox-nightly = {
    homepage = "https://www.mozilla.org/firefox/channel/desktop/";
    license = licenses.mpl20;
    description = "Web browser built from the Firefox Nightly source tree";
  };
  llvm-clang = { homepage = "https://llvm.org"; license = llvm; description = "LLVM and clang, as the build-time libclang Firefox's bindgen needs"; };
  llvm-support-rtti = { homepage = "https://llvm.org"; license = llvm; description = "LLVM's Support library built with RTTI"; };
  nvidia-probe = solnix // { description = "The NVIDIA open modules' ioctl probe"; };
  cosmic-osk = cosmicApp // { description = "On-screen keyboard for the COSMIC desktop"; homepage = "https://github.com/pop-os/cosmic-osk"; };
  cosmic-viewer = cosmicApp // { description = "Image viewer for the COSMIC desktop"; homepage = "https://github.com/pop-os/cosmic-viewer"; };
  cosmic-ext-calendar = cosmicApp // {
    description = "Calendar for the COSMIC desktop (local ICS calendars)";
    homepage = "https://github.com/cosmic-utils/cosmic-ext-calendar";
  };
  cosmonaut-installer = cosmicApp // {
    description = "The solnix graphical installer (cosmonaut with solnix's install engine)";
    homepage = "https://github.com/RazorfinOS-org/cosmonaut-installer";
  };
  libgusb = { homepage = "https://github.com/hughsie/libgusb"; license = licenses.lgpl21Plus; description = "GObject wrapper for libusb1"; };
  emacs-pgtk = {
    description = "Extensible, customizable GNU text editor, with a GTK 3 window on Wayland";
    homepage = "https://www.gnu.org/software/emacs/";
    license = licenses.gpl3Plus;
    mainProgram = "emacs";
  };
  # nixpkgs' own entries give these no description.
  dbacl = { description = "Digramic Bayesian text classifier"; };
  adwaita-icon-theme = { description = "GNOME's default icon theme"; };
  bsdfetch = { homepage = "https://www.freebsd.org"; license = bsd3; description = "FreeBSD fetch(1) with libfetch(3): retrieve a file by URL"; };

  # mainProgram where no built output's bin/ listing was at hand, from the recipe's install step.
  chromium.mainProgram = "chromium";
  ungoogled-chromium.mainProgram = "ungoogled-chromium";
  markdownlint-cli.mainProgram = "markdownlint";
  bash-language-server.mainProgram = "bash-language-server";
  yaml-language-server.mainProgram = "yaml-language-server";
  evince.mainProgram = "evince";
  top-htop.mainProgram = "top";

  # Name matches the generator could not confirm, written out.
  nvi = { description = "Berkeley vi, multibyte (nvi2)"; homepage = "https://github.com/lichray/nvi2"; license = bsd3; mainProgram = "vi"; };
  db1 = {
    description = "Berkeley DB 1.85, the 4.4BSD database library";
    homepage = "https://packages.debian.org/source/sid/db1-compat";
    license = bsd3;
  };
  hylki = { description = "GTK 4 email client"; homepage = "https://github.com/hyprlab/hylki"; license = agpl3Plus; mainProgram = "hylki"; };
  noto-sans = { description = "Noto Sans, the Latin, Greek and Cyrillic sans-serif font"; homepage = "https://notofonts.github.io"; license = ofl; };
  noto-sans-mono = {
    description = "Noto Sans Mono, the Latin, Greek and Cyrillic monospaced font";
    homepage = "https://notofonts.github.io";
    license = ofl;
  };
  bhyve-firmware = {
    description = "UEFI firmware for bhyve guests (EDK II)";
    homepage = "https://github.com/illumos/uefi-edk2";
    license = bsd2Patent;
  };
}
