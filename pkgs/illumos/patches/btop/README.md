# btop-1845-sunos.patch

illumos support for btop 1.4.8: a SunOS collector (`src/sunos/btop_collect.cpp`, kstat, procfs and
`SIOCGLIFCONF`), the CMake branch that builds it and links `kstat socket nsl`, and `sigaction()` for
btop's signal handlers.  On illumos `signal()` has System V semantics and resets a handler after its
first delivery, which would kill btop on the second resize.

Source: upstream pull request https://github.com/aristocratos/btop/pull/1845 ("illumos/Solaris
platform support", by Alex Gorouvein; open on 2026-11-19), head commit
85e70cda8781771bf9376425a7a2936a741b8f17, as GitHub's PR diff against main 5d03929a.  Licence: Apache-2.0,
as btop.  The PR's author marks it AI-generated, and an OpenIndiana user reports testing it there.

What it carries: only the hunks a CMake build uses.  These are `CMakeLists.txt`, `src/btop.cpp`, and
`src/sunos/btop_collect.cpp`, each byte-identical to the file at 85e70cda once applied to v1.4.8.  It drops
the PR's `.gitignore` and `Makefile` hunks, plus `src/sunos/s10compat.c`, a set of libc shims for running
an illumos-built binary on Solaris 10.

Drop it once a btop release includes #1845 or its successor.
