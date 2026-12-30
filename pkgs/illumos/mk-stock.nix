# mk-stock.nix -- the gate's /etc and /var as shipped, made fit for the store (the `stock` slice; pkgs/illumos/default.nix
# describes the three changes). A function so the x86 and aarch64 sets share one recipe.
#   gate:   the gate proto store path.
#   world:  the relocated userland (mk-proto-world.nix) the stock ELF helpers get their RUNPATH onto.
#   links:  the gate's dangling /etc /var compatibility links, as a tsv (data/stock-links.tsv); the build fails on a mismatch.
{ gate, world, links, system ? "x86_64-solaris" }:

derivation {
    name = "illumos-stock-etc-var"; pname = "illumos-stock-etc-var"; inherit system gate;
    inherit world;
    inherit links;
    builder = "/usr/bin/bash";
    args = [ "-c" ''
      set -eu
      cd "$gate"; /usr/bin/mkdir -p "$out"; /usr/bin/tar cf - etc var | (cd "$out" && /usr/bin/tar xf -)
      cd "$out"
      # The links: every relative link whose target is not inside the tree must be listed, and vice versa.
      /usr/bin/find etc var -type l | /usr/bin/sort | while read -r l; do
        t=$(/usr/bin/ls -l "$l" | /usr/bin/sed 's/.* -> //')
        ( cd "$(/usr/bin/dirname "$l")" && [ -e "$t" ] ) || printf '%s\t%s\n' "$l" "$t"
      done > "$TMPDIR/found.tsv"
      /usr/bin/grep -v '^#' "$links" | LC_ALL=C /usr/bin/sort > "$TMPDIR/want.tsv"
      LC_ALL=C /usr/bin/sort -o "$TMPDIR/found.tsv" "$TMPDIR/found.tsv"
      /usr/bin/cmp -s "$TMPDIR/found.tsv" "$TMPDIR/want.tsv" || {
        echo "FATAL: the gate's dangling /etc /var links differ from data/stock-links.tsv:" >&2
        /usr/bin/diff "$TMPDIR/want.tsv" "$TMPDIR/found.tsv" >&2; exit 1; }
      /usr/bin/cut -f1 "$TMPDIR/want.tsv" | while read -r l; do /usr/bin/rm "$l"; done
      /usr/bin/cp "$links" "$out/compat-links.tsv"
      # The ELF RUNPATHs.
      r=0
      for f in $(/usr/bin/find etc var -type f); do
        /usr/bin/elfdump -d "$f" 2>/dev/null | /usr/bin/grep -q NEEDED || continue
        /usr/bin/chmod u+w "$f"; /usr/bin/elfedit -e "dyn:runpath $world/lib-32:$world/lib-64" "$f"
        bad=$(/usr/bin/ldd "$f" 2>&1 | /usr/bin/awk '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//)')
        [ -z "$bad" ] || { echo "FATAL: $f binds outside the store: $bad" >&2; exit 1; }
        r=$((r+1))
      done
      [ "$r" -gt 0 ] || { echo "FATAL: no dynamic objects relocated (the gate tree changed?)" >&2; exit 1; }
      # The #! lines.
      n=0
      for f in $(/usr/bin/find etc var -type f -perm -u+x); do
        [ "$(/usr/bin/head -c 2 "$f")" = '#!' ] || continue
        case "$(/usr/bin/head -1 "$f" | /usr/bin/sed 's/^#![[:space:]]*//')" in
          /sbin/sh) i=sh ;;
          /bin/ksh) i=ksh ;;
          *) continue ;;
        esac
        /usr/bin/chmod u+w "$f"
        { echo "#!/usr/bin/env $i"; /usr/bin/tail -n +2 "$f"; } > "$TMPDIR/sb" && /usr/bin/cat "$TMPDIR/sb" > "$f"
        n=$((n+1))
      done
      [ "$n" -gt 0 ] || { echo "FATAL: no #!/sbin/sh or #!/bin/ksh rewritten (the gate tree changed?)" >&2; exit 1; }
      # PATH, SUPATH and the /usr/gnu/bin examples.
      /usr/bin/chmod u+w etc/default/login etc/skel/.profile
      /usr/bin/grep -v -e '^PATH=' -e '^SUPATH=' -e '^# PATH=' -e '^# sample with ' etc/default/login > "$TMPDIR/l"
      /usr/bin/cat "$TMPDIR/l" > etc/default/login
      /usr/bin/grep -v -e '^# Uncommenting PATH below' -e '^# adds /usr/sbin and /sbin' -e '^# export PATH=' \
        etc/skel/.profile > "$TMPDIR/p"
      /usr/bin/cat "$TMPDIR/p" > etc/skel/.profile
      if /usr/bin/grep -n -e /usr/gnu/ -e 'PATH=' etc/default/login etc/skel/.profile >&2; then
        echo "FATAL: etc/default/login or etc/skel/.profile still names a PATH" >&2; exit 1
      fi
      echo "stock: relocated $r dynamic objects onto $world, dropped $(/usr/bin/wc -l < "$TMPDIR/want.tsv") compatibility links, rewrote $n #! lines" >&2
    '' ];
}
