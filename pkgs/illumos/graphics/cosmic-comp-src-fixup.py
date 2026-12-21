#!/usr/bin/env python3
# cosmic-comp-src-fixup.py <cosmic-comp-src>: the illumos KMS backend edits, each GUARDED
# (a missing anchor FAILS). (1) input: the VUID source (illumos_input.rs: /dev/kbd + /dev/mouse, the
# keyboard and TrackPoint) beside libinput's PATH backend on /dev/input/event* (tpad4: ihid's precision-touchpad
# evdev node, through seatd); libinput's udev backend needs udevd's enumeration and monitor, which illumos lacks;
# (2) devices: a fixed /dev/dri/card* scan instead of udev (no udev on illumos; the link-only
# STUB libudev returns NULL, so UdevBackend::new would Err). DRM hotplug is not handled.
import sys, os, shutil
root = sys.argv[1]; here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "cosmic-comp")
k = os.path.join(root, "src/backend/kms/mod.rs")
s = open(k).read()
def rep(old, new, count=1):
    global s
    if s.count(old) < count: sys.exit("FATAL: anchor x%d not found in kms/mod.rs: %r" % (count, old[:90]))
    s = s.replace(old, new)
rep("mod device;\n", "mod device;\n#[cfg(target_os = \"illumos\")]\npub mod illumos_input;\n")
# libinput: the upstream context (KmsState.libinput, resume/suspend) stays; on illumos init_libinput builds it on
# the path backend, and the VUID source is registered beside it (cosmic-comp-kms-illumos.rs).
rep("""    let libinput_context = init_libinput(dh, &session, &event_loop.handle())
        .context("Failed to initialize libinput backend")?;""",
"""    let libinput_context = init_libinput(dh, &session, &event_loop.handle())
        .context("Failed to initialize libinput backend")?;
    #[cfg(target_os = "illumos")]
    init_vuid_input(dh, &session, &event_loop.handle()).context("Failed to initialize illumos input")?;""")
rep("""    let mut libinput_context =
        Libinput::new_with_udev::<LibinputSessionInterface<LibSeatSession>>(session.clone().into());
    libinput_context
        .udev_assign_seat(&session.seat())
        .map_err(|_| anyhow::anyhow!("Failed to assign seat to libinput"))?;""",
"""    #[cfg(not(target_os = "illumos"))]
    let mut libinput_context =
        Libinput::new_with_udev::<LibinputSessionInterface<LibSeatSession>>(session.clone().into());
    #[cfg(not(target_os = "illumos"))]
    libinput_context
        .udev_assign_seat(&session.seat())
        .map_err(|_| anyhow::anyhow!("Failed to assign seat to libinput"))?;
    #[cfg(target_os = "illumos")]
    let libinput_context = illumos_libinput_path(session);""")
