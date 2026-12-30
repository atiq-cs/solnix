# web/keyring.nix -- a Secret Service daemon for the session bus (lane wk1): gnome-keyring 50 and the gcr 3 base library it
# links (gck + gcr-base, no GTK). Hylki stores account passwords through the keyring crate (org.freedesktop.secrets), and WebKit's
# libsecret credential store talks to the same service.
#
# Why gnome-keyring over oo7-daemon (the Rust one): both make systemd optional. gnome-keyring is C on meson with deps solnix
# already builds (glib, libgcrypt, p11-kit, gcr), and NixOS's GNOME default (services.gnome.gnome-keyring). oo7-daemon 0.6
# needs ashpd + zbus + tokio (a ~300-crate vendor tree) and is not yet any distro's default. pam_gnome_keyring.so is
# built, as nixpkgs does, for unlock at login (modules/config/pam.nix, security.pam.services.<n>.enableGnomeKeyring).
{ base, world, graphics, cli, gtk, mkSrcPkg, hostTools, pkgconf, chk, anchor, mesonTools, mesonBuild, fetch
, p11-kit, libsecret, ... }:
let
  inherit (base) zlib gettext;
  inherit (graphics) libffi dbus wayland wayland-protocols libxkbcommon mesa libdrm pixman expat;
  inherit (gtk) glib pcre2 gtk3 cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype at-spi2-core libepoxy libpng libjpeg-turbo;
  inherit (cli) libgcrypt libgpg-error libtasn1 gnupg libxslt gnupatch;
  gnome = path: fetch "https://download.gnome.org/sources/${path}";
  glibPriv = [ pcre2 libffi zlib ];
