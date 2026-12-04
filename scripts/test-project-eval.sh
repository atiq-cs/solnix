#!/usr/bin/env bash
# test-project-eval.sh -- /etc/project at EVAL time (no illumos needed; run on floki or werk):
#  - solnix.staffProjectAttributes unset: the file is project.stock byte for byte;
#  - set: the attributes land on the stock group.staff line in place, joined with ";", and nowhere else;
#  - solnix.projects still appends after the stock lines either way.
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; bad=0
ev() { nix eval --raw --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($1) ]; }).config; in c.environment.generatedEtc.project" 2>&1; }
check() { # check <name> <module> <expected file contents>
	got=$(ev "$2"; echo x); got=${got%x}
	if [ "$got" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1"; printf '  got:\n%s\n' "$got"; bad=1; fi; }
stock=$(cat "$F/modules/config/project.stock"; echo x); stock=${stock%x}
attrs='[ "project.max-shm-ids=(privileged,4096,deny)" "project.max-sem-ids=(privileged,4096,deny)" ]'
staff='group.staff:10::::project.max-shm-ids=(privileged,4096,deny);project.max-sem-ids=(privileged,4096,deny)'
check "unset: the stock file byte for byte" '{ }' "$stock"
check "set: the attributes on group.staff in place" "{ solnix.staffProjectAttributes = $attrs; }" \
	"${stock/group.staff:10::::/$staff}"
check "set + projects: projects still append after the stock lines" \
	"{ solnix.staffProjectAttributes = $attrs; solnix.projects = [ \"user.x:100::::\" ]; }" \
	"${stock/group.staff:10::::/$staff}user.x:100::::
"
# NEG: one group.staff line only (a second one would be shadowed by the first).
n=$(ev "{ solnix.staffProjectAttributes = $attrs; }" | grep -c '^group.staff:')
if [ "$n" = 1 ]; then echo "ok: NEG exactly one group.staff line"; else echo "FAIL: $n group.staff lines"; bad=1; fi
exit $bad
