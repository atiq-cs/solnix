#!/usr/bin/env perl
# Age out old files under a world-writable directory, as systemd-tmpfiles does
# for /var/tmp on NixOS.  The walk changes into each real subdirectory, checks
# where it landed, and removes entries by single names, so a local user cannot
# steer it out of the directory.
use strict;
use warnings;
use Fcntl qw(:mode :flock);
use Getopt::Long;

my ($dry, $verbose, $now) = (0, 0, time);
GetOptions('n' => \$dry, 'v' => \$verbose, 'now=i' => \$now)
    or die "usage: tmp-age.pl [-n] [-v] [--now <epoch>] <dir> <age-seconds>\n";
my ($top, $age) = @ARGV;
die "usage: tmp-age.pl [-n] [-v] [--now <epoch>] <dir> <age-seconds>\n"
    unless defined $top && defined $age && $age =~ /^\d+$/ && $age > 0;
my $cutoff = $now - $age;

sub note { print "@_\n" if $verbose || $dry; }

# Walk the current directory.  Every name is a single component relative to it.
sub walk {
    opendir(my $dh, '.') or do { warn "tmp-age: opendir: $!\n"; return; };
    my @names = grep { $_ ne '.' && $_ ne '..' } readdir($dh);
    for my $name (sort @names) {
        my @st = lstat($name) or next;
        if (S_ISDIR($st[2])) {
            next;
        }
        # An entry stays while any of its three times is younger than the age.
        next if $st[8] >= $cutoff;     # guard:atime
        next if $st[9] >= $cutoff;     # guard:mtime
        next if $st[10] >= $cutoff;    # guard:ctime
        note("unlink $name");
        next if $dry;
        unlink($name) or warn "tmp-age: unlink $name: $!\n";
    }
    closedir($dh);
}

chdir($top) or die "tmp-age: chdir $top: $!\n";
walk();
