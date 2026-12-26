#!/usr/bin/env perl
# Age out old files under a world-writable directory, as systemd-tmpfiles does
# for /var/tmp on NixOS.  The walk changes into each real subdirectory, checks
# where it landed, and removes entries by single names, so a local user cannot
# steer it out of the directory.
use strict;
use warnings;
use Fcntl qw(:DEFAULT :mode :flock);
use Getopt::Long;

my ($dry, $verbose, $now) = (0, 0, time);
GetOptions('n' => \$dry, 'v' => \$verbose, 'now=i' => \$now)
    or die "usage: tmp-age.pl [-n] [-v] [--now <epoch>] <dir> <age-seconds>\n";
my ($top, $age) = @ARGV;
die "usage: tmp-age.pl [-n] [-v] [--now <epoch>] <dir> <age-seconds>\n"
    unless defined $top && defined $age && $age =~ /^\d+$/ && $age > 0;
my $cutoff = $now - $age;
my $topdev;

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
sub locked {
    my ($name, $st) = @_;
    sysopen(my $fh, $name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return 0;
    my @in = stat($fh);
    return 1 unless @in && $in[0] == $st->[0] && $in[1] == $st->[1];
    return !flock($fh, LOCK_SH | LOCK_NB);
}

# Walk the current directory, which the caller has verified.  Every name used
# in a system call is a single component relative to it; $path is for messages.
sub walk {
    my ($path, $depth) = @_;
    opendir(my $dh, '.') or do { warn "tmp-age: opendir $path: $!\n"; return; };
    my @names = grep { $_ ne '.' && $_ ne '..' } readdir($dh);
    for my $name (sort @names) {
        my @st = lstat($name) or next;
        # Never cross into another file system mounted below the directory.
        next if $st[0] != $topdev;    # guard:mount
        if (S_ISDIR($st[2])) {
            next if $depth >= 256;
            walk("$path$name/", $depth + 1) if entered($name, \@st);
            chdir($dh) or die "tmp-age: cannot return to $path: $!\n";
            # A directory goes only when empty, and old by the times read
            # before the descent (removing its entries has just changed them).
            next if $st[9] >= $cutoff || $st[10] >= $cutoff;    # guard:dirage
            note("rmdir $path$name (if empty)");
            next if $dry;
            rmdir($name) or $!{ENOTEMPTY} or $!{EEXIST} or warn "tmp-age: rmdir $path$name: $!\n";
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
        unlink($name) or warn "tmp-age: unlink $path$name: $!\n";
    }
    closedir($dh);
}

chdir($top) or die "tmp-age: chdir $top: $!\n";
$topdev = (stat('.'))[0];
walk("$top/", 0);