rep("fn init_libinput(", open(os.path.join(here, "cosmic-comp-kms-illumos.rs")).read() + "\nfn init_libinput(")
open(k, "w").write(s)
# (3) name the GL device at init, at WARN (the release logger keeps smithay and cosmic_comp at warn):
# a seatd client once ran on softpipe unseen (gpu7: libdrm could not reach PCI info). Panel runs gate on this line.
d = os.path.join(root, "src/backend/kms/device.rs")
t = open(d).read()
a = "    let context =\n        EGLContext::new_with_priority(&display, ContextPriority::High)"
if t.count(a) != 1: sys.exit("FATAL: anchor not found in kms/device.rs: %r" % a[:60])
t = t.replace(a, "    tracing::warn!(software = device.is_software(), path = ?path, \"illumos: EGL device\");\n" + a)
# (4) cosmicgpu3 probe (TEMPORARY): make device_added's COSMIC_DRM_ALLOW_DEVICES decision visible.
# The skip is an info! that the release logger (cosmic_comp=warn) drops, so a skipped card (e.g. the
# dGPU card1) leaves no trace: 0 fds and no log line.  Re-emit the resolved render node and the
# matched/skip verdict at WARN, keyed by the device path, so one supervised cosmic start shows
# exactly where card1 drops out.  Remove once the enumeration bug is fixed.
allow_anchor = (
    '        if let Some(allowlist) = dev_list_var("COSMIC_DRM_ALLOW_DEVICES") {\n'
    '            let mut matched = false;\n'
    '            if let Ok(node) = DrmNode::from_dev_id(dev) {\n'
    '                let node = node\n'
    '                    .node_with_type(NodeType::Render)\n'
    '                    .and_then(|res| res.ok())\n'
    '                    .unwrap_or(node);\n'
    '                for ident in allowlist {\n'
    '                    if ident.matches(&node) {\n'
    '                        matched = true;\n'
    '                        break;\n'
    '                    }\n'
    '                }\n'
    '                if !matched {\n'
    '                    info!(\n'
    '                        "Skipping device {} due to COSMIC_DRM_ALLOW_DEVICE list.",\n'
    '                        path.display()\n'
    '                    );\n'
    '                    return Ok(Vec::new());\n'
    '                }\n'
    '            }\n'
    '        }\n'
)
allow_probe = (
    '        if let Some(allowlist) = dev_list_var("COSMIC_DRM_ALLOW_DEVICES") {\n'
    '            let mut matched = false;\n'
    '            if let Ok(node) = DrmNode::from_dev_id(dev) {\n'
    '                let node = node\n'
    '                    .node_with_type(NodeType::Render)\n'
    '                    .and_then(|res| res.ok())\n'
    '                    .unwrap_or(node);\n'
    '                #[cfg(target_os = "illumos")]\n'
    '                tracing::warn!(\n'
    '                    "cosmicgpu3: device_added {} dev={} render_node={} ({})",\n'
    '                    path.display(), dev, node, node.dev_id()\n'
    '                );\n'
    '                for ident in allowlist {\n'
    '                    #[cfg(target_os = "illumos")]\n'
    '                    tracing::warn!("cosmicgpu3:   allow ident {:?} matches={}", ident, ident.matches(&node));\n'
    '                    if ident.matches(&node) {\n'
    '                        matched = true;\n'
    '                        break;\n'
    '                    }\n'
    '                }\n'
    '                if !matched {\n'
    '                    #[cfg(target_os = "illumos")]\n'
    '                    tracing::warn!("cosmicgpu3: SKIPPING {} (not in COSMIC_DRM_ALLOW_DEVICES)", path.display());\n'
    '                    info!(\n'
    '                        "Skipping device {} due to COSMIC_DRM_ALLOW_DEVICE list.",\n'
    '                        path.display()\n'
    '                    );\n'
    '                    return Ok(Vec::new());\n'
    '                }\n'
    '            } else {\n'
    '                #[cfg(target_os = "illumos")]\n'
    '                tracing::warn!(\n'
    '                    "cosmicgpu3: device_added {} dev={}: DrmNode::from_dev_id FAILED (not treated as DRM node; allowlist not applied)",\n'
    '                    path.display(), dev\n'
    '                );\n'
    '            }\n'
    '        }\n'
)
if t.count(allow_anchor) != 1: sys.exit("FATAL: cosmicgpu3 allowlist anchor x%d (want 1) in kms/device.rs" % t.count(allow_anchor))
t = t.replace(allow_anchor, allow_probe)
open(d, "w").write(t)

# (5) cosmicgpu4 probe (TEMPORARY): the cosmicgpu3 probe proved card1 passes the allowlist and
# reaches Device::new (the render-node resolution is correct: the "renderD384" it logs is just
# DrmNode's Display printing the raw illumos minor 384 = renderD129, inst-1 render).  The monitor
# is still dark, so the gap is downstream, in display_configuration(): a connector is lit only if it
# is Connected AND gets a crtc.  Its result (and the Disconnected connectors it drops) is never
# logged, so the on-hardware log cannot say whether card1's HDMI-A-1 is Disconnected (nouveau detect
# gap) or Connected-but-crtc-less (resource/encoder gap).  Log every connector display_configuration
# sees: handle, interface, state, and the crtc it assigned, at WARN.  Remove once the gap is fixed.
h = os.path.join(root, "src/backend/kms/drm_helpers.rs")
hs = open(h).read()
dc_anchor = (
    "    disable_crtcs(device, &cleanup)?;\n"
    "\n"
    "    Ok(map)\n"
    "}"
)
dc_probe = (
    "    disable_crtcs(device, &cleanup)?;\n"
    "\n"
    "    #[cfg(target_os = \"illumos\")]\n"
    "    for conn in connectors\n"
    "        .iter()\n"
    "        .flat_map(|conn| device.get_connector(*conn, false).ok())\n"
    "    {\n"
    "        let iface = interface_name(device, conn.handle())\n"
    "            .unwrap_or_else(|_| String::from(\"?\"));\n"
    "        tracing::warn!(\n"
    "            \"cosmicgpu4: display_configuration conn={:?} iface={} state={:?} crtc={:?}\",\n"
    "            conn.handle(), iface, conn.state(), map.get(&conn.handle()).copied().flatten()\n"
    "        );\n"
    "    }\n"
    "\n"
    "    Ok(map)\n"
    "}"
)
if hs.count(dc_anchor) != 1: sys.exit("FATAL: cosmicgpu4 display_configuration anchor x%d (want 1) in kms/drm_helpers.rs" % hs.count(dc_anchor))
hs = hs.replace(dc_anchor, dc_probe)

