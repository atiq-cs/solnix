#!/usr/bin/env python3
# fprintd-solnix.py <fprintd-src>: fprintd 1.94.5 on illumos without polkit.  Each edit is guarded: a missing anchor FAILS.
# A meson option polkit (default true, upstream's behaviour) and auth_group: with -Dpolkit=false, fprintd authorizes a D-Bus
# caller by its uid instead of asking polkit.  Verify and enroll of the caller's own prints need root or a member of
# auth_group; acting on another user's prints (setusername) needs root.  This replaces polkit's check only: build with
# -Dpolkit=true once polkit exists and nothing else changes.  pam_fprintd: illumos libpam has no pam_ext.h.
import os
import sys

root = sys.argv[1]


def edit(path, old, new, count=1):
    p = os.path.join(root, path)
    s = open(p).read()
    if s.count(old) != count:
        sys.exit("FATAL: fprintd %s: anchor x%d (want %d): %r" % (path, s.count(old), count, old[:80]))
    open(p, "w").write(s.replace(old, new))


edit("meson_options.txt", "option('pam',",
     "option('polkit',\n    description: 'Authorize callers with polkit (false: by uid, see auth_group)',\n"
     "    type: 'boolean',\n    value: true)\n"
     "option('auth_group',\n    description: 'Without polkit: the group whose members may verify and enroll their own prints',\n"
     "    type: 'string',\n    value: '')\n"
     "option('pam',")
edit("meson.build", "polkit_gobject_dep = dependency('polkit-gobject-1', version: '>= 0.91')\n",
     "polkit_gobject_dep = dependency('polkit-gobject-1', version: '>= 0.91', required: get_option('polkit'))\n")
edit("meson.build", "polkit_policy_directory = polkit_gobject_dep.get_variable('policydir')\n",
     "if get_option('polkit')\n"
     "    polkit_policy_directory = polkit_gobject_dep.get_variable('policydir')\n"
     "else\n"
     "    polkit_policy_directory = datadir / 'polkit-1' / 'actions'\n"
     "endif\n")
edit("meson.build", "cdata.set('POLKIT_HAS_AUTOPOINTERS', polkit_gobject_dep.version().version_compare('>= 0.114'))\n",
     "cdata.set('HAVE_POLKIT', get_option('polkit'))\n"
     "cdata.set_quoted('FPRINTD_AUTH_GROUP', get_option('auth_group'))\n"
     "if get_option('polkit')\n"
     "    cdata.set('POLKIT_HAS_AUTOPOINTERS', polkit_gobject_dep.version().version_compare('>= 0.114'))\n"
     "endif\n")
edit("config.h.in", "/* Whether current polkit version supports autopointers */\n",
     "/* Authorize callers with polkit (else by uid and FPRINTD_AUTH_GROUP) */\n#mesondefine HAVE_POLKIT\n\n"
     "/* Without polkit: the group that may verify and enroll its members' own prints */\n#mesondefine FPRINTD_AUTH_GROUP\n\n"
     "/* Whether current polkit version supports autopointers */\n")
# The polkit action policy needs polkit's gettext ITS rules to merge; without polkit nothing reads it.
edit("data/meson.build", "polkit_policy = 'net.reactivated.fprint.device.policy'\npolkit_policy_target = i18n.merge_file(",
     "polkit_policy = 'net.reactivated.fprint.device.policy'\nif get_option('polkit')\npolkit_policy_target = i18n.merge_file(")
edit("data/meson.build", "            polkit_policy_target.full_path(),\n        ])\nendif\n",
     "            polkit_policy_target.full_path(),\n        ])\nendif\nendif\n")
d = "src/device.c"
edit(d, "  g_clear_object (&priv->auth);\n", "#ifdef HAVE_POLKIT\n  g_clear_object (&priv->auth);\n#endif\n")
edit(d, "#include <polkit/polkit.h>\n", "#ifdef HAVE_POLKIT\n#include <polkit/polkit.h>\n#else\n#include <grp.h>\n#endif\n")
edit(d, "#ifndef POLKIT_HAS_AUTOPOINTERS\n", "#if defined(HAVE_POLKIT) && !defined(POLKIT_HAS_AUTOPOINTERS)\n")
edit(d, "  PolkitAuthority *auth;\n", "#ifdef HAVE_POLKIT\n  PolkitAuthority *auth;\n#endif\n")
edit(d, "  /* Setup PolicyKit */\n  priv->auth = polkit_authority_get_sync (NULL, NULL);\n",
     "#ifdef HAVE_POLKIT\n  /* Setup PolicyKit */\n  priv->auth = polkit_authority_get_sync (NULL, NULL);\n#endif\n")
