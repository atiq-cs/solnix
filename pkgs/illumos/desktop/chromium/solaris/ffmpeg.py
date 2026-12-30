#!/usr/bin/env python3
"""Generate the illumos FFmpeg configuration, as FreeBSD's port does for its own OS.

Chromium builds its bundled FFmpeg from a checked-in configure result per OS and CPU
(third_party/ffmpeg/chromium/config/<branding>/<os>/<arch>); the tree has none for illumos.  FreeBSD's port makes
one at build time with Chromium's own script (`build_ffmpeg.py freebsd x64 --config-only --branding=Chromium`),
so the configure flags stay the ones Chromium chose.  This does the same for "solaris": it teaches the script and
its host probe about illumos, runs the configure step only, and copies the result where GN looks for it.

Only the Chromium branding: proprietary codecs (H.264, AAC) stay off.  Run from the tree's root; PATH must have
clang, nasm and the usual shell tools.
"""

import os
import shutil
import subprocess
import sys

SCRIPTS = "media/ffmpeg/scripts"
OUT = "third_party/ffmpeg/chromium/config/Chromium/solaris/x64"


def sub(path, old, new):
    """Replace the first `old` in `path` with `new`; a no-op when `new` is already there."""
    s = open(path).read()
    if new in s:
        return
    assert old in s, (path, old[:60])
    open(path, "w").write(s.replace(old, new, 1))


def teach_scripts():
    """The script's host probe and target list, as FreeBSD's patch extends them for its own OS."""
    cfg = SCRIPTS + "/robo_lib/config.py"
    # Python names the illumos machine i86pc and the system SunOS.
    sub(cfg, 'platform.machine() == "amd64":',
        'platform.machine() == "amd64" or platform.machine() == "i86pc":')
    sub(cfg, '        elif platform.system() == "FreeBSD":\n',
        '        elif platform.system() == "SunOS":\n            self._host_operating_system = "solaris"\n'
        '        elif platform.system() == "FreeBSD":\n')
    bf = SCRIPTS + "/build_ffmpeg.py"
    sub(bf, "    'freebsd': ['x64', 'arm64', 'ia32'],\n",
        "    'freebsd': ['x64', 'arm64', 'ia32'],\n    'solaris': ['x64'],\n")
    sub(bf, "'all', 'openbsd', 'freebsd'):", "'all', 'openbsd', 'freebsd', 'solaris'):")
    # illumos has neither sysctl(3) nor prctl(2); the script forces both off for the Linux-like targets.
    sub(bf, "    if target_os in ['linux', 'linux-noasm', 'openbsd', 'freebsd']:",
        "    if target_os in ['linux', 'linux-noasm', 'openbsd', 'freebsd', 'solaris']:")


def main():
    teach_scripts()
    # The script adds no --arch/--target-os for an OS it doesn't list; pass illumos's own (configure's "sunos").
    # --disable-checkasm is upstream's own flag, which FreeBSD's patch drops (Chromium builds no checkasm either way).
    # FFMPEG_MAKE=1 runs FFmpeg's own make after the configure (a compile check of the config); the package doesn't.
    only = [] if os.environ.get("FFMPEG_MAKE") else ["--config-only"]
    subprocess.run([sys.executable, "build_ffmpeg.py", "solaris", "x64", *only, "--branding=Chromium",
                    "--", "--arch=x86_64", "--target-os=sunos", "--disable-checkasm"], cwd=SCRIPTS, check=True,
                   stdout=sys.stderr)
    build = "third_party/ffmpeg/build.x64.solaris/Chromium"
    os.makedirs(OUT + "/libavutil", exist_ok=True)
    for f in ("config.h", "config.asm", "config_components.h", "config_components.asm", "libavutil/avconfig.h"):
        shutil.copy(os.path.join(build, f), os.path.join(OUT, f))
    for d in ("libavcodec", "libavformat"):
        os.makedirs(os.path.join(OUT, d), exist_ok=True)
        for f in os.listdir(os.path.join(build, d)):
            if f.endswith("_list.c"):
                shutil.copy(os.path.join(build, d, f), os.path.join(OUT, d, f))
    # ffversion.h comes from `make` (git describe); the tree's Linux copy names the FFmpeg revision Chromium pins.
    shutil.copy("third_party/ffmpeg/chromium/config/Chromium/linux/x64/libavutil/ffversion.h",
                OUT + "/libavutil/ffversion.h")
    # Without LTO configure finds direct symbol references in inline asm usable; Chromium's x64 configs (built with
    # LTO) have them off, and named asm constraints work either way, so illumos takes Chromium's value.
    for f, old, new in (("config.h", "#define HAVE_INLINE_ASM_DIRECT_SYMBOL_REFS 1",
                         "#define HAVE_INLINE_ASM_DIRECT_SYMBOL_REFS 0"),
                        ("config.asm", "%define HAVE_INLINE_ASM_DIRECT_SYMBOL_REFS 1",
                         "%define HAVE_INLINE_ASM_DIRECT_SYMBOL_REFS 0")):
        sub(os.path.join(OUT, f), old, new)
    # The configure line names the build directory; build_ffmpeg.py comments it out, so no path is compiled in.
    with open(OUT + "/config.h") as f:
        assert "#define FFMPEG_CONFIGURATION" not in f.read().replace("/* #define FFMPEG_CONFIGURATION", "")
    shutil.rmtree("third_party/ffmpeg/build.x64.solaris")


if __name__ == "__main__":
    main()