# (6) cosmiccrtc1 (REAL fix, illumos-guarded): light a Connected connector on the secondary GPU.
#
# lixi is a MUXLESS laptop: COSMIC runs on the iGPU (card0/i915); the dGPU is card1/nouveau; the
# external HDMI monitor is wired to the dGPU's own head.  modetest -M nouveau on lixi confirms the
# kernel offers everything cosmic needs: HDMI-A-1 is Connected with 29 modes, its encoder has
# possible_crtcs = 0xf (all four of card1's CRTCs eligible), and all four CRTCs are free (fb=0).
# Yet cosmic-comp leaves the connector dark.  display_configuration() is the one function that maps
# a Connected connector to a free CRTC; if it returns None for HDMI-A-1, connector_added marks the
# output Disabled and apply_config_for_outputs never re-pairs it (its open_conns filter needs
# is_enabled()), so the head never scans out.
#
# The gap is in the second loop ("match all remaining connectors").  It queries each connector with
# get_connector(conn, false) -- a NON-forced probe, which the kernel is free to answer from a stale
# cache: connector status, modes AND the encoder list may be empty/unknown until a forced probe
# runs (drm-0.14.1 get_connector docs).  modetest performs a forced probe, which is why it sees the
# encoder while cosmic (unforced) can leave conn.encoders() empty and fall through to
# or_insert(None).  Two illumos-specific changes, both matching the verified modetest state:
#   (a) force-probe the connector (get_connector(conn, true)) so state, modes and encoders are
#       fresh -- exactly what modetest reads.  cosmic already holds DRM master on card1, so a
#       forced probe is permitted.
#   (b) if the connector's own encoder list still yields no free CRTC, fall back to EVERY encoder
#       on the device and take the first free CRTC any of them reaches.  HDMI-A-1's encoder reaches
#       all four CRTCs, so this guarantees a binding whenever a CRTC is free.
# Non-illumos keeps the upstream loop byte-for-byte (no behaviour change off illumos).
crtc_anchor = (
    "    // But just in case we try to match all remaining connectors.\n"
    "    for conn in connectors\n"
    "        .iter()\n"
    "        .flat_map(|conn| device.get_connector(*conn, false).ok())\n"
    "        .filter(|conn| conn.state() == ConnectorState::Connected)\n"
    "        .filter(|conn| !map.contains_key(&conn.handle()))\n"
    "        .collect::<Vec<_>>()\n"
    "        .iter()\n"
    "    {\n"
    "        'outer: for encoder_info in conn\n"
    "            .encoders()\n"
    "            .iter()\n"
    "            .flat_map(|encoder_handle| device.get_encoder(*encoder_handle))\n"
    "        {\n"
    "            for crtc in res_handles.filter_crtcs(encoder_info.possible_crtcs()) {\n"
    "                if !map.values().any(|v| *v == Some(crtc)) {\n"
    "                    map.insert(conn.handle(), Some(crtc));\n"
    "                    break 'outer;\n"
    "                }\n"
    "            }\n"
    "        }\n"
    "\n"
    "        map.entry(conn.handle()).or_insert(None);\n"
    "    }\n"
)
# A forced probe on illumos refreshes the connector; the device-wide encoder fallback guarantees a
# free CRTC for a muxless dGPU's external head (see the block comment above).
crtc_probe_arg = "        .flat_map(|conn| device.get_connector(*conn, cfg!(target_os = \"illumos\")).ok())\n"
crtc_fallback = (
    "        }\n"
    "\n"
    "        // On a muxless laptop the dGPU's external head reports an empty connector encoder\n"
    "        // list on an unforced probe, so the loop above assigns nothing.  Fall back to every\n"
    "        // encoder on the device and take the first free CRTC any of them reaches.\n"
    "        #[cfg(target_os = \"illumos\")]\n"
    "        if map.get(&conn.handle()).copied().flatten().is_none() {\n"
    "            'dev: for encoder_info in res_handles\n"
    "                .encoders()\n"
    "                .iter()\n"
    "                .flat_map(|encoder_handle| device.get_encoder(*encoder_handle))\n"
    "            {\n"
    "                for crtc in res_handles.filter_crtcs(encoder_info.possible_crtcs()) {\n"
    "                    if !map.values().any(|v| *v == Some(crtc)) {\n"
    "                        map.insert(conn.handle(), Some(crtc));\n"
    "                        break 'dev;\n"
    "                    }\n"
    "                }\n"
    "            }\n"
    "        }\n"
    "\n"
    "        map.entry(conn.handle()).or_insert(None);\n"
    "    }\n"
)
if hs.count(crtc_anchor) != 1: sys.exit("FATAL: cosmiccrtc1 crtc-assign anchor x%d (want 1) in kms/drm_helpers.rs" % hs.count(crtc_anchor))
crtc_new = crtc_anchor
crtc_new = crtc_new.replace(
    "        .flat_map(|conn| device.get_connector(*conn, false).ok())\n", crtc_probe_arg)
