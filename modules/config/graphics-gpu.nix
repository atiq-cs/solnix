# GPU kernel drivers: the Intel iGPU (i915, the OpenBSD inteldrm port) and the
# NVIDIA open modules (nvidia, nvidia_modeset, nvidia_i2c).
#
#   hardware.graphics.onMedia            installer media: i915 and the three
#       nvidia modules in the kernel tree, each with a name_to_major line and
#       (i915, nvidia, nvidia_modeset) a minor_perm line, but NO driver_aliases
#       line, so nothing binds at boot. The Iris Xe stays on vgatext (the boot
#       console) and the dGPU stays unbound. See docs/x1e-gpu-runtime-bind.md.
#       NVIDIA's GSP firmware (unfree) is laid in only with
#       hardware.graphics.nvidia.acceptFirmwareLicense.
#   hardware.graphics.i915.attachAtBoot  installed system: also lay the i915
#       module and bind it at boot to pkgs.solnix.i915Aliases (Alder Lake-P
#       8086:46a6, Coffee Lake-H 8086:3e9b), as hardware.wirelessIwm.
#       attachAtBoot does for iwm. This is stage 1 of
#       src/drm-port/i915/STAGED-ATTACH-PLAN.md: the driver takes the console
#       over gfxp_fb and creates card0/renderD128, and the OpenBSD inteldrm
#       modeset runs only on the first open of those nodes.
#   hardware.graphics.nvidia.attachAtBoot  installed system: bind nvidia to
#       the RTX 3080 Ti (10de:2420) and bring it up after the dump device, under
#       a thermal guard (site/solnix-nvidia, in ./wireless-iwx.nix). Boot-once
#       BEs only, for now: docs/x1e-gpu-runtime-bind.md section D.
#   hardware.graphics.nvidia.driver  which driver a BE binds to the dGPU: one
#       per BE, never both (their GSP firmware and GPU state differ). "none"
#       (the default) keeps today's choice, nvidia.attachAtBoot. "nouveau"
#       binds Linux nouveau (NVK's kernel driver) under the same thermal guard.
#
# The driver DB and kernel tree are rendered together with the wifi drivers'
# in modules/config/wireless-iwx.nix (one place renders the final
# system.build.driversDb / kernelTree); this file holds the options.
{ config, lib, pkgs, ... }:
let
  cfg = config.hardware.graphics;
