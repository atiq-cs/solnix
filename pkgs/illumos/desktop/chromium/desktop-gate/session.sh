#!/usr/bin/bash
# session.sh <workdir> (chr9-b1, as an ordinary user): weston 15 headless (pixman) on wayland-0, then cosmic-comp
# (winit backend, software GL) as its client: med2's nested COSMIC session.  Prints the cosmic-comp socket name
# into <workdir>/socket and the two pids into <workdir>/pids.  Caller kills them.
set -u
W=${1:?workdir}
WS=/nix/store/y18b776pnyr49vr5bna1b94xlcwphdv7-weston-15.0.1
CC=/nix/store/sz5b9lmlaj93ai5hmrjgz6j5gyc8yyx5-cosmic-comp-1.11.0/bin/cosmic-comp
XKB=/nix/store/rjshq5rvylrzn3s9vaqb86ip8dqbjj9i-xkeyboard-config-2.43/share/X11/xkb
mkdir -p "$W/xdg" "$W/home"
chmod 700 "$W/xdg"
env -i PATH=/usr/bin XDG_RUNTIME_DIR="$W/xdg" XKB_CONFIG_ROOT=$XKB $WS/bin/weston --backend=headless \
  --renderer=pixman --shell=desktop --socket=wayland-0 --idle-time=0 --fake-seat --width=1280 --height=800 \
  > "$W/weston.log" 2>&1 &
WP=$!
for _ in $(seq 10); do [ -S "$W/xdg/wayland-0" ] && break; sleep 1; done
env -i PATH=/usr/bin HOME="$W/home" XDG_RUNTIME_DIR="$W/xdg" WAYLAND_DISPLAY=wayland-0 XKB_CONFIG_ROOT=$XKB \
  LIBGL_ALWAYS_SOFTWARE=1 RUST_LOG=warn $CC > "$W/comp.log" 2>&1 &
CP=$!
CS=""
for _ in $(seq 30); do
  for s in "$W"/xdg/wayland-[1-9]; do [ -S "$s" ] && CS=${s##*/}; done
  [ -n "$CS" ] && break; sleep 1
done
echo "$WP $CP" > "$W/pids"
echo "$CS" > "$W/socket"
[ -n "$CS" ] || { echo "no cosmic-comp socket"; tail -5 "$W/comp.log"; exit 1; }
echo "session up: weston $WP, cosmic-comp $CP on $CS"