crtc_new = crtc_new.replace(
    "        }\n\n        map.entry(conn.handle()).or_insert(None);\n    }\n", crtc_fallback)
hs = hs.replace(crtc_anchor, crtc_new)
open(h, "w").write(hs)

# env.rs device-path parse: the final arm builds the node path as "/dev/dri/{val}".  When the
# allowlist entry is already an absolute path (/dev/dri/card1, which the maintainer naturally
# writes, and which the cosmicgpu3 run showed), this yields "/dev/dri//dev/dri/card1" and the
# parse fails ("failed to get node from path /dev/dri//dev/dri").  Accept an absolute path as-is
# so both "card1" and "/dev/dri/card1" resolve.
e = os.path.join(root, "src/utils/env.rs")
es = open(e).read()
env_anchor = (
        "        // try to parse as device path\n"
        "\n"
        "        let path = format!(\"/dev/dri/{}\", val);\n"
)
env_fix = (
        "        // try to parse as device path\n"
        "\n"
        "        let path = if val.starts_with('/') {\n"
        "            val.to_string()\n"
        "        } else {\n"
        "            format!(\"/dev/dri/{}\", val)\n"
        "        };\n"
)
if es.count(env_anchor) != 1: sys.exit("FATAL: env.rs device-path anchor x%d (want 1)" % es.count(env_anchor))
es = es.replace(env_anchor, env_fix)
open(e, "w").write(es)

