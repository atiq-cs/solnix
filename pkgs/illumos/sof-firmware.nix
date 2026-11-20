# Sound Open Firmware for the Alder Lake-P audio DSP (sof-adl.ri, Intel-signed)
# and the topology that describes its DMIC capture pipeline
# (sof-hda-generic-2ch.tplg), for audiohd's DSP path (src/ports/audio/sof:
# the topology parser and IPC3 builder that read these files).
#
# Licence: LICENCE.Intel is BSD-3-Clause plus a patent grant, and permits
# redistribution, so unlike ./iwx-firmware.nix there is no
# acceptFirmwareLicense gate. The licence ships beside the blobs.
#
# Which files: Linux's choice for ADL-P with a DMIC and an HDA codec, IPC3
# (sof-adl.ri + sof-hda-generic-2ch.tplg). These are the sof-bin v2.2.x files,
# byte-identical to sof-bin v2025.12.2 (= nixpkgs sof-firmware 2025.12.2), and
# their IPC3 ABI (3.23) is the one src/ports/audio/sof/include was copied for.
#
# Where they go: $out/kernel/firmware/audiohd/<name>, the firmload path for
# firmware_open("audiohd", name).
#
# Plain derivation + <nix/fetchurl.nix>, the ./ibt-firmware.nix pattern.
{ system ? "x86_64-solaris" }:

let
  rev = "fcd5ae85ead7ecd67ff199335b61fac825843ca0";
  base = "https://raw.githubusercontent.com/thesofproject/sof-bin/${rev}";
  fetch = path: sha256: import <nix/fetchurl.nix> { url = "${base}/${path}"; name = baseNameOf path; inherit sha256; };
  fw = fetch "v2.2.x/sof-v2.2/intel-signed/sof-adl.ri" "294e5a51b1d3fc4ceda57780927c2a2ec95bb5d23477f879a9fb648c6c01cb30";
  tplg = fetch "v2.2.x/sof-tplg-v2.2.1/sof-hda-generic-2ch.tplg" "7896ab52853e64d063f5e897011d200c2944732d75a96787667454fe2f443c53";
  licence = fetch "LICENCE.Intel" "80169325f69cf8288ff225b590ca4bf2e8e2a15759076616fae0bfe2610427c9";
in
derivation {
  name = "sof-firmware-2.2";
  inherit system fw tplg licence;
  builder = "/usr/bin/bash";
  PATH = "/usr/bin";
  args = [ "-c" ''
    set -eu
    d=$out/kernel/firmware/audiohd
    mkdir -p $d
    cp $fw $d/sof-adl.ri
    cp $tplg $d/sof-hda-generic-2ch.tplg
    cp $licence $d/sof-license
    chmod 0444 $d/*
  '' ];
}
