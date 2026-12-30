#!/bin/sh
# clang-tools-wrapper.sh -- bin/clangd of clang-tools (./parts.nix).  It names no compiler, so the published closure carries
# no toolchain: clangd learns the system headers the way it does on any distribution, by asking the compiler a compile
# command names (`<cc> -E -v`).  clangd only runs a compiler that --query-driver allows, and it matches the path as PATH
# spells it, not the resolved store path, so the defaults are the dirs a solnix user's compilers are found in: the store,
# the user's and the system's profiles.  A user's --query-driver adds to these (clangd merges the list).
# --resource-dir: LLVM's illumos getMainExecutable() reads /proc/self/execname, which illumos lacks, so clangd cannot find
# its builtin headers from its own path unless it was started through PATH.
exec @out@/bin/clangd-unwrapped --resource-dir=@out@/lib/clang/@major@ \
  "--query-driver=/nix/store/*/bin/*,$HOME/.nix-profile/bin/*,$HOME/.local/state/nix/profile/bin/*,/etc/profiles/per-user/*/bin/*,/run/current-system/sw/bin/*,/nix/var/nix/profiles/*/bin/*" \
  "$@"
