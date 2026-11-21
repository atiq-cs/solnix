# pkgs.solnix.nouveau-firmware -- the NVIDIA firmware Linux nouveau loads for a
# GA102 (the EC2 g5's A10G) and a GA103 (the X1E's RTX 3080 Ti, which nouveau
# boots through the ga102 GSP code), from linux-firmware.
#
# Source: git.kernel.org firmware/linux-firmware tag 20261019 (commit
# a2dcb924f0897368b0b4f305cbf9808cdda90ce0), one fixed-output fetch per file,
# each pinned by its sha256 (measured on a workstation 2026-11-19).  WHENCE lists every
# file under "Licence: Redistributable. See LICENCE.nvidia for details"
# (SPDX LicenseRef-LICENCE.nvidia); the licence text ships next to the blobs.
#
# Unfree for the binary cache: built only when acceptFirmwareLicense is true,
# and never a queue job or a published recipe (an evaluation without the
# opt-in throws).
#
# The set: the GA102 ACR, GR, NVDEC and SEC2 images (13 files) and the r570 GSP
# set nouveau tries first (nvkm/subdev/gsp/ga102.c): bootloader, booter_load,
# booter_unload and gsp-570.144 (61 MB).  Not the r535 fallback set: 570.144 is
# what nouveau picks when present.
#
# Layout: obsd-compat's loadfirmware(name) opens firmware(9F) "drm/<name>"
# (obsd_kern.c), so request_firmware("nvidia/ga102/gsp/gsp-570.144.bin") reads
# /kernel/firmware/drm/nvidia/ga102/gsp/gsp-570.144.bin, and the ga103 names
# are links to the ga102 files, as linux-firmware's own.
#
# OUTPUT: $out/kernel/firmware/drm/nvidia/{ga102,ga103}/..., $out/kernel/firmware/drm/LICENCE.nvidia
{ acceptFirmwareLicense ? false
, system ? "x86_64-solaris"
}:

let
  rev = "20261019";
  base = "https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain";
  fetch = path: sha256: import <nix/fetchurl.nix> {
    url = "${base}/${path}?h=${rev}";
    name = builtins.replaceStrings [ "/" ] [ "-" ] path;
    inherit sha256;
  };
  ga102 = {
    "acr/ucode_ahesasc.bin"         = "ca69d947ccfa5d29e45e54825d0b6e9a41c591ad83784519568eb2eda94daa0e";
    "acr/ucode_asb.bin"             = "27ee1438ff9eb11b8ade47afdebcecaa135c3e52e98e164b3820d7de0ecc2666";
    "acr/ucode_unload.bin"          = "ef413c92a1cfbe645c4ab2e8130df79e7d778999a58994d5a5303e380996256b";
    "gr/fecs_bl.bin"                = "b1153ed2bb2c7b3b19a2299d6f9fda5715b8b2833389ef07f8f268c41f904233";
    "gr/fecs_sig.bin"               = "ecb366986095eeb5f7326bfa21397b40991d0615e80cdbef7bb63691da93bcfc";
    "gr/gpccs_bl.bin"               = "aa2ad555bc8c88396b3bcc6cec9644ecd5b114c4b974b8f887f572da3287b22f";
    "gr/gpccs_sig.bin"              = "c298ede1d14a589e64760e6723bf826e00592a6d235b48422dc45f45cac390c8";
    "gr/NET_img.bin"                = "56b3b302589b9e3bbb7d6ac8f5e36840e4297773c3900779c27c0505c1e605d5";
    "nvdec/scrubber.bin"            = "abb38039f8195852a912fca64b2e2c97c17fa71197d57166190f0081d717afbd";
    "sec2/desc.bin"                 = "1fd6fd67dc81d975cb7b129e2a405f61009a6665b8faf747aeb1bfc5c1223701";
    "sec2/hs_bl_sig.bin"            = "1e24000c438e12a85558aaab86e514f814bdd89a4ee294dd3425eb27a32ab436";
    "sec2/image.bin"                = "e103b57312fdfc9a8b6a9f67f8389b7da0f214a5c478c2898e3fb434bde54dce";
    "sec2/sig.bin"                  = "d2485ddbdaeca1f9a4cd4a49fc2bf19f4331f47a1f86d1b97cb9cf18c6407fe6";
    "gsp/bootloader-570.144.bin"    = "82428f532240727e95bb3083fbaaba9b2cc7b937314323f2d546ce7245f27fad";
    "gsp/booter_load-570.144.bin"   = "4497e3eff7e95c774b8a569d17b27c08c9650158d10b229d2be81cdcad9a085b";
    "gsp/booter_unload-570.144.bin" = "8e63db5b78d7d3e349f20a2d11099c3d7109081393cb09ffc0a28133324ae009";
    "gsp/gsp-570.144.bin"           = "a8c3ebeed280323aedb51c061f321e73379cce7a9ae643a33dd03915df027f7f";
  };
  files = builtins.attrNames ga102;
  licence = fetch "LICENSES/LICENCE.nvidia" "bc5225a57f49c5249dcf238e4ae6437811677a2a8a7f579c3d839e058653ee44";
in
if !acceptFirmwareLicense then
  throw "nouveau-firmware: NVIDIA's firmware is unfree (LICENCE.nvidia); build it with acceptFirmwareLicense = true"
else derivation {
  name = "nouveau-firmware-${rev}";
  inherit system licence;
  builder = "/usr/bin/bash";
  PATH = "/usr/bin";
  names = builtins.concatStringsSep " " files;
  blobs = map (f: fetch "nvidia/ga102/${f}" ga102.${f}) files;
  args = [ "-c" ''
    set -eu
    d=$out/kernel/firmware/drm
    set -- $blobs
    for f in $names; do
      mkdir -p "$d/nvidia/ga102/$(dirname "$f")"
      cp "$1" "$d/nvidia/ga102/$f"
      chmod 0444 "$d/nvidia/ga102/$f"
      shift
    done
    [ $# -eq 0 ] || { echo "FATAL: $# blobs left over" >&2; exit 1; }
    # GA103 as linux-firmware: gsp/ is one directory link; acr, nvdec and sec2 are file links.
    # gr/ is GA103's own (WHENCE "File: nvidia/ga103/gr/..."), not in this set: GSP-RM loads GR itself.
    mkdir -p "$d/nvidia/ga103/acr" "$d/nvidia/ga103/nvdec" "$d/nvidia/ga103/sec2"
    ln -s ../ga102/gsp "$d/nvidia/ga103/gsp"
    for f in acr/ucode_ahesasc.bin acr/ucode_asb.bin acr/ucode_unload.bin nvdec/scrubber.bin \
             sec2/desc.bin sec2/hs_bl_sig.bin sec2/image.bin sec2/sig.bin; do
      ln -s "../../ga102/$f" "$d/nvidia/ga103/$f"
    done
    cp "$licence" "$d/LICENCE.nvidia"
    chmod 0444 "$d/LICENCE.nvidia"
    [ -s "$d/nvidia/ga103/gsp/gsp-570.144.bin" ] || { echo "FATAL: ga103 gsp link" >&2; exit 1; }
  '' ];
}
