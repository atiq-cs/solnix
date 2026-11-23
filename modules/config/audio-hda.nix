# hardware.audio.hdaIds -- bind the illumos HD Audio driver (audiohd) to controllers its stock aliases miss.
#
# audiohd binds by class (pciclass,0403 = HD Audio). Intel's newer PCH audio controllers report class 0x0401
# (multimedia audio) because they are SOF/cAVS DSPs whose host side still speaks plain HD Audio: the X1E5's Alder Lake-P
# controller (8086:51c8) is "pciclass,040100", so nothing binds it and /dev/sound stays empty (measured, cosmic8).
# Linux's snd_hda_intel drives the same controllers in legacy HDA mode by PCI id (dsp_driver=1); this is that.
# Each id is written as a driver_aliases line for audiohd in the BE's driver DB. No runtime update_drv: the bind
# takes effect on the next boot of that BE, so a boot-once BE is the way to try it.
{ config, lib, ... }:
{
  options.hardware.audio.hdaIds = lib.mkOption {
    type = lib.types.listOf (lib.types.strMatching "pci(ex)?[0-9a-f]{1,4},[0-9a-f]{1,4}");
    default = [ ];
    example = [ "pci8086,51c8" ];
    description = ''
      PCI ids (driver_aliases form, lower-case hex: "pci8086,51c8") of HD Audio controllers audiohd should
      bind in addition to its stock aliases. For Intel cAVS/SOF-class controllers that report PCI class 0x0401:
      audiohd drives their HDA link (the analog codec, HDMI) in legacy mode; DMIC arrays and I2S amplifiers
      behind the DSP stay unsupported.
    '';
  };
  options.hardware.audio.sofDmic.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      The audio DSP's digital microphones on Tiger Lake and Alder Lake controllers (the X1E5's 8086:51c8):
      audiohd from pkgs.solnix.kernelNdSof (scripts/patches/0018), the Sound Open Firmware image and DMIC
      topology from pkgs.solnix.sof-firmware, and audiohd.conf with sof-enable=1. audiohd then boots the DSP
      and adds the microphones as a second, capture-only audio device. Needs hardware.audio.hdaIds to bind
      audiohd to the controller. It has not recorded on hardware yet: keep it to a boot-once BE
      (sof-dmic-test.md under docs/hardware/, X1 Extreme Gen 5).
    '';
  };
  # The driver DB and kernel tree are rendered with the wifi/GPU/touchpad drivers in ./wireless-iwx.nix.
  config.assertions = [{
    assertion = !config.hardware.audio.sofDmic.enable || config.hardware.audio.hdaIds != [ ];
    message = "hardware.audio.sofDmic.enable runs in audiohd: set hardware.audio.hdaIds to bind it to the controller.";
  }];
}
