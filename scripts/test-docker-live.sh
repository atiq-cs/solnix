#!/usr/bin/env bash
# test-docker-live.sh <solnix-tree> <phase> (root on an EC2 solnix host; zones are OS-level, no KVM).
# virtualisation.docker end to end: a toplevel = configurations/cloud-ec2.nix + virtualisation.docker with one native image (jq),
# staged as a boot-once BE (as test-zones-live.sh: a live `test` switch does not re-lay /etc), then after the operator's reboot:
#   up: site/solnix-dockerd online; `docker version` / `info` / `images` against /var/run/docker.sock; `docker run --rm jq
#       echo hi` prints hi and leaves no zone or container behind; create/start/ps/logs/exec/stop/rm on a long-running
#       container; NEG: an endpoint solnix-dockerd does not implement (POST /build, `docker pull`) answers a Docker-style
#       error within seconds, not a hang, and an unknown image is "No such image".
# Phases: build | stage | up (after reboot).
S=$1 PH=$2; O=/var/tmp/zones2/dlive; mkdir -p $O
export PATH=/run/current-system/sw/bin:/usr/bin:/usr/sbin:/sbin
rl() { ls -ld "$1" | sed 's/.* -> //'; }	# no readlink(1) on solnix
ok() { echo "ok: $1" | tee -a $O/result; }; fail() { echo "FAIL: $1" | tee -a $O/result; }
case $PH in
build)
  cat > $O/live.nix <<EOF
{ pkgs, ... }: { imports = [ $S/configurations/cloud-ec2.nix ];
  networking.hostName = "zones2-docker";
  virtualisation.docker = { enable = true; images.jq = { path = pkgs.solnix.jq; cmd = [ "jq" "--version" ]; }; };
}
EOF
  nix build --out-link $O/top --impure --expr "let f = builtins.getFlake \"git+file://$S\"; in (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { }; modules = [ $O/live.nix ]; }).config.system.build.toplevel" > $O/build.log 2>&1 \
    && echo "built: $(rl $O/top)" || { tail -5 $O/build.log; exit 1; } ;;
stage)
  cur=$(beadm list -H | awk -F';' '$3 ~ /R/ {print $1}' | head -1)
  $O/top/bin/switch-to-configuration boot $(rl $O/top) > $O/stage.log 2>&1; r=$?
  new=$(beadm list -H | awk -F';' '$3 ~ /R/ {print $1}' | head -1)
  [ $r = 0 ] && [ -n "$new" ] && [ "$new" != "$cur" ] && beadm activate "$cur" && beadm activate -t "$new" && echo "stage: staged $new boot-once (default $cur)" \
    || { echo "stage FAILED rc=$r cur=$cur new=$new"; tail -5 $O/stage.log; exit 1; } ;;
