# web/net.nix -- the HTTP and TLS stack under WebKitGTK and libsoup 3 (lane wk1): libpsl, nghttp2 (library), p11-kit, GnuTLS,
# libsoup 3, glib-networking (GIO's TLS backend, GnuTLS) and libsecret. nixpkgs 7f81d69's versions, sources and flags; the
# departures are commented. Every version-script link goes through ../version-script-mapfile.sh (illumos ld takes mapfiles).
{ base, world, graphics, cli, gtk, apps, mkSrcPkg, hostTools, pkgconf, chk, anchor, tprog, mesonTools, mesonBuild, giNative, giSh
, fetch, fetchFile, ... }:
let
  inherit (base) zlib libxml2 gettext openssl;
  inherit (base.nixChain) zstd brotli;
  inherit (cli) sqlite;
  inherit (graphics) libffi;
  inherit (gtk) glib pcre2;
  inherit (cli) libidn2 libunistring libtasn1 nettle gmp6 libgcrypt libgpg-error;
  gnome = path: fetch "https://download.gnome.org/sources/${path}";
  glibPriv = [ pcre2 libffi zlib ];
  # publicsuffix-list at nixpkgs' rev (e452c705, 2026-05-13): the list libpsl compiles in (builtin) and installs as its distfile
  psl = fetchFile "https://raw.githubusercontent.com/publicsuffix/list/e452c7058d6946bd76952b128c12f5ce87a5acb8/public_suffix_list.dat"
    "5c75b7ea88e26f7940a888a34872345cb85c9484a4d0056c4063525d8c8aa184";
