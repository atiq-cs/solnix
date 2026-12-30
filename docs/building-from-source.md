# Building from source on a solnix host

A solnix host builds packages the way NixOS does.  `nix build` fetches a
package from cache.solnix.io when the cache has it, and otherwise builds it
locally from its recipe, using inputs the cache serves.  Nothing comes from
the host itself: no /usr/gnu, no /usr/gcc, no IPS package.  The compiler,
the illumos libc and userland, and the GNU tools are all store paths the
cache serves, just as NixOS builds everything above its bootstrap-tools.

This page says what that covers today, what needs the cache, what needs an
OpenIndiana build host, and how to tell which case you're in.  The numbers
come from main ff96d770 (2026-11-30) on x86_64, measured on a stock host
(the July AMI switched to main's cloud-ec2) as an unprivileged user.

## How to tell what a build will do

Ask Nix before you build:

```sh
nix build --dry-run solnix#tree
nix build --dry-run 'git+https://codeberg.org/solnix/solnix.git?ref=main&rev=<rev>#<attr>'
```

"will be fetched" lists what comes from the cache.  "will be built" lists
what your host compiles.  A short list (the package and its `-src` or
tarball drv) means a normal local build.  If the list names `rust-1.99.0`
or `rust-1.99.1`, or `illumos-kernel-nd`, read the sections below first.

To check one store path by hand:

```sh
curl -s -o /dev/null -w '%{http_code}\n' https://cache.solnix.io/<32-char hash>.narinfo   # 200 = served
```

## What a stock host builds today

At main ff96d770, 935 of the 1960 x86 packages are served and 1025 are not.
Of those 1025:

| what | count | builds on a stock host? |
|---|---|---|
| leaves: the package plus its source drv | 750 | yes: seconds to minutes each |
| cargo apps (they need rust 1.99.0 and 1.99.1, unserved at this rev) | 249 | yes, but the host first builds both rust compilers (hours, about 20 GB) |
| a few real inputs (fprintd, nix_2_34, nixd, nvidia-oss-modules) | 10 | yes |
| the bootstrap seed and gate slices (rtld, illumos-early, base-tools, sys, ...) and kernelNdSof | 16 | rtld, early and sys build from served inputs; the seed attrs and anything needing a kernel build need an OI host (below) |

Measured builds (user bu, `nix build --rebuild` for served packages, which
rebuilds locally and compares the bytes with the cache's):

| builder | package | result |
|---|---|---|
| autotools | tree, jq | same bytes as the cache, 11 s and 17 s |
| cmake | cjson; libblake3 (unserved) | same bytes, 9 s; built, 3 s |
| meson + ninja | pixman | same bytes, 22 s |
| perl (MakeMaker) | pgformatter | same bytes, 3 s |
| go | 40 unserved leaves (act3, actionlint, age, bazelisk, ...) | all 40 built, 2-40 s each |
| kernel driver (no kernel build) | iwm-driver (unserved), tphkey-driver (unserved) | built, 8 s and about 90 s |
| the whole system | main's cloud-ec2 toplevel | 74 drvs built in 68 s; the host booted it |

## What needs the cache

The cache is what makes a host independent of the OI build host.  These
must be served for a stock host to build everything above them:

- **The bootstrap**: gcc 15.3.0 and gcc 14.3.0 (with their -lib outputs),
  libc, ld, illumos-userland, solnix-seed-build-tools, and the GNU tools
  they were built with.  They are served at main.
- **rust 1.99.0 and 1.99.1** (`rust1990`, `rust199`) at the rev you build.
  A host can build them from the fixed-output rust 1.98 bootstrap tarballs,
  but it takes hours.  At main ff96d770 they are not served: the newest
  main rev whose rust199 is served is 9781c927 (2026-11-21).
- **The kernel** (`illumos-kernel-nd`) at the rev you build, if you build a
  driver against it.

## What needs an OpenIndiana build host

Two things still build only on the OI host, and nothing a user installs
reaches them except through the cache:

- **The seed** (`bash-seed`, `findutils-seed`, `gnupatch-seed`,
  `perl-seed`, `base-tools`): these are built by the IPS gcc 14
  (`/usr/gcc/14`) with `buildTools = [ ]`.  They exist to produce the
  bootstrap above.  NixOS's bootstrap-tools are the same idea.
- **The kernel** (`kernelNd`, `kernelNdSof`): it needs the illumos build
  tools in /opt/onbld (dmake, ctfconvert).  A kernel driver built against a
  served kernel (iwm, tphkey) is an ordinary build.

A recipe that names /usr/gnu/bin in its PATH does not by itself need the OI
host: a missing PATH directory is skipped, and the store tools come first.
The test is to build it on a stock host.

## Known problem: fetches that hang

nix 2.24.15 can hang forever building a package whose source is fetched by
`builtin:fetchurl` while it is also downloading an input from the cache.
The fetch runs in a child forked from the multithreaded nix process and
inherits a lock that a parent thread held.  Two kinds are known:

- **curl's one-time init** (`pthread_once` in the child's stack).  On a
  fresh host this hit 2 of the first 3 such builds.  nix-illumos-patches
  224/0012 fixes it; it ships with the w13 wave.
- **Other locks a parent thread holds mid-download**: nix's own interrupt
  callback mutex, OpenSSL's provider lock, libnsl's resolver mutex.  0012
  does not cover these.  With 0012, 3 of 300 stress trials (16 https
  fetches beside 10 downloads from the cache) left one fetch hung; ordinary
  first builds (52 of them) never hung.  The fix, running the fetch in a
  freshly exec'd nix, is held for the wave after w13 (224/0013).  Upstream
  Nix (master 593675c7, 2026-11-30) still runs builtin builders in the
  forked child.

If a build sits with no output and no CPU, look at the build user's
process:

```sh
pgrep -u nixbld1,nixbld2,nixbld3,nixbld4 -l
pstack <pid> | grep -E 'pthread_once|CRYPTO_THREAD|getipnodebyname|lwp_park'
```

Killing that process fails the build; run the same `nix build` again and
it normally completes.