edit(d, "static gboolean\n_fprint_device_check_polkit_for_action (FprintDevice          *rdev,\n",
     "#ifndef HAVE_POLKIT\n"
     "/* Whether uid is root or a member of FPRINTD_AUTH_GROUP (its primary group or a listed member). */\n"
     "static gboolean\n"
     "uid_in_auth_group (guint32 uid)\n"
     "{\n"
     "  struct passwd *pw;\n"
     "  struct group *gr;\n"
     "  char **m;\n"
     "\n"
     "  if (uid == 0)\n"
     "    return TRUE;\n"
     "  if (FPRINTD_AUTH_GROUP[0] == '\\0' || (gr = getgrnam (FPRINTD_AUTH_GROUP)) == NULL)\n"
     "    return FALSE;\n"
     "  if ((pw = getpwuid (uid)) == NULL)\n"
     "    return FALSE;\n"
     "  if (pw->pw_gid == gr->gr_gid)\n"
     "    return TRUE;\n"
     "  for (m = gr->gr_mem; m && *m; m++)\n"
     "    if (g_str_equal (*m, pw->pw_name))\n"
     "      return TRUE;\n"
     "  return FALSE;\n"
     "}\n"
     "\n"
     "/* Without polkit: the caller's uid, from the bus, decides.  setusername (another user's prints) is root's;\n"
     " * verify and enroll are root's and auth_group's, where polkit's default policy allows an active session. */\n"
     "static gboolean\n"
     "_fprint_device_check_polkit_for_action (FprintDevice          *rdev,\n"
     "                                        GDBusMethodInvocation *invocation,\n"
     "                                        const char            *action,\n"
     "                                        GError               **error)\n"
     "{\n"
     "  g_autoptr(GVariant) ret = NULL;\n"
     "  g_autoptr(GError) local_error = NULL;\n"
     "  guint32 uid;\n"
     "\n"
     "  ret = g_dbus_connection_call_sync (g_dbus_method_invocation_get_connection (invocation),\n"
     "                                     \"org.freedesktop.DBus\", \"/org/freedesktop/DBus\",\n"
     "                                     \"org.freedesktop.DBus\", \"GetConnectionUnixUser\",\n"
     "                                     g_variant_new (\"(s)\", g_dbus_method_invocation_get_sender (invocation)),\n"
     "                                     NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, &local_error);\n"
     "  if (ret == NULL)\n"
     "    {\n"
     "      g_set_error (error, FPRINT_ERROR, FPRINT_ERROR_PERMISSION_DENIED,\n"
     "                   \"Not Authorized: %s\", local_error->message);\n"
     "      return FALSE;\n"
     "    }\n"
     "  g_variant_get (ret, \"(u)\", &uid);\n"
     "\n"
     "  if (uid == 0 ||\n"
     "      (!g_str_equal (action, \"net.reactivated.fprint.device.setusername\") && uid_in_auth_group (uid)))\n"
     "    return TRUE;\n"
     "\n"
     "  g_set_error (error, FPRINT_ERROR, FPRINT_ERROR_PERMISSION_DENIED, \"Not Authorized: %s\", action);\n"
     "  return FALSE;\n"
     "}\n"
     "#else\n"
     "static gboolean\n_fprint_device_check_polkit_for_action (FprintDevice          *rdev,\n")
edit(d, "  if (!polkit_authorization_result_get_is_authorized (result))\n    {\n      g_set_error (error, FPRINT_ERROR,\n"
        "                   FPRINT_ERROR_PERMISSION_DENIED,\n                   \"Not Authorized: %s\", action);\n"
        "      return FALSE;\n    }\n\n  return TRUE;\n}\n",
     "  if (!polkit_authorization_result_get_is_authorized (result))\n    {\n      g_set_error (error, FPRINT_ERROR,\n"
     "                   FPRINT_ERROR_PERMISSION_DENIED,\n                   \"Not Authorized: %s\", action);\n"
     "      return FALSE;\n    }\n\n  return TRUE;\n}\n#endif\n")
edit("src/meson.build", "        polkit_gobject_dep,\n", "        get_option('polkit') ? polkit_gobject_dep : [],\n")
# illumos ld has no --unresolved-symbols; -z defs is the same check.
edit("pam/meson.build", "        '-Wl,--unresolved-symbols=report-all',\n",
     "        host_machine.system() == 'sunos' ? '-Wl,-z,defs' : '-Wl,--unresolved-symbols=report-all',\n")
p = "pam/pam_fprintd.c"
# illumos <security/pam_modules.h> uses pam_handle_t from <security/pam_appl.h> and has no PAM_EXTERN.
edit(p, "#define PAM_SM_AUTH\n#include <security/pam_modules.h>\n#include <security/pam_appl.h>\n",
     "#define PAM_SM_AUTH\n#include <security/pam_appl.h>\n#include <security/pam_modules.h>\n"
     "#ifndef PAM_EXTERN\n#define PAM_EXTERN\n#endif\n")
edit(p, "#ifndef FPRINTD_PAM_USE_OPENPAM\n#include <security/pam_ext.h>\n",
     "#if defined(__sun)\n#define pam_syslog(H, C, ...) \\\n        syslog (C, __VA_ARGS__)\n\n"
     "#define FPRINTD_PAM_INCOMPLETE PAM_CONV_ERR\n#elif !defined(FPRINTD_PAM_USE_OPENPAM)\n#include <security/pam_ext.h>\n")
