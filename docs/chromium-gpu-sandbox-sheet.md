# Chromium's GPU process without file_read, on a real GPU: the operator sheet

Run this at lixi (Iris Xe, iris) or arnold (UHD 630, iris), in a COSMIC session on the machine's own Intel GPU.  It
checks what the EC2 gate can't: the build host has no DRM node, so there the GPU process composites on llvmpipe.
Nothing here needs root.  It doesn't touch either NVIDIA GPU.

| what | where |
|---|---|
| browsers | `chromium` and `ungoogled-chromium` built from wip/chrgpu1 (the gpu row of the policy table keeps nothing) |
| pass | chrome://gpu shows hardware acceleration, WebGL draws, and the GPU process holds the empty set and logs no EACCES |
| if it fails | the log lines below and `ppriv -v <gpu pid>`; nothing else to collect |

## Why it should pass

The GPU process initializes GL before it engages the sandbox (Chromium's order on Linux, without
`--gpu-sandbox-start-early`): by its `setppriv()` Mesa has loaded iris, read drirc, opened the render node and its
shader cache index.  After the drop it opens no file on llvmpipe (DTrace, 2026-12-02).  Mesa 26.3.1's source has no
open on the iris path after context creation: shader-cache reads and writes go through EGL_ANDROID_blob_cache to
Chromium's GPUCache, and iris never reopens the node.  This sheet checks that on the hardware.

## Steps

1. Start the browser with logging on a fresh profile, so its shader cache starts empty (the first compile is the
   case to test):

       P=$(mktemp -d /var/tmp/gpu-sheet.XXXXXX)
       chromium --enable-logging=stderr --v=0 --user-data-dir="$P/profile" \
         https://webglsamples.org/aquarium/aquarium.html > "$P/chrome.log" 2>&1 &

2. Leave the aquarium running for a minute.  Fish must swim, and the counter should show more than a few frames
   per second.

3. Open chrome://gpu in a new tab.  Under "Graphics Feature Status", Canvas, Compositing, Rasterization and WebGL
   must say "Hardware accelerated".  GL_RENDERER must name the Intel GPU (Mesa Intel ... iris), not llvmpipe.
   Save the page: "Copy Report to Clipboard", paste into `$P/gpu.txt`.  If anything says "Software only" or
   "Disabled", close the browser and repeat steps 1 to 3 with `--disable-gpu-sandbox` added (only the GPU process
   runs unsandboxed).  Accelerated then means the sandbox broke it; still unaccelerated means the driver or the
   blocklist did, and this sheet can't judge the sandbox on that machine.

4. The GPU process holds the empty set, as the renderers do:

       for c in $(pgrep -x chrome); do pargs -l "$c" | grep -q -- --type=gpu-process && g=$c; done
       ppriv -v "$g" | grep -E '^ *[EIPL]:'

   Each of E, I, P and L must be empty.  `file_read` in any of them means the browser is not the wip/chrgpu1
   build.

5. No GPU-process file access failed:

       grep -E "^\[$g:" "$P/chrome.log" | grep -i -E 'EACCES|permission denied|failed to open|disk_cache'

   This must print nothing.  Then close the browser and run steps 1 to 5 again for `ungoogled-chromium`.

6. Video: play any YouTube video at 1080p for 30 seconds, in either browser, and repeat step 5.

## Report

For each browser: steps 2 to 6 pass or fail, the GL_RENDERER line from `$P/gpu.txt`, and on a failure the output
of steps 4 and 5.