# (7) cosmicsurface1 (REAL fix, illumos-guarded): let a nouveau secondary head build its DrmCompositor.
#
# On lixi the external HDMI monitor hangs on the dGPU (card1/nouveau).  With cosmicgpu4 + cosmiccrtc1
# in place, display_configuration now returns Some(crtc) for HDMI-A-1, so connector_added spawns a
# surface (output stays Enabled).  The surface's DrmCompositor is built lazily when the user enables
# the display: apply_config_for_outputs' "reconfigure existing" loop calls drm.initialize_output on
# the fresh surface.  If that fails, apply_config_for_outputs returns Err and the handler
# (wayland/handlers/output_configuration.rs) rolls the config back -- which is exactly the observed
# "Enable display toggle reverts, CRTCs stay fb=0".
#
# Just before initialize_output, cosmic-comp drops a card's overlay planes for a QUIRK keyed on the
# driver name "nvidia": an overlay plane breaks the nvidia display controller.  lixi's dGPU is the
# SAME nvidia silicon driven by nouveau, which reports the driver name "nouveau", so the quirk never
# fires and the external head keeps its overlay planes -- the one difference from an nvidia-driven
# head that reaches this path.  Extend the match to "nouveau" on illumos so the dGPU head drops its
# overlay planes like the proprietary driver's would.  This is the smallest change that removes the
# nouveau-specific divergence in the surface-bind path; it only disables a direct-scanout
# optimization, never changes correctness.
#
# NB this is log-gated: Task 1 (RUST_LOG) makes the real initialize_output error readable in the
# session log.  If that error is NOT an overlay-plane/atomic failure but a format/modifier one
# (FrameError::NoSupportedPlaneFormat / NoSupportedRendererFormat from smithay find_supported_format,
# i.e. card1's nouveau DRM plane modifiers and its NVK-EGL render-format modifiers do not intersect
# for any of the four color formats and smithay's implicit-modifier retry cannot resolve it), the
# alternate fix is to pass a modifier-tolerant render_formats for the nouveau secondary device in
# Device::new (kms/device.rs) or to force the implicit (Invalid) modifier path there; see the lane
# HANDOFF for the ranked candidates.  This item is the strongest driver-divergence candidate and is
# safe regardless of which one the log confirms.
m = open(k).read()
ovl_anchor = (
    "                        // QUIRK: Using an overlay plane on a nvidia card breaks the display controller (wtf...)\n"
    "                        if driver.as_ref().is_some_and(|driver| {\n"
    "                            driver\n"
    "                                .name()\n"
    "                                .to_string_lossy()\n"
    "                                .to_lowercase()\n"
    "                                .contains(\"nvidia\")\n"
    "                        }) {\n"
    "                            planes.overlay = vec![];\n"
    "                        }\n"
)
ovl_fix = (
    "                        // QUIRK: Using an overlay plane on a nvidia card breaks the display controller (wtf...)\n"
    "                        // solnix: lixi's dGPU is the same nvidia silicon driven by nouveau, which\n"
    "                        // reports the driver name \"nouveau\"; drop its overlay planes too so the\n"
    "                        // external head on the secondary GPU builds its DrmCompositor (cosmicsurface1).\n"
    "                        if driver.as_ref().is_some_and(|driver| {\n"
    "                            let name = driver.name().to_string_lossy().to_lowercase();\n"
    "                            name.contains(\"nvidia\")\n"
    "                                || (cfg!(target_os = \"illumos\") && name.contains(\"nouveau\"))\n"
    "                        }) {\n"
    "                            planes.overlay = vec![];\n"
    "                        }\n"
)
if m.count(ovl_anchor) != 1: sys.exit("FATAL: cosmicsurface1 overlay-quirk anchor x%d (want 1) in kms/mod.rs" % m.count(ovl_anchor))
m = m.replace(ovl_anchor, ovl_fix)
open(k, "w").write(m)

# (8) cosmicdeadlock1 (REAL fix, illumos-guarded): bound the Surface cross-thread handshakes so a
# dead or wedged surface thread can no longer freeze the whole compositor.
#
# Each KMS surface runs its own calloop thread (surface_thread, event_loop.run).  Four Surface
# methods hand a command to that thread and then BLOCK on a std sync_channel reply with an unbounded
# rx.recv(): add_node, remove_node, suspend, and adaptive_sync_support.  The reply only arrives when
# the surface thread dispatches the command and sends on `sync`.  If the surface thread has exited
# (an EventLoop::try_new().unwrap() panic, a crash logged as "Surface thread crashed", or any early
# return before event_loop.run()), the send() fails silently (it is `let _ =`) and the unbounded
# recv() then blocks FOREVER.
#
# On lixi this is the external-monitor-enable deadlock: enabling the dGPU head reaches
# apply_config_for_outputs -> refresh_used_devices -> update_surface_nodes -> Surface::add_node, which
# blocks the MAIN thread on recv() for a reply the surface thread never sends.  The main thread then
# cannot process any Wayland event, so the entire compositor freezes (pstack: lwp1 parked in
# mpmc::Receiver::recv under KmsGuard::apply_config; no thread in a DRM atomic commit; the only other
# threads are idle notify-rs watchers; cosmic-comp S 0.0%CPU).  Upstream (Linux) never hits this
# because the surface thread reliably reaches event_loop.run() and replies in microseconds.
#
# Fix: on illumos only, give each handshake a bounded recv_timeout.  A healthy surface thread replies
# far inside the timeout, so behaviour is unchanged when it is alive; a dead or wedged thread degrades
# to a logged error and the caller continues, keeping the compositor responsive.  The enable toggle
# then reverts cleanly (one surface failed) instead of hanging the session.  Off illumos the code is
# byte-for-byte upstream.  The timeout is generous (5 s) because it only ever elapses when the thread
# is already gone.  This does NOT reintroduce a forever-blocking recv.
surf = os.path.join(root, "src/backend/kms/surface/mod.rs")
ss = open(surf).read()