up)
  : > $O/result
  echo "booted $(rl /run/current-system) BE $(beadm list -H | awk -F';' '$3 ~ /N/ {print $1}')" >> $O/result
  [ "$(rl /run/current-system)" = "$(rl $O/top)" ] && ok "running the docker generation" || fail "not running top"
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do [ "$(svcs -H -o state site/solnix-dockerd 2>/dev/null)" = online ] && [ -S /var/run/docker.sock ] && break; sleep 5; done
  [ "$(svcs -H -o state site/solnix-dockerd)" = online ] && ok "site/solnix-dockerd online" || { fail "solnix-dockerd: $(svcs -H -o state site/solnix-dockerd)"; tail -5 /var/svc/log/site-solnix-dockerd:default.log; exit 1; }
  docker version > $O/version.out 2>&1 && grep -q "API version: *1.44" $O/version.out && grep -q "OS/Arch: *illumos/amd64" $O/version.out \
    && ok "docker version: client 29.9.2, server API 1.44 illumos/amd64" || fail "docker version: $(tr '\n' ' ' < $O/version.out | cut -c1-300)"
  docker info --format '{{.Driver}} {{.OSType}} {{.Images}}' > $O/info.out 2>&1; [ "$(cat $O/info.out)" = "zones illumos 1" ] && ok "docker info: zones illumos 1 image" || fail "docker info: $(cat $O/info.out)"
  docker images --format '{{.Repository}}:{{.Tag}}' > $O/images.out 2>&1; grep -qx "jq:latest" $O/images.out && ok "docker images lists jq:latest" || fail "images: $(cat $O/images.out)"
  # the brief's case: docker run --rm <native image> echo hi
  z0=$(zoneadm list -c | grep -c .)
  t0=$(date +%s); docker run --rm jq echo hi > $O/run.out 2> $O/run.err; r=$?; t1=$(date +%s)
  [ $r = 0 ] && [ "$(cat $O/run.out)" = hi ] && ok "docker run --rm jq echo hi -> hi (rc 0, $((t1-t0)) s)" || fail "run: rc=$r out=$(cat $O/run.out) err=$(head -3 $O/run.err | tr '\n' ' ')"
  sleep 2; [ "$(zoneadm list -c | grep -c .)" = "$z0" ] && [ -z "$(docker ps -aq)" ] && ok "--rm left no zone and no container" || fail "--rm left: $(zoneadm list -cp | tr '\n' ' ') ps: $(docker ps -aq)"
  docker run --rm jq > $O/run2.out 2>&1 && grep -q "^jq-1.8" $O/run2.out && ok "the image's default cmd runs its store path (jq --version: $(head -1 $O/run2.out))" || fail "default cmd: $(head -2 $O/run2.out)"
  docker run --rm jq sh -c 'exit 7'; r=$?; [ $r = 7 ] && ok "exit status propagates (7)" || fail "exit status: $r"
  # lifecycle on a long-running container
  id=$(docker create --name lc jq sh -c 'echo started; echo to-stderr >&2; sleep 600' 2> $O/create.err); [ -n "$id" ] && ok "create -> ${id:0:12}" || fail "create: $(head -2 $O/create.err)"
  docker start lc > /dev/null 2> $O/start.err && ok "start" || fail "start: $(head -2 $O/start.err)"
  docker ps --format '{{.Names}} {{.State}}' | grep -qx "lc running" && ok "ps shows lc running" || fail "ps: $(docker ps -a --format '{{.Names}} {{.State}}' | tr '\n' ' ')"
  sleep 2; docker logs lc > $O/logs.out 2> $O/logs.err; grep -qx started $O/logs.out && grep -qx to-stderr $O/logs.err && ok "logs: stdout and stderr streams" || fail "logs: out=$(cat $O/logs.out) err=$(cat $O/logs.err)"
  docker exec lc uname -s > $O/exec.out 2>&1 && [ "$(cat $O/exec.out)" = SunOS ] && ok "exec lc uname -s -> SunOS (in the zone)" || fail "exec: $(cat $O/exec.out)"
  [ "$(docker exec lc /usr/bin/zonename)" = "$(zoneadm list -cp | awk -F: '$2 ~ /^dk/{print $2}' | head -1)" ] && ok "exec runs inside the container's zone ($(docker exec lc /usr/bin/zonename))" || fail "zonename"
  docker exec lc touch /nix/store/zones2-write-test 2> /dev/null; [ -e /nix/store/zones2-write-test ] && fail "the container wrote into the GZ store" || ok "the GZ store is read-only in the container"
  t0=$(date +%s); docker stop lc > /dev/null 2>&1; t1=$(date +%s); docker ps -a --format '{{.Names}} {{.State}}' | grep -qx "lc exited" && ok "stop ($((t1-t0)) s) -> exited" || fail "stop: $(docker ps -a --format '{{.Names}} {{.State}} {{.Status}}' | tr '\n' ' ')"
  docker rm lc > /dev/null 2>&1 && [ -z "$(docker ps -aq)" ] && [ "$(zoneadm list -c | grep -c .)" = "$z0" ] && ok "rm: container and zone gone" || fail "rm: $(docker ps -aq) $(zoneadm list -cp | tr '\n' ' ')"
  # negative controls: Docker-style errors, fast, no hang
  t0=$(date +%s); bash -c '(sleep 20; kill $$) & exec curl -s --unix-socket /var/run/docker.sock -X POST -w " HTTP=%{http_code}" http://localhost/v1.44/build' > $O/neg1.out 2>&1; t1=$(date +%s)
  grep -q '"message":"solnix-dockerd: POST /build is not implemented' $O/neg1.out && grep -q "HTTP=501" $O/neg1.out && [ $((t1-t0)) -lt 5 ] \
    && ok "NEG: POST /build -> 501 {\"message\": ...} in $((t1-t0)) s" || fail "NEG build: $(cat $O/neg1.out) ($((t1-t0)) s)"
  t0=$(date +%s); docker pull alpine > $O/neg2.out 2>&1; r=$?; t1=$(date +%s)
  [ $r != 0 ] && grep -q "pull is not implemented" $O/neg2.out && [ $((t1-t0)) -lt 10 ] && ok "NEG: docker pull -> error rc $r in $((t1-t0)) s: $(head -1 $O/neg2.out | cut -c1-120)" || fail "NEG pull: rc=$r $(head -2 $O/neg2.out) ($((t1-t0)) s)"
  docker run --rm nosuchimage echo x > $O/neg3.out 2>&1; r=$?; [ $r != 0 ] && grep -q -e "No such image" -e "Unable to find image" $O/neg3.out && ok "NEG: unknown image -> rc $r: $(tail -1 $O/neg3.out | cut -c1-120)" || fail "NEG image: rc=$r $(head -2 $O/neg3.out)"
  ;;
esac
