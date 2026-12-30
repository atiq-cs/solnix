#!/usr/bin/bash
# test-wayland-dead-connection.sh <vendor dir> <wayland> [workdir]: a COSMIC client exits when the compositor kills its
# connection (pkgs/illumos/graphics/cosmic-comp-vendor-fixup.sh item 15). An illumos host with cargo + a cc on PATH, offline.
#   <vendor dir>: a COSMIC app's cargo vendor dir with calloop, calloop-wayland-source and wayland-client, e.g.
#   cosmic-settings-1.11.0-vendor; <wayland>: the wayland store path (libwayland-server/-client and headers).
# A server posts a fatal protocol error to any client that binds wl_compositor and keeps its socket open, as cosmic-comp
# did to cosmic-panel on BE 55. The probe is the panel's loop shape: calloop EventLoop + WaylandSource, dispatch until Err.
# Built twice, each against the vendor dir after the whole fixup script (the vendored wayland-backend needs its illumos
# arms to build at all): NEG = the script with item 15 cut out (dispatch keeps returning Ok on the dead connection, the
# probe spins for 3 s); FIX = the script as it is (dispatch returns the protocol error at once). Exits 0 on pass, 1 on FAIL.
set -u
V=${1:?vendor dir}; WL=${2:?wayland store path}; W=${3:-$(mktemp -d /var/tmp/wldead.XXXXXX)}
F=$(cd "$(dirname "$0")/.." && pwd)/pkgs/illumos/graphics/cosmic-comp-vendor-fixup.sh
bad=0; ok() { echo "ok: $1"; }; no() { echo "FAIL: $1"; bad=1; }
for c in calloop calloop-wayland-source wayland-client wayland-backend; do [ -d "$V/$c" ] || { echo "FAIL: $V has no $c"; exit 1; }; done
WLLIB=$WL/lib/amd64; [ -e "$WLLIB/libwayland-server.so" ] || WLLIB=$WL/lib
export UMEM_OPTIONS=backend=mmap   # libumem's sbrk backend fails the build scripts' first mallocs (cosmic-apps.nix appWrap)
mkdir -p "$W" && cd "$W" || exit 1
export XDG_RUNTIME_DIR=$W/xrd; mkdir -p -m 0700 "$XDG_RUNTIME_DIR"   # the server's socket dir
sed '/^# 15\. calloop-wayland-source/,/^# re-stamp checksums/{/^# re-stamp checksums/!d;}' "$F" > neg-fixup.sh
grep -q 'wayland_to_calloop_error' "$F" || { echo "FAIL: no item 15 in $F"; exit 1; }
grep -q 'wayland_to_calloop_error' neg-fixup.sh && { echo "FAIL: item 15 not cut from the NEG script"; exit 1; }
for v in neg fix; do
  mkdir -p $v/vendor $v/src $v/.cargo
  for c in "$V"/*; do cp -RP "$c" $v/vendor/; done; chmod -R u+w $v/vendor
  s=$F; [ $v = neg ] && s=neg-fixup.sh
  bash "$s" "$W/$v/vendor" > $v.fixup.log 2>&1 || { echo "FAIL: $v fixup"; tail -3 $v.fixup.log; exit 1; }
done
[ "$(grep -c calloop-wayland-source fix/vendor/.illumos-edited)" -gt 0 ] && ! grep -q calloop-wayland-source neg/vendor/.illumos-edited ||
  { echo "FAIL: item 15 applied to the wrong copy"; exit 1; }
cat > killsrv.c <<'EOF'
#include <wayland-server.h>
#include <stdio.h>
static void bind_comp(struct wl_client *c, void *data, uint32_t ver, uint32_t id) {
    struct wl_resource *r = wl_resource_create(c, &wl_compositor_interface, 1, id);
    if (!r) { wl_client_post_no_memory(c); return; }
    wl_resource_post_error(r, 1, "test: corner radius too large");   /* fatal; the socket stays open */
}
int main(void) {
    struct wl_display *d = wl_display_create();
    const char *s = wl_display_add_socket_auto(d);
    if (!s) { perror("socket"); return 1; }
    printf("%s\n", s); fflush(stdout);
    wl_global_create(d, &wl_compositor_interface, 1, NULL, bind_comp);
    wl_display_run(d);
    return 0;
}
EOF
cc -m64 -o killsrv killsrv.c -I"$WL/include" -L"$WLLIB" -lwayland-server -Wl,-R,"$WLLIB" || { echo "FAIL: killsrv build"; exit 1; }
for v in neg fix; do
  cat > $v/Cargo.toml <<'EOF'
