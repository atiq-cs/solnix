#!/usr/bin/env perl
# tmp-age: age out a world-writable directory the way systemd-tmpfiles ages
# /var/tmp on NixOS (modules/config/tmp-age.nix runs it as an SMF service).
#
#   tmp-age.pl [-n] [-v] [--now <epoch>] [--delay <s> --every <s>] <dir> <age-seconds>
#
# Rules, each as systemd v261 src/tmpfiles/tmpfiles.c dir_cleanup() has it:
# - a regular file, symlink, or FIFO is removed when its atime, mtime, and
#   ctime are all older than the age; a symlink is judged and unlinked as
#   itself and never followed;
# - a directory is removed when it is empty after the pass and was old before;
# - a file another process holds a BSD lock on is kept, a file that is only
#   open is not; sticky-bit files, sockets, doors, and device nodes are kept;
# - nothing on another file system is entered or removed.
#
# It runs as root in a directory any user can write to, so it must not be led
# out of it: illumos find -delete reopens each entry by its full path, and a
# user who swaps a directory for a symlink at the right moment redirects the
# unlink.  Here the walk changes into each real subdirectory, checks where it
# landed, and removes entries by single names relative to that directory.
#
# -n prints what would go and removes nothing; --now sets the clock (tests).
use strict;
use warnings;
use Fcntl qw(:DEFAULT :mode :flock);
use Getopt::Long;

my $usage = "usage: tmp-age.pl [-n] [-v] [--now <epoch>] [--delay <s> --every <s>] <dir> <age-seconds>\n";
my ($dry, $verbose, $now, $delay, $every) = (0, 0, undef, 0, undef);
GetOptions('n' => \$dry, 'v' => \$verbose, 'now=i' => \$now, 'delay=i' => \$delay, 'every=i' => \$every)
    or die $usage;
my ($top, $age) = @ARGV;
die $usage unless defined $top && $top =~ m{^/} && defined $age && $age =~ /^\d+$/ && $age > 0;
my ($cutoff, $topdev, $files, $dirs);

sub note { print "@_\n" if $verbose || $dry; }

# Change into the subdirectory $name of the current directory, and say whether
# we arrived in the directory lstat saw.  Between the lstat and the chdir its
# owner can replace it with a symlink to anywhere; then "." is some other
# directory and nothing may be touched there.  The caller returns by fchdir.
sub entered {
    my ($name, $st) = @_;
    # test:swap (scripts/test-tmp-age.sh replaces the directory with a symlink here)
    chdir($name) or return 0;
    my @in = stat('.');
    return 0 unless @in && $in[0] == $st->[0] && $in[1] == $st->[1];    # guard:cwd
    return 1;
}

# Say whether another process holds a BSD lock (flock) on the regular file
# $name, which is how a program tells the ager to keep a file it still uses.
# A file that is merely open is not protected.  The open cannot follow a
# symlink or block on a FIFO swapped in after the lstat, and the handle must be
# the file lstat saw.  A file that cannot be opened counts as not locked.
# illumos grants flock(LOCK_EX) on a read-only descriptor (F_FLOCK goes through
# ofdlock(), which checks the open mode only for F_OFD_SETLK), as Linux does.
sub locked {
    my ($name, $st) = @_;
    sysopen(my $fh, $name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return 0;
    my @in = stat($fh);
    return 1 unless @in && $in[0] == $st->[0] && $in[1] == $st->[1];
    return !flock($fh, LOCK_EX | LOCK_NB);
}

# Walk the current directory, which the caller has verified.  Every name used
# in a system call is a single component relative to it; $path is for messages.
sub walk {
    no warnings 'recursion';
    my ($path, $depth) = @_;
    opendir(my $dh, '.') or do { warn "tmp-age: opendir $path: $!\n"; return; };
    my @names = grep { $_ ne '.' && $_ ne '..' } readdir($dh);
    for my $name (sort @names) {
        my @st = lstat($name) or next;
        # Never cross into another file system mounted below the directory.
        next if $st[0] != $topdev;    # guard:mount
        if (S_ISDIR($st[2])) {
            next if $depth >= 256;    # as systemd; each level holds one open directory
            walk("$path$name/", $depth + 1) if entered($name, \@st);
            chdir($dh) or die "tmp-age: cannot return to $path: $!\n";
            # A directory goes only when empty, and old by the times read
            # before the descent (removing its entries has just changed them).
            next if $st[9] >= $cutoff || $st[10] >= $cutoff;    # guard:dirage
            note("rmdir $path$name (if empty)");
            next if $dry;
            rmdir($name) ? $dirs++ : $!{ENOTEMPTY} || $!{EEXIST} || warn "tmp-age: rmdir $path$name: $!\n";
            next;
        }
        # Only regular files, symlinks, and FIFOs are aged.  Sockets, doors,
        # and device nodes are left alone, and so is a file with the sticky bit.
        next unless S_ISREG($st[2]) || S_ISLNK($st[2]) || S_ISFIFO($st[2]);    # guard:type
        next if !S_ISLNK($st[2]) && ($st[2] & S_ISVTX);    # guard:sticky
        # An entry stays while any of its three times is younger than the age.
        next if $st[8] >= $cutoff;     # guard:atime
        next if $st[9] >= $cutoff;     # guard:mtime
        next if $st[10] >= $cutoff;    # guard:ctime
        next if S_ISREG($st[2]) && locked($name, \@st);    # guard:lock
        note("unlink $path$name");
        next if $dry;
        unlink($name) ? $files++ : warn "tmp-age: unlink $path$name: $!\n";
    }
    closedir($dh);
}

# One pass over $top.  The age is measured from the start of the pass.
sub pass {
    ($cutoff, $files, $dirs) = (($now // time) - $age, 0, 0);
    chdir($top) or do { warn "tmp-age: chdir $top: $!\n"; return; };
    $topdev = (stat('.'))[0];
    walk("$top/", 0);
    chdir('/');
    print "tmp-age: $top: removed $files files and $dirs directories older than $age s\n" unless $dry;
}

# Without --every: one pass.  With it (the SMF service): wait --delay seconds,
# then a pass every --every seconds, counted from the end of the last one.
$| = 1;
if (!defined $every) { pass(); exit 0; }
sleep($delay);
while (1) { pass(); sleep($every); }
