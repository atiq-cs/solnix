#!/bin/bash
# fixinc.sh <out dir>: fixincludes for libc++ on illumos, as GCC's fixincludes does for libstdc++ on Solaris.
# The gate's iso/math_iso.h declares float and long double overloads (and abs) inline in namespace std; libc++
# defines its own in std::__math, so every std::ldexp(float) is ambiguous.  libc++ expects a C library that leaves
# std alone (glibc), so the shim hides the header's C++ block when libc++ is in use.  The shim goes ahead of the gate
# headers (-isystem); the real fix belongs in the gate header (guard the block with !defined(_LIBCPP_VERSION)).
set -eu
O=$1; I=${GATE_INC:-/nix/store/601ihrx7zwba8xhx8zqkk2gfbwjjviac-illumos-gate-proto/usr/include}
mkdir -p "$O"/iso
# The C++ block is the second `#if __cplusplus >= 199711L` (the first only declares the float variants in ::).
awk 'BEGIN{n=0} /^#if __cplusplus >= 199711L$/ {n++; if (n==2) {print "#if __cplusplus >= 199711L && !defined(_LIBCPP_VERSION)"; next}} {print}' \
  "$I"/iso/math_iso.h > "$O"/iso/math_iso.h
[ "$(grep -c '!defined(_LIBCPP_VERSION)' "$O"/iso/math_iso.h)" = 1 ] || { echo "fixinc: math_iso.h layout changed" >&2; exit 1; }
