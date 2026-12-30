#!/usr/bin/env python3
"""ext-check.py: the extension gate's helper (extensions.sh).

Usage: ext-check.py probe <dir>             write the probe extension into <dir>
       ext-check.py external <profile> <crx>...
                                            install each CRX as home-manager does, through
                                            <profile>/External Extensions/<id>.json, and print
                                            "<id> mv<N> <sw|-> <name>" per CRX
       ext-check.py workers <port>          print "<type> <id>" for every extension worker or
                                            background page the browser's DevTools endpoint lists

A CRX3's extension id is the crx_id its header signs (components/crx_file/crx3.proto: CrxFileHeader field 10000,
signed_header_data, a SignedData whose field 1 is the 16-byte id), in hex with the digits 0-f spelled a-p, as
crx_file::id_util prints it.
"""

import json
import os
import sys
import urllib.request
import zipfile

# The probe: its service worker asks chrome.runtime.getPlatformInfo() at startup and logs the answer.  The browser
# writes an extension worker's console lines to its own log (--enable-logging=stderr), where extensions.sh looks.
PROBE = {
    "manifest.json": json.dumps({
        "manifest_version": 3,
        "name": "solnix gate probe",
        "version": "1.0",
        "background": {"service_worker": "sw.js"},
    }, indent=2) + "\n",
    "sw.js": """\
chrome.runtime.getPlatformInfo().then(
  (info) => console.log(`ext-probe platform os=${info.os} arch=${info.arch}`),
  (err) => console.log(`ext-probe platform error=${err}`));
""",
}

DIGITS = str.maketrans("0123456789abcdef", "abcdefghijklmnop")


def fields(buf):
    """Yield (field number, bytes) for each length-delimited field of a protobuf message; skip the others."""
    pos = 0
    while pos < len(buf):
        key, pos = varint(buf, pos)
        kind = key & 7
        if kind == 2:
            n, pos = varint(buf, pos)
            yield key >> 3, buf[pos:pos + n]
            pos += n
        elif kind == 0:
            _, pos = varint(buf, pos)
        elif kind in (1, 5):
            pos += 8 if kind == 1 else 4
        else:
            raise ValueError(f"protobuf wire type {kind}")


def varint(buf, pos):
    """Decode one protobuf varint at pos; return (value, next pos)."""
    value = shift = 0
    while True:
        b = buf[pos]
        pos += 1
        value |= (b & 0x7F) << shift
        shift += 7
        if not b & 0x80:
            return value, pos


def crx_id(path):
    """The extension id a CRX3 file's header signs."""
    with open(path, "rb") as f:
        head = f.read(12)
        if head[:4] != b"Cr24" or int.from_bytes(head[4:8], "little") != 3:
            raise SystemExit(f"FATAL: {path}: not a CRX3 file")
        header = f.read(int.from_bytes(head[8:12], "little"))
    for num, signed in fields(header):
        if num == 10000:
            for inner, value in fields(signed):
                if inner == 1 and len(value) == 16:
                    return value.hex().translate(DIGITS)
    raise SystemExit(f"FATAL: {path}: no crx_id in its header")


def probe(dest):
    """Write the probe extension into dest."""
    os.makedirs(dest, exist_ok=True)
    for name, text in PROBE.items():
        with open(os.path.join(dest, name), "w", encoding="utf-8") as f:
            f.write(text)


def external(profile, crxs):
    """Install each CRX through the profile's External Extensions directory; return one line per CRX.

    The JSON's version must equal the CRX manifest's, or Chromium skips the install, so it is read from the CRX.
    Note that zipfile reads a CRX3 as is: the signature header ahead of the zip is prepended data to it.
    """
    out = []
    ext_dir = os.path.join(profile, "External Extensions")
    os.makedirs(ext_dir, exist_ok=True)
    for crx in crxs:
        with zipfile.ZipFile(crx) as z:
            manifest = json.loads(z.read("manifest.json").decode("utf-8-sig"))
        eid = crx_id(crx)
        pref = {"external_crx": os.path.realpath(crx), "external_version": manifest["version"]}
        with open(os.path.join(ext_dir, eid + ".json"), "w", encoding="utf-8") as f:
            json.dump(pref, f)
        sw = "sw" if (manifest.get("background") or {}).get("service_worker") else "-"
        out.append(f"{eid} mv{manifest.get('manifest_version')} {sw} {manifest.get('name', '?')[:40]}")
    return out


def workers(port):
    """The extension workers and background pages the DevTools endpoint lists now."""
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=10) as r:
        targets = json.load(r)
    seen = []
    for t in targets:
        url = t.get("url", "")
        if url.startswith("chrome-extension://") and t.get("type") in ("service_worker", "background_page"):
            seen.append(f"{t['type']} {url.split('/')[2]}")
    return seen


def main(argv):
    if len(argv) >= 3 and argv[1] == "probe":
        probe(argv[2])
    elif len(argv) >= 4 and argv[1] == "external":
        print("\n".join(external(argv[2], argv[3:])))
    elif len(argv) == 3 and argv[1] == "workers":
        print("\n".join(workers(argv[2])))
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