in
rec {
  # libpsl (MIT): the Public Suffix List library (libsoup's cookie and HSTS domain checks), autotools, as nixpkgs on libidn2 and
  # libunistring, with the list above compiled in and installed (share/publicsuffix) as nixpkgs' --with-psl-distfile/-file.
  # No man page and no psl-make-dafsa (nixpkgs removes it too: it would pull python3 into the closure). The release tarball's
  # .tar.gz (nixpkgs fetches the .tar.lz of the same release, which solnix has no lzip-in-unpack for). The check asks the
  # library and the psl tool for a registrable domain.
  libpsl = mkSrcPkg {
    pname = "libpsl"; version = "0.21.5";
    src = fetch "https://github.com/rockdaboot/libpsl/releases/download/0.21.5/libpsl-0.21.5.tar.gz" "1dcc9ceae8b128f3c0b3f654decd0e1e891afc6ff81098f227ef260449dae208";
    deps = [ world libidn2 libunistring ]; nativeTools = [ pkgconf cli.python3 ] ++ hostTools;
    build = ''
      # psl-make-dafsa compiles the list file's mtime into the library (_psl_file_time, the "is the file newer" test): mtime 1,
      # the store's, so the build is reproducible and the installed copy is not newer than the built-in data
      mkdir -p "$out/share/publicsuffix"; cp ${psl} "$out/share/publicsuffix/public_suffix_list.dat"
      touch -d @1 "$out/share/publicsuffix/public_suffix_list.dat"
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-man --disable-gtk-doc \
        --enable-runtime=libidn2 --enable-builtin \
        --with-psl-distfile="$out/share/publicsuffix/public_suffix_list.dat" --with-psl-file="$out/share/publicsuffix/public_suffix_list.dat" \
        PYTHON=${cli.python3}/bin/python3 >&2
      gmake -j''${NIX_BUILD_CORES:-8} >&2; gmake install >&2
      rm -f "$out/bin/psl-make-dafsa"
      ${chk ''"$out/bin/psl" --print-reg-domain www.example.co.uk'' "example\\.co\\.uk$"}
      ${tprog ''#include <libpsl.h>
#include <stdio.h>
int main(void){ const psl_ctx_t *p = psl_builtin(); printf("ok %s %s %d\n", psl_get_version(), psl_registrable_domain(p, "a.b.github.io"),
psl_is_public_suffix(p, "co.uk")); return 0; }'' "-lpsl"}
      ${chk ''"$W/t"'' "^ok 0\\.21\\.5 .*b\\.github\\.io 1$"}
    '';
  };

  # nghttp2 (MIT): the HTTP/2 library libsoup 3 speaks HTTP/2 with, library only (nixpkgs' libnghttp2 = enableApp false), no
  # docs. The .tar.xz of nixpkgs' release (nixpkgs fetches the .tar.bz2). The check packs and unpacks a header block (HPACK).
  nghttp2 = mkSrcPkg {
    pname = "nghttp2"; version = "1.69.0";
    src = fetch "https://github.com/nghttp2/nghttp2/releases/download/v1.69.0/nghttp2-1.69.0.tar.xz" "1fb324b6ec2c56f6bde0658f4139ffd8209fa9e77ce98fd7a5f63af8d0e508ad";
    deps = [ world ]; nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-lib-only --disable-python-bindings >&2
      gmake -j''${NIX_BUILD_CORES:-8} >&2; gmake install >&2
      rm -rf "$out/share/doc" "$out/share/nghttp2"
      ${tprog ''#include <nghttp2/nghttp2.h>
#include <stdio.h>
#include <string.h>
int main(void){ nghttp2_hd_deflater *d; nghttp2_hd_inflater *i; nghttp2_hd_deflate_new(&d, 4096); nghttp2_hd_inflate_new(&i);
nghttp2_nv nv = { (uint8_t *)":path", (uint8_t *)"/solnix", 5, 7, NGHTTP2_NV_FLAG_NONE }; uint8_t buf[256];
ssize_t n = nghttp2_hd_deflate_hd(d, buf, sizeof buf, &nv, 1); nghttp2_nv out; int fl = 0; const char *v = "?";
for (uint8_t *p = buf; n > 0;) { ssize_t r = nghttp2_hd_inflate_hd2(i, &out, &fl, p, (size_t)n, 1); if (r < 0) return 1; p += r; n -= r;
  if (fl & NGHTTP2_HD_INFLATE_EMIT) { static char s[64]; memcpy(s, out.value, out.valuelen); s[out.valuelen] = 0; v = s; }
  if (fl & NGHTTP2_HD_INFLATE_FINAL) break; }
printf("ok %s %s\n", nghttp2_version(0)->version_str, v); return 0; }'' "-lnghttp2"}
      ${chk ''"$W/t"'' "^ok 1\\.69\\.0 /solnix$"}
    '';
  };

  # p11-kit (BSD-3-Clause): PKCS#11 module loading and the trust module GnuTLS reads the system CA store through, meson, as
  # nixpkgs (no systemd, sysconfdir /etc, trust_paths). solnix's system CA bundle is /etc/ssl/certs/ca-certificates.crt (the
  # NixOS path: modules/system/activation). The sample config goes to $out/etc, as nixpkgs' postPatch. libffi on (closures). __EXTENSIONS__ and
  # _POSIX_PTHREAD_SEMANTICS: its strict-POSIX build otherwise hides locale_t and strerror_l and gets illumos' draft getpwuid_r. -lsocket: the rpc
  # transport's socket calls (meson's has_function finds them in libc's stubs, so no one asks for libsocket).
  # The check lists the trust module's anchors from a bundle given on the command line.
  p11-kit = mkSrcPkg {
    pname = "p11-kit"; version = "0.26.2";
    src = fetch "https://github.com/p11-glue/p11-kit/releases/download/0.26.2/p11-kit-0.26.2.tar.xz" "09fd9f44da4813a3141e73d5e7cf7008e5660d0405f13d56c15e1da9dcecf828";
    deps = [ world libtasn1 libffi ]; nativeTools = [ libtasn1 gettext ] ++ mesonTools;
    build = ''
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${anchor "p11-kit/meson.build" 1 "install_dir: prefix / p11_system_config)"}
      sed -i "s@install_dir: prefix / p11_system_config)@install_dir: '$out/etc/pkcs11')@" p11-kit/meson.build
      ${mesonBuild "--sysconfdir=/etc -Dsystemd=disabled -Dbash_completion=disabled -Dzsh_completion=disabled -Dman=false -Dgtk_doc=false -Dtest=false -Dtrust_paths=/etc/ssl/trust-source:/etc/ssl/certs/ca-certificates.crt '-Dc_args=-D__EXTENSIONS__ -D_POSIX_PTHREAD_SEMANTICS' -Dc_link_args=-lsocket"}
      [ -f "$out/lib/amd64/pkcs11/p11-kit-trust.so" ] || { echo "FATAL: p11-kit: no trust module" >&2; exit 1; }
      ${chk ''PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --modversion p11-kit-1'' "^0\\.26\\.2$"}
      # the trust paths compiled into the trust module, and the module listing the store CA bundle's anchors when that bundle is
      # its only path: a user config (~/.config/pkcs11/modules, HOME=$W) loads it with x-init-reserved paths=<bundle>
      ${chk ''grep -c /etc/ssl/certs/ca-certificates.crt "$out/lib/amd64/pkcs11/p11-kit-trust.so"'' "^[1-9]"}
      mkdir -p "$W/.config/pkcs11/modules"; printf 'user-config: only\n' > "$W/.config/pkcs11/pkcs11.conf"
      printf 'module: %s\nx-init-reserved: paths=%s\ntrust-policy: yes\n' "$out/lib/amd64/pkcs11/p11-kit-trust.so" "${base.nixChain.cacert}/etc/ssl/certs/ca-bundle.crt" > "$W/.config/pkcs11/modules/t.module"
      ${chk ''HOME="$W" "$out/bin/trust" list --filter=ca-anchors | grep -c "type: certificate"'' "^[1-9][0-9]+$"}
    '';
  };

  # GnuTLS (LGPL-2.1-or-later): the TLS library glib-networking uses (and so libsoup and WebKit), as nixpkgs: p11-kit on, the
  # system trust store (/etc/ssl/certs/ca-certificates.crt and pkcs11:), zlib linked, no DANE (unbound), no TPM, no C++ library
  # (--enable-cxx names the gcc store path in libgnutlsxx, lane dd1's finding), no docs or tests. The ld version script is off
  # (illumos ld rejects --version-script): the library exports its gnutls_* API, unversioned. Its two PEM test keys are on the
  # B18 allowlist (lane dd1's request). The check makes an Ed25519 key with certtool and handshakes gnutls-serv with gnutls-cli
  # over loopback, with that certificate as the client's trust anchor.
  gnutls = mkSrcPkg {
    pname = "gnutls"; version = "3.8.13";
    src = fetch "https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-3.8.13.tar.xz" "ffed8ec1bf09c2426d4f14aae377de4753b53e537d685e604e99a8b16ca9c97e";
    deps = [ world nettle gmp6 libtasn1 libidn2 libunistring p11-kit zlib ]; nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-doc --disable-tests --disable-full-test-suite \
        --with-p11-kit --disable-libdane --without-tpm --without-tpm2 --with-zlib=link --disable-cxx --disable-ld-version-script \
        --with-default-trust-store-file=/etc/ssl/certs/ca-certificates.crt --with-default-trust-store-pkcs11=pkcs11: \
        --with-libunistring-prefix=${libunistring} CPPFLAGS="-I${gmp6}/include" LDFLAGS="-L${gmp6}/lib/amd64" >&2
      gmake -j''${NIX_BUILD_CORES:-8} >&2; gmake install >&2
      rm -rf "$out/share/info" "$out/share/doc"
      ${chk ''"$out/bin/gnutls-cli" --version'' "gnutls-cli 3\\.8\\.13"}
      "$out/bin/certtool" --generate-privkey --key-type=ed25519 --outfile "$W/k.pem" 2> /dev/null
      printf 'cn = localhost\ndns_name = localhost\nexpiration_days = 2\nca\ncert_signing_key\nsigning_key\ntls_www_server\n' > "$W/c.tmpl"
      "$out/bin/certtool" --generate-self-signed --load-privkey "$W/k.pem" --template "$W/c.tmpl" --outfile "$W/c.pem" 2> /dev/null
      "$out/bin/gnutls-serv" --port 47313 --x509certfile "$W/c.pem" --x509keyfile "$W/k.pem" --echo > "$W/serv.log" 2>&1 & sp=$!
      sleep 2
      ${chk ''echo solnix-tls | "$out/bin/gnutls-cli" --port 47313 --x509cafile "$W/c.pem" localhost'' "Handshake was completed"}
      kill $sp 2>/dev/null || true
    '';
  };

  # libsoup 3 (LGPL-2.0-or-later): the HTTP library WebKitGTK loads pages with, meson, as nixpkgs: brotli, zstd, nghttp2,
  # libpsl and sqlite (cookies, HSTS), no GSSAPI, no NTLM, no tls_check (glib-networking is a run-time module), no sysprof (as
  # nixpkgs off Linux), introspection on (no vapi or docs). The check serves a page with SoupServer (on its own thread) and fetches it
  # with SoupSession over loopback HTTP (no TLS backend in the build).
  libsoup_3 = mkSrcPkg {
    pname = "libsoup"; version = "3.8.0";
    src = gnome "libsoup/3.8/libsoup-3.8.0.tar.xz" "bbf08fa3e03a88c31a3d27a0d87cb422e9490f2d08e149211103df6d638a2238";
    deps = [ world glib sqlite libpsl brotli nghttp2 zstd libidn2 libunistring ]; linkDeps = glibPriv ++ giNative;
    nativeTools = [ glib ] ++ mesonTools ++ giNative;
    build = ''${giSh}
      export CHARSET=UTF-8
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Dtls_check=false -Dgssapi=disabled -Dntlm=disabled -Dautobahn=disabled -Dpkcs11_tests=disabled -Ddocs=disabled -Ddoc_tests=false -Dtests=false -Dinstalled_tests=false -Dintrospection=enabled -Dvapi=disabled -Dsysprof=disabled -Dbrotli=enabled -Dzstd=enabled"}
      ${tprog ''#include <libsoup/soup.h>
#include <stdio.h>
static char *url; static GMutex mu; static GCond cv;
static void cb(SoupServer *s, SoupServerMessage *m, const char *p, GHashTable *q, gpointer d){
  soup_server_message_set_status(m, 200, NULL); soup_server_message_set_response(m, "text/plain", SOUP_MEMORY_STATIC, "solnix-soup", 11); }
/* the server on its own thread and main context: the client's send_and_read blocks the main thread's */
static gpointer serve(gpointer d){ GMainContext *c = g_main_context_new(); g_main_context_push_thread_default(c);
  SoupServer *s = soup_server_new(NULL, NULL); soup_server_add_handler(s, NULL, cb, NULL, NULL); GError *e = NULL;
  if (!soup_server_listen_local(s, 0, SOUP_SERVER_LISTEN_IPV4_ONLY, &e)) { printf("listen: %s\n", e->message); exit(1); }
  g_mutex_lock(&mu); url = g_uri_to_string(soup_server_get_uris(s)->data); g_cond_signal(&cv); g_mutex_unlock(&mu);
  g_main_loop_run(g_main_loop_new(c, FALSE)); return NULL; }
int main(void){ g_thread_new("srv", serve, NULL); g_mutex_lock(&mu); while (!url) g_cond_wait(&cv, &mu); g_mutex_unlock(&mu);
  GError *e = NULL; SoupSession *ss = soup_session_new(); SoupMessage *m = soup_message_new("GET", url);
  GBytes *b = soup_session_send_and_read(ss, m, NULL, &e);
  if (!b) { printf("get: %s\n", e->message); return 1; } gsize n; const char *t = g_bytes_get_data(b, &n);
  printf("ok %u.%u.%u %u %.*s\n", soup_get_major_version(), soup_get_minor_version(), soup_get_micro_version(), soup_message_get_status(m), (int)n, t);
  return 0; }'' "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs libsoup-3.0)"}
      ${chk ''"$W/t"'' "^ok 3\\.8\\.0 200 solnix-soup$"}
    '';
  };

  # glib-networking (LGPL-2.1-or-later): GIO's TLS backend (libgiognutls.so) and the environment proxy resolver, meson, GnuTLS
  # only (no OpenSSL backend, as nixpkgs), no libproxy and no GNOME proxy settings (nixpkgs has both; neither is in solnix:
  # https_proxy and friends still work through the environment resolver), no installed tests. nixpkgs' hardcode-gsettings patch
  # applies only to the GNOME proxy module, which is not built. Its version script is wrapped (upstream applies it on Linux
  # only; the shim makes illumos do the same). Apps load the module through GIO_EXTRA_MODULES=$out/lib/amd64/gio/modules
  # (NixOS: wrapGAppsHook). The check loads the module into a GIO process and asks for its TLS backend and database.
  glib-networking = mkSrcPkg {
    pname = "glib-networking"; version = "2.80.1";
    src = gnome "glib-networking/2.80/glib-networking-2.80.1.tar.xz" "b80e2874157cd55071f1b6710fa0b911d5ac5de106a9ee2a4c9c7bee61782f8e";
    deps = [ world glib gnutls ]; linkDeps = glibPriv ++ [ nettle gmp6 libtasn1 libidn2 libunistring p11-kit ];
    nativeTools = [ glib gettext ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${anchor "meson.build" 1 "if host_system.contains("}
      sed -i "s/^if host_system.contains(.*/if true/" meson.build
      ${anchor "meson.build" 1 "gnome.post_install(gio_querymodules: gio_module_dir)"}
      sed -i "/gnome.post_install(gio_querymodules: gio_module_dir)/d" meson.build
      ${mesonBuild "-Dgnutls=enabled -Dopenssl=disabled -Dlibproxy=disabled -Dgnome_proxy=disabled -Denvironment_proxy=enabled -Dinstalled_tests=false"}
      m="$out/lib/amd64/gio/modules"; [ -f "$m/libgiognutls.so" ] || { echo "FATAL: no libgiognutls.so" >&2; ls -R "$out/lib" >&2; exit 1; }
      gio-querymodules "$m"
      ${tprog ''#include <gio/gio.h>
#include <stdio.h>
int main(void){ GTlsBackend *b = g_tls_backend_get_default(); GError *e = NULL; GTlsDatabase *d = g_tls_backend_get_default_database(b);
printf("ok %s %d %s\n", G_OBJECT_TYPE_NAME(b), g_tls_backend_supports_tls(b), d ? G_OBJECT_TYPE_NAME(d) : "none"); return 0; }''
        "$(pkg-config --cflags --libs gio-2.0)"}
      ${chk ''env GIO_MODULE_DIR="$m" "$W/t"'' "^ok GTlsBackendGnutls 1 GTlsDatabaseGnutls"}
    '';
  };

  # libsecret (LGPL-2.1-or-later): the Secret Service client library (WebKit's credential store, the keyring crate's C peers),
  # meson, as nixpkgs: libgcrypt crypto, introspection, no vapi, no gtk-doc, no TPM2, no PAM module, a man page off (no
  # DocBook). secret-tool reads a password with getpassphrase() (OI's patch: illumos getpass() truncates at 8 characters). The
  # version script goes through the shim. secret-file-collection.c calls g_open(O_CREAT) with <sys/file.h> only, which on Linux
  # pulls in <fcntl.h> and on illumos does not: -include fcntl.h. The check stores and looks up a secret in a session dbus with no Secret Service on
  # it: the call must fail with libsecret's own "not provided" error, which proves the D-Bus path end to end; the daemon is
  # gnome-keyring's check.
  libsecret = mkSrcPkg {
    pname = "libsecret"; version = "0.21.8.2";
    src = gnome "libsecret/0.21/libsecret-0.21.8.2.tar.xz" "142948339c5b971d8f6a8c7099521f6fd319b6fe73d2694b4e6d3310ed28b6e6";
    deps = [ world glib libgcrypt libgpg-error ]; linkDeps = glibPriv ++ giNative;
    nativeTools = [ glib gettext graphics.dbus ] ++ mesonTools ++ giNative;
    build = ''${giSh}
      export CHARSET=UTF-8
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${anchor "tool/secret-tool.c" 1 "password = getpass (\"Password: \");"}
      sed -i 's/password = getpass ("Password: ");/password = getpassphrase ("Password: ");/' tool/secret-tool.c
      ${mesonBuild "-Dcrypto=libgcrypt -Dintrospection=true -Dvapi=false -Dgtk_doc=false -Dmanpage=false -Dtpm2=false -Dpam=false -Dbash_completion=disabled -Dtest_setup=disabled '-Dc_args=-include fcntl.h'"}
      ${chk ''printf x | dbus-run-session -- "$out/bin/secret-tool" lookup k v'' "(not provided|ServiceUnknown|org.freedesktop.secrets)"}
    '';
  };
}