# add_node: NodeAdded handshake in the apply path (the live lixi deadlock site).
add_anchor = (
    "        let _ = self.thread_command.send(ThreadCommand::NodeAdded {\n"
    "            node,\n"
    "            gbm,\n"
    "            egl,\n"
    "            sync: tx,\n"
    "        });\n"
    "        let _ = rx.recv();\n"
)
add_fix = (
    "        let _ = self.thread_command.send(ThreadCommand::NodeAdded {\n"
    "            node,\n"
    "            gbm,\n"
    "            egl,\n"
    "            sync: tx,\n"
    "        });\n"
    "        // solnix(cosmicdeadlock1): a dead surface thread must not freeze the compositor.\n"
    "        #[cfg(target_os = \"illumos\")]\n"
    "        if rx.recv_timeout(Duration::from_secs(5)).is_err() {\n"
    "            error!(?node, \"surface thread did not ack NodeAdded; it is dead or wedged\");\n"
    "        }\n"
    "        #[cfg(not(target_os = \"illumos\"))]\n"
    "        let _ = rx.recv();\n"
)
if ss.count(add_anchor) != 1: sys.exit("FATAL: cosmicdeadlock1 add_node anchor x%d (want 1) in surface/mod.rs" % ss.count(add_anchor))
ss = ss.replace(add_anchor, add_fix)

# remove_node: NodeRemoved handshake (udev device_removed path; a dead thread hangs here too).
rm_anchor = (
    "            .send(ThreadCommand::NodeRemoved { node, sync: tx });\n"
    "        // Block so we can be sure the file descriptor is closed\n"
    "        // (which is relevant for the udev device_removed callback).\n"
    "        let _ = rx.recv();\n"
)
rm_fix = (
    "            .send(ThreadCommand::NodeRemoved { node, sync: tx });\n"
    "        // Block so we can be sure the file descriptor is closed\n"
    "        // (which is relevant for the udev device_removed callback).\n"
    "        // solnix(cosmicdeadlock1): bound the wait so a dead thread cannot freeze teardown.\n"
    "        #[cfg(target_os = \"illumos\")]\n"
    "        if rx.recv_timeout(Duration::from_secs(5)).is_err() {\n"
    "            error!(?node, \"surface thread did not ack NodeRemoved; it is dead or wedged\");\n"
    "        }\n"
    "        #[cfg(not(target_os = \"illumos\"))]\n"
    "        let _ = rx.recv();\n"
)
if ss.count(rm_anchor) != 1: sys.exit("FATAL: cosmicdeadlock1 remove_node anchor x%d (want 1) in surface/mod.rs" % ss.count(rm_anchor))
ss = ss.replace(rm_anchor, rm_fix)

# suspend: Suspend handshake (session deactivate; a dead thread hangs here too).
sus_anchor = (
    "        let _ = self.thread_command.send(ThreadCommand::Suspend(tx));\n"
    "        let _ = rx.recv();\n"
)
sus_fix = (
    "        let _ = self.thread_command.send(ThreadCommand::Suspend(tx));\n"
    "        // solnix(cosmicdeadlock1): bound the wait so a dead thread cannot freeze suspend.\n"
    "        #[cfg(target_os = \"illumos\")]\n"
    "        if rx.recv_timeout(Duration::from_secs(5)).is_err() {\n"
    "            error!(\"surface thread did not ack Suspend; it is dead or wedged\");\n"
    "        }\n"
    "        #[cfg(not(target_os = \"illumos\"))]\n"
    "        let _ = rx.recv();\n"
)
if ss.count(sus_anchor) != 1: sys.exit("FATAL: cosmicdeadlock1 suspend anchor x%d (want 1) in surface/mod.rs" % ss.count(sus_anchor))
ss = ss.replace(sus_anchor, sus_fix)