in
{
  options.hardware.graphics = {
    onMedia = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Put the i915 and NVIDIA open kernel modules into the kernel tree, each
        with a major number and minor_perm entry but no driver_aliases line,
        so none of them attaches at boot. For installer media: the modules are
        there for a supervised load test (modload/modinfo/modunload) without
        risking a boot-time attach of a driver that has never run on that
        silicon. NVIDIA's GSP firmware is added only with
        hardware.graphics.nvidia.acceptFirmwareLicense.
      '';
    };
    i915.attachAtBoot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Bind the i915 driver at boot: render name_to_major / minor_perm and a
        driver_aliases line for each of pkgs.solnix.i915Aliases, and lay
        kernel/drv/amd64/i915 (pkgs.solnix.i915-driver) into the BE kernel
        tree. Defaults to false: the driver has not attached on hardware yet.
        Enable it only in a boot-once BE (beadm activate -t), with the deadman
        and a dump device armed, per docs/x1e-gpu-runtime-bind.md stage B.
      '';
    };
    i915.acceptFirmwareLicense = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Lay Intel's i915 firmware (pkgs/illumos/i915-firmware.nix: Alder Lake-P
        DMC, GuC and HuC, kernel/firmware/drm/i915/) next to the i915 module.
        Without it the iGPU modesets but has no display power management (DMC)
        and no GuC/HuC. The firmware is unfree, redistributable under
        linux-firmware's LICENSE.i915, which is installed next to the blobs.
        Takes effect with hardware.graphics.i915.attachAtBoot or onMedia.
      '';
    };
    nvidia.onMedia = lib.mkOption {
      type = lib.types.bool;
      default = cfg.onMedia;
      defaultText = lib.literalExpression "config.hardware.graphics.onMedia";
      description = ''
        With hardware.graphics.onMedia, also lay the three NVIDIA open modules
        (unbound) into the media's kernel tree. Off in configurations/installer.nix:
        the modules build only with OpenIndiana's gcc 14 (-msave-args), and they
        never attached from the media (no alias, no GSP firmware). An installed
        system enables them with hardware.graphics.nvidia.attachAtBoot.
      '';
    };
    nvidia.acceptFirmwareLicense = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Lay NVIDIA's GSP firmware (pkgs/illumos/nvidia-gsp-firmware.nix,
        kernel/firmware/nvidia/615.71.09/) next to the nvidia modules. Turing
        and newer GPUs do not run without it. The firmware is unfree,
        redistributable for open-source kernels under the NVIDIA Driver License
        Agreement, which is installed next to the blobs. Takes effect with
        hardware.graphics.onMedia or hardware.graphics.nvidia.attachAtBoot.
      '';
    };
    nvidia.attachAtBoot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Bind the nvidia open module to the X1E's RTX 3080 Ti (pkgs.solnix.
        nvidiaAliases) at boot and bring the GPU up once the dump device is
        armed. Lays the three nvidia modules, nvidia.conf (the /dev/nvidiactl
        pseudo node, NVreg_GpuInitOnProbe=0) and the GSP firmware (under
        usr/kernel/firmware, out of the boot_archive), opts tzmon out of its
        boot-time dGPU power-off (solnix-dgpu-off=0; not with nvidia.rtd3,
        which attaches to the GPU tzmon powered off). A powered dGPU no
        driver manages overheats this laptop (53 to 94 C in ten minutes, then
        the EC cuts power), so site/solnix-nvidia-guard samples the EC's dGPU
        sensor from early boot and reboots at nvidia.maxTempC. After it and
        system/dumpadm, site/solnix-nvidia attaches nvidia and holds
        /dev/nvidia0 open, whose first open runs RmInitAdapter and boots the
        GSP. Use it only in a boot-once BE (beadm activate -t), so that
        reboot lands in a BE without it, where tzmon powers the GPU off.
        nvidia_modeset and nvidia_i2c are laid but not attached. Needs
        nvidia.acceptFirmwareLicense.
      '';
    };
    nvidia.driver = lib.mkOption {
      type = lib.types.enum [ "none" "nouveau" ];
      default = "none";
      description = ''
        The open-source driver choice for the dGPU, one per BE. "none" (the
        default) changes nothing: the GPU is bound only by
        nvidia.attachAtBoot (NVIDIA's open modules) or not at all. "nouveau"
        selects Linux nouveau on the drm core i915 runs on
        (pkgs.solnix.nouveau-driver, src/drm-port/nouveau), the kernel driver
        NVK (Mesa's Vulkan driver) and Zink run on; it excludes
        nvidia.attachAtBoot. The BE lays the module, nouveau.conf
        (/dev/dri/card1 and renderD129, i915 keeps card0; runtime power-off;
        the attach right after the console is up), linux-firmware's GA102 and
        GA103 images (under usr/kernel, out of the boot archive) and the EC
        sensor module, binds nouveau to nvidia.aliases, and opts tzmon out of
        its boot-time dGPU power-off. nouveau parks the GPU in PCI D3hot from
        its attach until a program uses card1 or renderD129, and again 5 s
        after the last one lets go; opening a node alone (a device scan) does
        not wake it. site/solnix-nvidia-guard runs as with nvidia, judging
        "managed" by kstat nouveau:0:gsp:managed and finding the GPU's
        clients on those two nodes. COSMIC is kept to card0, and nvrun runs a
        Vulkan or GL program on the dGPU. Needs nvidia.acceptFirmwareLicense.
        Keep it to a boot-once BE until it has run on the X1E.
      '';
    };
    nvidia.aliases = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = pkgs.solnix.nvidiaAliases;
      defaultText = lib.literalExpression "pkgs.solnix.nvidiaAliases";
      example = [ "pciex10de,2237" ];
      description = ''
        The driver_aliases the dGPU's driver (nvidia.attachAtBoot or
        nvidia.driver = "nouveau") binds to. The default is the X1E's RTX
        3080 Ti Laptop GPU (GA103, 10de:2420); an EC2 g5 test host names its
        A10G (pciex10de,2237).
      '';
    };
    nvidia.rtd3 = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Runtime D3cold, coarse (NVIDIA's NVreg_DynamicPowerManagement=1): the
        nvidia module powers the dGPU off (D3hot, then the root port's ACPI
        _PR3 power resource off) as soon as the last client has closed it and RM
        has shut the GPU down (as Linux does: a powered GPU with RM down is
        unmanaged and heats), and on
        again at the next open. Without it an attached GPU idles in D0. The
        thermal guard accepts the missing reading of a GPU that is off only
        when both the power resource and the GPU's power GPIO say off. The
        GPU's HDMI audio function is offlined before the first power-off.
        tzmon keeps its boot-time dGPU power-off (no solnix-dgpu-off=0), so
        the GPU is off from about 2 s after the kernel banner, and the guard
        reboots if it is not off at its first sample. site/solnix-nvidia
        then attaches nvidia to it (the cold attach: power on, restore and
        verify the BIOS's BAR and Resizable BAR layout, online; any
        mismatch leaves it off and nvidia detached).
        site/solnix-nvidia probes the GPU once and lets it go instead of
        holding it open. Needs nvidia.attachAtBoot. Measured only on the X1E's
        RTX 3080 Ti; keep it to a boot-once BE until it is.
      '';
    };
    nvidia.pr3 = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        The nouveau analog of nvidia.rtd3: D3cold through the root port's ACPI
        _PR3, with a deliberate cold attach. It applies only with
        nvidia.driver = "nouveau". With it set, the BE renders nouveau.conf
        pr3=1 (nouveau uses _PR3 for D3cold and, after the cold attach, parks
        the GPU back to D3cold until the first card/renderD open) and KEEPS
        tzmon's boot-time dGPU power-off (no solnix-dgpu-off=0), so the GPU is
        off from about 2 s after the kernel banner with no powered-unmanaged
        boot window and no bind race. site/solnix-nouveau-up then opens the
        root-only minor /devices/pseudo/nouveau@0:nouveau-poweron once the
        thermal guard is sampling; that open runs the cold attach (power on,
        restore and verify the BARs, online the GPU node), so nouveau binds.
        The cold attach returns the GPU to the cold state on any failure, so a
        failed power-on never leaves it half-powered, and the open is
        idempotent. site/solnix-nvidia-guard's first sample expects the GPU
        off (as with nvidia.rtd3). Without it a nouveau BE opts tzmon out of
        its boot cut and nouveau parks the GPU in D3hot (the slot stays
        powered); that is the design docs/nvamp1-lixi-tzmon-boot-attach-root-cause.md
        found failed on lixi. Default off; measured only on the X1E's RTX 3080
        Ti, so keep it to a boot-once BE until it has run there. Needs
        nvidia.driver = "nouveau".
      '';
    };
    nvidia.nouveauDisplay = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Render nouveau.conf with modeset=1 (full KMS) instead of the default
        modeset=2 (headless), so nouveau brings up the dGPU's display engine
        (dispnv50: connectors, CRTCs, HPD, EDID) and can drive the dGPU's own
        HDMI/DP port.  Default false: every existing BE keeps modeset=2, the
        render node and NVK accel with no display engine, since the dGPU drives
        no panel on these laptops.  Set it only to build a supervised
        display-test BE for the dGPU's native HDMI port
        (docs/lixi-dgpu-hdmi-probe.md): with it, modetest -D /dev/dri/card1 -c
        lists the HDMI connector and its EDID, and modetest -s lights it.

        SAFETY: the display engine has not run on the GA10x on this hardware,
        and initialising it for an unwired or mis-probed output is a modeset
        that can hang the boot (the nouveau.conf comment).  So a BE with this
        set MUST be boot-once (beadm activate -t): if modeset=1 hangs the boot,
        a power-cycle auto-reverts to the known-good default BE.  Never make it
        a permanent BE or the default until it has booted cleanly on the
        hardware.  Applies only with nvidia.driver = "nouveau".
      '';
    };
    nvidia.modeset = lib.mkOption {
      type = lib.types.bool;
      default = cfg.nvidia.drm;
      defaultText = lib.literalExpression "config.hardware.graphics.nvidia.drm";
      description = ''
        nvidia_modeset (NVKMS): lays nvidia_modeset.conf, and site/solnix-nvidia
        configures /dev/nvidia-modeset after its guarded probe (nvidia_modeset
        refuses to load before RM is up). Loading it allocates no GPU; an
        NVKMS client (nvidia-drm, a probe of /dev/nvidia-modeset) does, for as
        long as it is open. Built only; it has not run on hardware. Keep it to
        a boot-once BE. Needs nvidia.attachAtBoot; nvidia.drm turns it on.
      '';
    };
    nvidia.drm = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        nvidia-drm (pkgs.solnix.nvidia-drm-driver, MIT): NVIDIA's DRM driver
        over the OpenBSD drm layer i915 runs on, on top of nvidia_modeset
        (NVKMS). Lays kernel/drv/amd64/nvidia_drm, nvidia_drm.conf and
        nvidia_modeset.conf. After its guarded probe, site/solnix-nvidia
        configures nvidia_modeset (/dev/nvidia-modeset) and starts nvidia-drm,
        which makes /dev/dri/card1 and /dev/dri/renderD129 (i915 keeps card0).
        nvidia-drm asks NVKMS for the GPU only while a card1/renderD129 file or
        a buffer from one is open, so with nvidia.rtd3 an unused dGPU still
        powers off. Both nodes open for root only (seatd, pfexec modetest):
        libdrm's device scan opens every node it may, and each open would
        power the dGPU. COSMIC is kept to card0
        (services.desktopManager.cosmic.drmAllowDevices), and libdrm's
        modetest is installed for a test pattern on the NVIDIA ports. card1's
        buffers export and import as dma-buf fds on card1 itself; not done yet:
        PRIME with i915, fbdev. Connectors read disconnected until the first
        open. It has not run on hardware. Keep it to a boot-once BE. Needs
        nvidia.attachAtBoot.
      '';
    };
    nvidia.extendDesktop = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Extend the COSMIC desktop to monitors on the NVIDIA ports: the
        session's cosmic-comp may open card1 as well as card0
        (COSMIC_DRM_ALLOW_DEVICES=card0,card1); the login screen stays on
        card0. COSMIC still renders on the Intel GPU, and smithay copies each
        frame for card1 through the CPU, because card1's GBM is Mesa's
        kms_swrast and cross-driver PRIME is not ported. The session opens
        card1 at login, which powers the dGPU until logout, monitor or not.
        Takes effect at the first login on a system built with it. Needs
        nvidia.drm.
      '';
    };
    nvidia.extendDesktopNouveau = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        The nouveau analog of nvidia.extendDesktop: extend the COSMIC desktop
        onto a monitor on the dGPU's own HDMI/DP port, with the dGPU rendering
        and scanning out that head itself (mode d of
        docs/design-hybrid-graphics.md).  The session's cosmic-comp may open
        card1 (nouveau) as well as card0
        (COSMIC_DRM_ALLOW_DEVICES=card0,card1); the login screen stays on
        card0.  Unlike the proprietary nvidia.extendDesktop, nothing is copied
        through the CPU: cosmic-comp gives card1's output a target_node of
        card1, so it renders that head's framebuffer on nouveau and nouveau
        scans it out on its own port (src/backend/kms/surface/mod.rs
        render_node_for_output).  The internal eDP panel stays rendered and
        scanned out on card0/i915, unchanged.  The cross-driver
        i915-export -> nouveau-import bridge is NOT used for this head and is
        not ported; a window moved from the internal panel onto the external
        head is the one case that would exercise a cross-node import, so the
        first supervised demo is a native or mirrored external desktop.

        The session opens card1 at login, which wakes the dGPU and holds it
        for the length of the session (an open card1 client blocks nouveau's
        idle park), so the dGPU is continuously powered and GSP-managed while
        the session runs, not parked on idle.  The thermal guard
        (site/solnix-nvidia-guard) stays armed with its SIGSTOP/kill/reboot
        ladder.

        SAFETY: a continuously-busy dGPU under desktop-render load is the
        unproven thermal case (docs/design-hybrid-graphics.md section 2), so
        this is OFF by default and is a supervised, boot-once bring-up, not a
        daily-driver switch.  Needs nvidia.driver = "nouveau" and
        nvidia.nouveauDisplay (card1 has no display engine without it).
      '';
    };
    nvidia.uvm = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        nvidia_uvm (pkgs.solnix.nvidiaOssCudaModules, CUDA Unified Memory):
        lays kernel/drv/amd64/nvidia_uvm and nvidia_uvm.conf, and
        site/solnix-nvidia-uvm runs devfsadm -i nvidia_uvm once
        site/solnix-nvidia has started, which loads it and makes
        /dev/nvidia-uvm and /dev/nvidia-uvm-tools (0666, as nvidia's own
        nodes). CUDA-style clients that drive the GPU through RM and UVM
        ioctls need it (pkgs.solnix.tinygrad). Loading it opens no GPU. Needs
        nvidia.attachAtBoot. Measured on an EC2 A10G only; keep it to a
        boot-once BE.
      '';
    };
    nvidia.maxTempC = lib.mkOption {
      type = lib.types.int;
      default = 80;
      description = ''
        The dGPU temperature (C) at which site/solnix-nvidia-guard reboots
        while the GPU is powered with no RM managing it and its reading is not
        falling; a warm reading alone does not reboot. While RM manages it (with rtd3:
        kstat nvidia:0:rtd3:rm_up, nvidia-oss patches/0005) RM throttles, as on
        Linux; the guard stops the GPU's clients (SIGSTOP) at 88 C, resumes
        them at 82 C, kills them at 91 C, and reboots only at its last-resort
        93 C. The sensor is the EC's GPUT (kstat dgputemp:0:ec:gput_C), the
        one that read 92-94 C before the EC cut power; it is sampled every
        second from early boot. A sensor that stays unreadable with the GPU
        powered counts as too hot once 30 s have passed and the GPU may be
        hot (no reading since it came on, or the last one plus 1 C per 15 s
        reaches this limit).
      '';
    };
  };
  config.assertions = [{
    assertion = !cfg.nvidia.acceptFirmwareLicense || (cfg.onMedia && cfg.nvidia.onMedia) || cfg.nvidia.attachAtBoot
      || cfg.nvidia.driver == "nouveau";
    message = ''
      hardware.graphics.nvidia.acceptFirmwareLicense lays NVIDIA's GSP firmware
      next to the nvidia modules or nouveau, which only hardware.graphics.onMedia,
      hardware.graphics.nvidia.attachAtBoot or nvidia.driver = "nouveau" ships.
    '';
  } {
    assertion = !cfg.nvidia.rtd3 || cfg.nvidia.attachAtBoot;
    message = ''
      hardware.graphics.nvidia.rtd3 is runtime power management of the bound
      nvidia driver: it needs hardware.graphics.nvidia.attachAtBoot.
    '';
  } {
    assertion = !cfg.nvidia.attachAtBoot || cfg.nvidia.acceptFirmwareLicense;
    message = ''
      hardware.graphics.nvidia.attachAtBoot needs NVIDIA's GSP firmware: the
      GA103 does not initialise without it. Set
      hardware.graphics.nvidia.acceptFirmwareLicense = true to accept the
      NVIDIA Driver License Agreement.
    '';
  } {
    assertion = !(cfg.nvidia.drm || cfg.nvidia.modeset) || cfg.nvidia.attachAtBoot;
    message = ''
      hardware.graphics.nvidia.modeset and .drm run on the bound nvidia driver
      and its RM: they need hardware.graphics.nvidia.attachAtBoot.
    '';
  } {
    assertion = !cfg.nvidia.extendDesktop || cfg.nvidia.drm;
    message = ''
      hardware.graphics.nvidia.extendDesktop lets COSMIC use card1, which
      nvidia-drm makes: it needs hardware.graphics.nvidia.drm.
    '';
  } {
    assertion = !cfg.nvidia.extendDesktopNouveau || (cfg.nvidia.driver == "nouveau" && cfg.nvidia.nouveauDisplay);
    message = ''
      hardware.graphics.nvidia.extendDesktopNouveau drives a monitor on the
      dGPU's own HDMI/DP port under nouveau: it needs
      hardware.graphics.nvidia.driver = "nouveau" and
      hardware.graphics.nvidia.nouveauDisplay (the display engine that
      enumerates card1's connectors; modeset=2 is headless).
    '';
  } {
    assertion = !(cfg.nvidia.extendDesktop && cfg.nvidia.extendDesktopNouveau);
    message = ''
      hardware.graphics.nvidia.extendDesktop (the proprietary CPU-copy path)
      and hardware.graphics.nvidia.extendDesktopNouveau (the nouveau native
      path) are the two driver-specific ways to add card1 as a COSMIC output;
      a BE binds one dGPU driver, so set at most one.
    '';
  } {
    assertion = !cfg.nvidia.drm || cfg.nvidia.modeset;
    message = ''
      hardware.graphics.nvidia.drm drives the display through nvidia_modeset:
      it needs hardware.graphics.nvidia.modeset (its default follows drm).
    '';
  } {
    assertion = !(cfg.nvidia.driver == "nouveau" && cfg.nvidia.attachAtBoot);
    message = ''
      hardware.graphics.nvidia.driver = "nouveau" and
      hardware.graphics.nvidia.attachAtBoot bind two drivers to one GPU: a BE
      binds exactly one.
    '';
  } {
    assertion = cfg.nvidia.driver != "nouveau" || cfg.nvidia.acceptFirmwareLicense;
    message = ''
      hardware.graphics.nvidia.driver = "nouveau" needs NVIDIA's GSP-RM firmware
      (linux-firmware's LICENCE.nvidia): nouveau does not drive a GA10x
      without it. Set hardware.graphics.nvidia.acceptFirmwareLicense = true.
    '';
  } {
    assertion = cfg.nvidia.driver != "nouveau" || !(cfg.nvidia.rtd3 || cfg.nvidia.modeset || cfg.nvidia.drm || cfg.onMedia);
    message = ''
      hardware.graphics.nvidia.rtd3, .modeset and .drm are the nvidia driver's,
      and onMedia lays the nvidia modules: none goes with nvidia.driver = "nouveau".
    '';
  } {
    assertion = !(cfg.nvidia.attachAtBoot && cfg.onMedia);
    message = "hardware.graphics.nvidia.attachAtBoot is for an installed system, not installer media (onMedia).";
  } {
    assertion = !cfg.nvidia.uvm || cfg.nvidia.attachAtBoot;
    message = ''
      hardware.graphics.nvidia.uvm lays nvidia_uvm, which runs on the bound
      nvidia driver: it needs hardware.graphics.nvidia.attachAtBoot.
    '';
  } {
    assertion = !cfg.nvidia.pr3 || cfg.nvidia.driver == "nouveau";
    message = ''
      hardware.graphics.nvidia.pr3 is the nouveau _PR3 cold-attach: it needs
      hardware.graphics.nvidia.driver = "nouveau". nvidia.rtd3 is the nvidia
      driver's equivalent.
    '';
  } {
    assertion = !cfg.nvidia.nouveauDisplay || cfg.nvidia.driver == "nouveau";
    message = ''
      hardware.graphics.nvidia.nouveauDisplay renders nouveau.conf modeset=1
      (full KMS): it needs hardware.graphics.nvidia.driver = "nouveau".
    '';
  }];
}
