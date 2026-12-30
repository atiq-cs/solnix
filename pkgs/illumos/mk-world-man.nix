# mk-world-man.nix -- the gate's base man pages as a doc-only store path (`worldMan`; pkgs/illumos/default.nix says why).
# A function so the x86 and aarch64 sets share one recipe.
# dropLinks: man links (relative to share/man) whose target this gate does not ship, removed so every link
# resolves inside the path (publish gate B6).  Empty by default, so the x86 drv is unchanged.
{ gate, system ? "x86_64-solaris", dropLinks ? [ ] }:

derivation {
    name = "illumos-world-man"; pname = "illumos-world-man"; inherit system gate;
    builder = "/usr/bin/bash";
    args = [ "-c" ''
      set -eu
      /usr/bin/mkdir -p "$out/share/man" "$out/etc"
      if [ -d "$gate/usr/share/man" ]; then
        ( cd "$gate/usr/share/man" && /usr/bin/tar cf - . ) \
          | ( cd "$out/share/man" && /usr/bin/tar xf - )
      fi
      # The gate links a few man1 pages (csh, ctags, edit, file, vedit) to ../../../has/man/man1has, as SUNWcs.man1.inc
      # does; carry that tree at $out/has/man so the links resolve inside this path.
      if [ -d "$gate/usr/has/man" ]; then
        /usr/bin/mkdir -p "$out/has/man"
        ( cd "$gate/usr/has/man" && /usr/bin/tar cf - . ) | ( cd "$out/has/man" && /usr/bin/tar xf - )
      fi
      [ -e "$gate/etc/man.conf" ] && /usr/bin/cp "$gate/etc/man.conf" "$out/etc/man.conf" || true
      ${builtins.concatStringsSep "" (map (l: "/usr/bin/rm \"$out/share/man/${l}\"\n      ") dropLinks)}# a real count so a zero (empty gate man tree) is visible, not silent.
      n=$(/usr/bin/find "$out/share/man" -type f 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
      printf '%s\n' "$n" > "$out/.manifest-man"
      echo "world-man: $n base man files" >&2
    '' ];
}