# adaptive_sync_support: AdaptiveSyncAvailable handshake.  It already returns Result and maps a dead
# thread to an Err, so a bounded wait here just reaches that existing error path sooner.
vrr_anchor = (
    "            .send(ThreadCommand::AdaptiveSyncAvailable(tx));\n"
    "        rx.recv().context(\"Surface thread died\")?\n"
)
vrr_fix = (
    "            .send(ThreadCommand::AdaptiveSyncAvailable(tx));\n"
    "        // solnix(cosmicdeadlock1): bound the wait so a dead thread cannot freeze a VRR query.\n"
    "        // recv()/recv_timeout() yield Result<Result<VrrSupport>, _>; ? strips the channel\n"
    "        // layer and the inner Result<VrrSupport> is the method's tail expression.\n"
    "        #[cfg(target_os = \"illumos\")]\n"
    "        let received = rx\n"
    "            .recv_timeout(Duration::from_secs(5))\n"
    "            .context(\"Surface thread died\")?;\n"
    "        #[cfg(not(target_os = \"illumos\"))]\n"
    "        let received = rx.recv().context(\"Surface thread died\")?;\n"
    "        received\n"
)
if ss.count(vrr_anchor) != 1: sys.exit("FATAL: cosmicdeadlock1 adaptive_sync anchor x%d (want 1) in surface/mod.rs" % ss.count(vrr_anchor))
ss = ss.replace(vrr_anchor, vrr_fix)

open(surf, "w").write(ss)

# (9) cosmicdeadlock1 logging fix: cosmic-comp's Cargo.toml caps the STATIC tracing level at INFO in a
# release build (release_max_level_info), so every debug!/trace! is compiled out and RUST_LOG=...=debug
# has no effect at all (only INFO/WARN/ERROR ever emit).  cosmic-build.sh builds --release, so the
# surface/apply debug this diagnosis needs is silently absent.  Promote the release cap to debug so the
# session log's RUST_LOG directives (cosmic_comp::backend=debug, smithay::backend::drm=debug from
# start-cosmic-log.sh) actually produce output.  max_level_debug (the debug-build cap) is unchanged.
cargo_toml = os.path.join(root, "Cargo.toml")
ct = open(cargo_toml).read()
cargo_anchor = (
    'tracing = { version = "0.1.44", features = [\n'
    '    "max_level_debug",\n'
    '    "release_max_level_info",\n'
    "] }\n"
)
cargo_fix = (
    'tracing = { version = "0.1.44", features = [\n'
    '    "max_level_debug",\n'
    '    "release_max_level_debug",\n'
    "] }\n"
)
if ct.count(cargo_anchor) != 1: sys.exit("FATAL: cosmicdeadlock1 tracing-feature anchor x%d (want 1) in Cargo.toml" % ct.count(cargo_anchor))
ct = ct.replace(cargo_anchor, cargo_fix)
open(cargo_toml, "w").write(ct)

