#!/usr/bin/env bash
# test-ksensor-user.sh [<sensor node>] -- scripts/patches/0039: a user who is not root may read a ksensor(4D) node, and
# nobody may open one for writing.  Runs on a booted solnix host as root; the checks themselves run as nobody.  It is
# os-tests' ksensor_user (in the patch) for a system that ships no os-tests.
#
# With no argument it loads ksensor_test (add_drv, as os-tests' ksensor_init does) and reads
# /dev/sensors/test/test.temp.0.1 (23 C at granularity 4: 5.75 C).  Wants, as nobody: an O_RDONLY open, SENSOR_IOCTL_KIND
# reads kind 1 (temperature), SENSOR_IOCTL_SCALAR reads a value, and O_RDWR and O_WRONLY are refused.  Exit 0 = all of
# them; 1 = a check failed (it says which).
#
# Negative control: on a kernel without 0039, the nobody open fails with EPERM (the node 0444) or EACCES (the stock
# 0600 node), so the run exits 1.
set -u
node=${1:-/dev/sensors/test/test.temp.0.1}
[ "$(id -u)" = 0 ] || { echo "test-ksensor-user: run as root (it drops to nobody for the checks)" >&2; exit 2; }
if [ $# = 0 ] && [ ! -e "$node" ]; then
  add_drv ksensor_test >/dev/null 2>&1 || true
  devfsadm -i ksensor_test >/dev/null 2>&1 || true
fi
[ -e "$node" ] || { echo "test-ksensor-user: no sensor node $node" >&2; exit 2; }
echo "node: $(ls -lL "$node")"
# The ioctl numbers and the scalar layout are <sys/sensors.h>'s: SENSOR_IOCTL ('s'<<24 | 'e'<<16 | 'n'<<8), KIND 1,
# SCALAR 2; sensor_ioctl_kind_t is two uint64s, sensor_ioctl_scalar_t is unit u32, gran i32, prec u32, pad u32, value i64.
su nobody -c "/usr/bin/env perl - '$node'" <<'PERL'
use strict; use warnings; use Fcntl;
my $node = shift; my $bad = 0;
my $base = (ord('s') << 24) | (ord('e') << 16) | (ord('n') << 8);
sub check { my ($ok, $what) = @_; print(($ok ? "PASS" : "FAIL"), " $what\n"); $bad++ unless $ok; }
print "uid $<\n";
check($< != 0, "running as a user other than root");
my $fh;
my $opened = sysopen($fh, $node, O_RDONLY);
check($opened, "O_RDONLY open" . ($opened ? "" : " ($!)"));
if ($opened) {
  my $kind = "\0" x 16;
  my $r = ioctl($fh, $base | 1, $kind);
  my ($k) = unpack("Q", $kind);
  check($r && $k == 1, "SENSOR_IOCTL_KIND reads temperature (kind " . ($r ? $k : "error $!") . ")");
  my $sc = "\0" x 24;
  $r = ioctl($fh, $base | 2, $sc);
  my ($unit, $gran, $prec, $pad, $value) = unpack("L l L L q", $sc);
  check($r && $gran != 0, "SENSOR_IOCTL_SCALAR reads a value" . ($r ? " ($value / $gran, unit $unit)" : " (error $!)"));
  close($fh);
}
for my $f ([O_RDWR, "O_RDWR"], [O_WRONLY, "O_WRONLY"]) {
  my $w;
  my $ok = sysopen($w, $node, $f->[0]);
  check(!$ok, "$f->[1] open refused" . ($ok ? "" : " ($!)"));
  close($w) if $ok;
}
exit($bad ? 1 : 0);
PERL
r=$?
[ $r = 0 ] && echo "test-ksensor-user: all checks passed" || echo "test-ksensor-user: FAILED"
exit $r