in
rec {
  # gcr 3.41.2 (LGPL-2.0-or-later): gck (PKCS#11 GLib wrapper) and gcr-base (certificates, key storage), the libraries
  # gnome-keyring 50 links, and gcr-ui with gcr-prompter (GTK 3), the org.gnome.keyring.SystemPrompter the daemon asks for
  # the new login keyring's password on a session's first store (without it the store fails: "no login collection",
  # measured). nixpkgs' flags (no SSH agent, no systemd, gpg at its store path, GTK 3 on) minus introspection, vapi and docs. -lsocket: gcr-ssh-askpass's socket calls (as p11-kit). Its two version scripts go through ../version-script-mapfile.sh. The check parses a certificate's subject.
  gcr_3 = mkSrcPkg {
    pname = "gcr"; version = "3.41.2";
    src = gnome "gcr/3.41/gcr-3.41.2.tar.xz" "bad10f3c553a0e1854649ab59c5b2434da22ca1a54ae6138f1f53961567e1ab7";
    deps = [ world glib libgcrypt libgpg-error p11-kit gtk3 cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype
             at-spi2-core libepoxy wayland libxkbcommon mesa dbus ];
    linkDeps = glibPriv ++ [ libtasn1 libpng libjpeg-turbo base.nixChain.bzip2 base.nixChain.brotli expat pixman libdrm
                             wayland-protocols ];
    # openssh on the build PATH, as nixpkgs: meson.build takes ssh-add's and ssh-agent's paths even with ssh_agent off
    nativeTools = [ glib gettext libxslt base.openssh ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      "$BASH" ${../version-script-mapfile.sh} wrap
      # test-secure-memory sizes its allocations by RLIMIT_MEMLOCK, which illumos lacks (locked memory is a privilege,
      # PRIV_PROC_LOCK_MEMORY): it does not compile, so it leaves the test list (meson builds tests unconditionally here)
      [ "$(grep -c "^  .secure-memory.,$" gcr/meson.build)" = 1 ] || { echo "FATAL: gcr secure-memory test anchor" >&2; exit 1; }
      sed -i "/^  'secure-memory',$/d" gcr/meson.build
      # its post-install script rebuilds the hicolor icon cache, the schema cache and the MIME database in $out: NixOS builds
      # those per profile, not per package (apps/gtk3.nix dropCaches), so it leaves the install
      [ "$(grep -c "^meson.add_install_script(.meson_post_install.py.,$" meson.build)" = 1 ] || { echo "FATAL: gcr post-install anchor" >&2; exit 1; }
      sed -i "/^meson.add_install_script(.meson_post_install.py.,$/,/)$/d" meson.build
      ${mesonBuild "-Dgtk=true -Dintrospection=false -Dgtk_doc=false -Dssh_agent=false -Dsystemd=disabled -Dgpg_path=${gnupg}/bin/gpg '-Dc_args=-D__EXTENSIONS__' -Dc_link_args=-lsocket"}
      [ -f "$out/lib/amd64/libgck-1.so.0" ] && [ -f "$out/lib/amd64/libgcr-base-3.so.1" ] && [ -x "$out/libexec/gcr-prompter" ] || { echo "FATAL: gcr libraries" >&2; ls "$out/lib/amd64" >&2; exit 1; }
    '';
  };

  # gnome-keyring 50.0 (GPL-2.0-or-later / LGPL-2.0-or-later): the Secret Service daemon (gnome-keyring-daemon,
  # components secrets and pkcs11) and pam_gnome_keyring.so, meson, as nixpkgs (no systemd, pkcs11 config under
  # $out) minus SELinux, libcap-ng and the man page (DocBook). Two patches to the PAM module: getpeerucred() for its
  # check that the daemon behind the control socket runs as the user, before it sends the password (the daemon has
  # its own #ifdef; the module had none and trusted the socket), and initgroups() before it starts the daemon as root
  # (greetd opens the session as root, so the daemon kept root's supplementary groups). The module is 64-bit only,
  # like the rest (../../../modules/config/pam.nix says what that rules out). Its version script and the pkcs11
  # modules' go through ../version-script-mapfile.sh. The check starts the daemon on a private session bus (--unlock
  # with a throwaway password creates the login collection in the build dir), has libsecret's secret-tool store a
  # password in a new collection and read it back, and checks that the PAM module exports the pam_sm_* entry points
  # alone.
  gnome-keyring = mkSrcPkg {
    pname = "gnome-keyring"; version = "50.0";
    src = gnome "gnome-keyring/50/gnome-keyring-50.0.tar.xz" "cbd72062c53c9702bc2c4733991ad5f051ca682882b30905a2829bcf1a8ecc7c";
    deps = [ world glib libgcrypt libgpg-error p11-kit gcr_3 ]; linkDeps = glibPriv ++ [ libtasn1 ];
    nativeTools = [ glib gettext libxslt dbus libsecret gnupatch ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      patch -p1 < ${./patches/gnome-keyring-50.0-pam-getpeerucred.patch}
      patch -p1 < ${./patches/gnome-keyring-50.0-pam-initgroups.patch}
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Dsystemd=disabled -Dpam=true -Dselinux=disabled -Dlibcap-ng=disabled -Dssh-agent=false -Dmanpage=false -Ddebug-mode=false -Dpkcs11-config=$out/etc/pkcs11 -Dpkcs11-modules=$out/lib/amd64/pkcs11 '-Dc_args=-D__EXTENSIONS__ -D_POSIX_PTHREAD_SEMANTICS' -Dc_link_args=-lsocket"}
      [ -x "$out/bin/gnome-keyring-daemon" ] || { echo "FATAL: no gnome-keyring-daemon" >&2; exit 1; }
      pm="$out/lib/amd64/security/pam_gnome_keyring.so"
      [ -f "$pm" ] || { echo "FATAL: no pam_gnome_keyring.so" >&2; ls -R "$out/lib" >&2; exit 1; }
      "$IB/elfdump" -s -N .dynsym "$pm" | awk '$5 == "GLOB" && $8 != "UNDEF" { print $NF }' | sort > "$W/pamexp"
      ldsyms='_end|_etext|_edata|_DYNAMIC|_GLOBAL_OFFSET_TABLE_|_PROCEDURE_LINKAGE_TABLE_|_init|_fini'
      [ "$(grep -c '^pam_sm_' "$W/pamexp")" = 5 ] && ! grep -v -E "^(pam_sm_.*|$ldsyms)$" "$W/pamexp" | grep . \
        || { echo "FATAL: pam_gnome_keyring.so exports" >&2; cat "$W/pamexp" >&2; exit 1; }
      [ -f "$out/share/dbus-1/services/org.freedesktop.secrets.service" ] || { echo "FATAL: no org.freedesktop.secrets.service" >&2; ls -R "$out/share" >&2; exit 1; }
      cat > "$W/kr.sh" <<'KR'
export HOME="$1" XDG_RUNTIME_DIR="$1/run" XDG_DATA_HOME="$1/data"; mkdir -p "$XDG_RUNTIME_DIR" "$XDG_DATA_HOME"; chmod 700 "$XDG_RUNTIME_DIR"
printf wk1-test-password | "$2/bin/gnome-keyring-daemon" --unlock --components=secrets --daemonize > "$1/kr.env"
sleep 2
printf solnix-secret | secret-tool store --label=t service solnix-test user wk1 && secret-tool lookup service solnix-test user wk1; echo
KR
      ${chk ''dbus-run-session -- bash "$W/kr.sh" "$W/khome" "$out"'' "^solnix-secret$"}
    '';
  };
}