# (10) cosmicfb1 (REAL fix, illumos+nouveau-guarded): make nouveau's drmModeAddFB2 accept the scanout
# framebuffer by constraining the secondary device's render formats to LINEAR.
#
# On lixi the external HDMI monitor is wired to the dGPU (card1/nouveau).  With the deadlock, surface,
# crtc and connector layers fixed (items 7, 8 plus the cosmicgpu4/cosmiccrtc1 probes and the nouveau
# PRIME self-import kernel patch), the on-hardware DEBUG log shows the one remaining failure: smithay's
# DrmCompositor cannot create the card1 scanout surface because drmModeAddFB2 returns EINVAL (errno 22)
# for every color format (AB30, AR30, AB24, AR24), and the implicit-modifier and lower-bandwidth retries
# also fail -> "Failed to create drm surface" -> the enable config is rolled back and the monitor stays
# dark.  (The i915 internal panel on card0 takes the identical code path and works, so this is
# nouveau-specific, not a cosmic or smithay bug.)
#
# Root cause (read from source): smithay's find_supported_format intersects the DRM plane's modifiers
# with the renderer's (NVK/nouveau EGL) modifiers and picks the "best", which for nouveau is a
# block-linear (tiled) modifier.  test_format then allocates a GBM scanout buffer with that tiled
# modifier and calls add_framebuffer (ADDFB2-with-modifiers).  The illumos nouveau DRM port advertises
# DRM_FORMAT_MOD_LINEAR among its plane modifiers and accepts it, but its tiled/block-linear addfb path
# rejects the buffer the GBM allocator produced (tile-mode / block-linear size validation), so every
# tiled modifier EINVALs.  smithay's "trying implicit modifiers" retry cannot save it either, because
# its linear-forcing special case requires the plane to expose NO implicit (Invalid) modifier, while
# nouveau's plane format list DOES include Invalid -- so the special case never fires and the implicit
# retry falls back to a tiled buffer again.
#
# The fix is cosmic-side and needs no kernel rebuild: for the nouveau device on illumos, keep only the
# render formats whose modifier is LINEAR before handing them to the DrmOutputManager.  The
# plane/renderer modifier intersection then resolves to LINEAR, the scanout buffer is allocated linear,
# and nouveau's addfb accepts it (LINEAR is a modifier nouveau's addfb explicitly supports).  Guarded to
# illumos + driver name "nouveau" (via cfg!(target_os="illumos") and get_driver(), exactly the item-7
# overlay-quirk pattern), so card0/i915 and every non-illumos build are byte-for-byte upstream.  Dropping
# the implicit (Invalid) modifier too is deliberate: an implicit nouveau SCANOUT allocation picks a tiled
# layout, the exact case that EINVALs; LINEAR-only forces the explicit, accepted path.
d2 = os.path.join(root, "src/backend/kms/device.rs")
t2 = open(d2).read()
rf_anchor = "            let render_formats = egl.context.dmabuf_render_formats().clone();\n"
rf_fix = (
    "            let render_formats = egl.context.dmabuf_render_formats().clone();\n"
    "            // solnix: nouveau's drmModeAddFB2 rejects tiled modifiers for the scanout buffer\n"
    "            // smithay picks from the plane/renderer modifier intersection; constrain that\n"
    "            // intersection to LINEAR (which nouveau's addfb accepts) by dropping every tiled\n"
    "            // and implicit render format on the nouveau secondary.  illumos + driver \"nouveau\" only.\n"
    "            // get_driver() comes from the drm crate's top-level Device trait, which device.rs does\n"
    "            // not otherwise import (only drm::control::Device, as ControlDevice).  Bring it into\n"
    "            // scope anonymously so its method resolves without shadowing the ControlDevice alias.\n"
    "            use smithay::reexports::drm::Device as _;\n"
    "            let render_formats = if cfg!(target_os = \"illumos\")\n"
    "                && drm.get_driver().ok().is_some_and(|driver| {\n"
    "                    driver\n"
    "                        .name()\n"
    "                        .to_string_lossy()\n"
    "                        .to_lowercase()\n"
    "                        .contains(\"nouveau\")\n"
    "                }) {\n"
    "                render_formats\n"
    "                    .iter()\n"
    "                    .copied()\n"
    "                    .filter(|format| {\n"
    "                        format.modifier == smithay::backend::allocator::Modifier::Linear\n"
    "                    })\n"
    "                    .collect::<FormatSet>()\n"
    "            } else {\n"
    "                render_formats\n"
    "            };\n"
)
if t2.count(rf_anchor) != 1: sys.exit("FATAL: cosmicfb1 render-formats anchor x%d (want 1) in kms/device.rs" % t2.count(rf_anchor))
t2 = t2.replace(rf_anchor, rf_fix)
open(d2, "w").write(t2)

shutil.copy(os.path.join(here, "illumos_input.rs"), os.path.join(root, "src/backend/kms/illumos_input.rs"))
shutil.copy(os.path.join(here, "hid2evdev.rs"), os.path.join(root, "src/backend/kms/hid2evdev.rs"))
print("cosmic-comp illumos source fixup: kms/mod.rs + illumos_input.rs + hid2evdev.rs", file=sys.stderr)