[package]
name = "wldead"
version = "0.1.0"
edition = "2021"
[dependencies]
calloop = "0.14"
calloop-wayland-source = "0.4.1"
wayland-client = "0.31"
EOF
  cat > $v/src/main.rs <<'EOF'
use calloop::EventLoop;
use calloop_wayland_source::WaylandSource;
use std::time::{Duration, Instant};
use wayland_client::globals::{registry_queue_init, GlobalListContents};
use wayland_client::protocol::{wl_compositor::WlCompositor, wl_registry::WlRegistry};
use wayland_client::{Connection, Dispatch, Proxy, QueueHandle};
struct St;
impl Dispatch<WlRegistry, GlobalListContents> for St {
    fn event(_: &mut Self, _: &WlRegistry, _: <WlRegistry as Proxy>::Event, _: &GlobalListContents, _: &Connection, _: &QueueHandle<Self>) {}
}
impl Dispatch<WlCompositor, ()> for St {
    fn event(_: &mut Self, _: &WlCompositor, _: <WlCompositor as Proxy>::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}
fn main() {
    let conn = Connection::connect_to_env().expect("connect");
    let (globals, queue) = registry_queue_init::<St>(&conn).expect("registry");
    let _c: WlCompositor = globals.bind(&queue.handle(), 1..=1, ()).expect("bind");
    let mut ev: EventLoop<St> = EventLoop::try_new().unwrap();
    WaylandSource::new(conn.clone(), queue).insert(ev.handle()).unwrap();
    let (t0, mut turns) = (Instant::now(), 0u64);
    while t0.elapsed() < Duration::from_secs(3) {
        turns += 1;
        if let Err(e) = ev.dispatch(Duration::from_millis(100), &mut St) {
            println!("EXIT after {turns} turns: {e}");
            std::process::exit(1);
        }
    }
    println!("SPIN {turns} turns in 3 s");
    std::process::exit(3);
}
EOF
  printf '[source.crates-io]\nreplace-with = "v"\n[source.v]\ndirectory = "%s"\n[net]\noffline = true\n' "$W/$v/vendor" > $v/.cargo/config.toml
  ( cd $v && CARGO_HOME=$W/$v/.cargo nice -n 19 cargo build --release -q -j 4 ) > $v.build.log 2>&1 || { no "$v build (see $W/$v.build.log)"; continue; }
  ./killsrv > srv.$v.out & SP=$!
  sleep 1
  WAYLAND_DISPLAY=$(head -1 srv.$v.out) LD_LIBRARY_PATH=$WLLIB timeout 20 $v/target/release/wldead > run.$v.out 2> run.$v.err
  echo "rc=$?" >> run.$v.out; kill $SP; wait $SP 2>/dev/null
  echo "$v: $(tr '\n' ' ' < run.$v.out) ($(wc -l < run.$v.err) stderr lines)"
done
grep -q '^EXIT after 1 turns: .*Protocol error 1 on object wl_compositor' run.fix.out && grep -q '^rc=1$' run.fix.out &&
  ok "FIX: dispatch returns the protocol error on the first turn" || no "FIX did not exit on the dead connection"
grep -q '^SPIN ' run.neg.out && grep -q '^rc=3$' run.neg.out &&
  ok "NEG: as vendored, dispatch keeps returning Ok on the dead connection (the check can fail)" || no "NEG did not spin"
[ $bad = 0 ] && { echo "RESULT PASS"; exit 0; } || { echo "RESULT FAIL"; exit 1; }
