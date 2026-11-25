/* a64-gi-check.c: the aarch64 gobject-introspection in-build check (./a64r-pkgs.nix gtkBaseGI). Loads GObject-2.0.typelib
 * (the GI glib's) and calls g_type_name(G_TYPE_OBJECT) through the typelib, so the call goes through libffi. Built twice:
 * -DGIREPO1 against gobject-introspection's own libgirepository-1.0 (g_function_info_invoke), else against glib's
 * libgirepository-2.0 (gi_function_info_invoke). argv[1] is the typelib directory. Prints "gi-invoke GObject". */
#include <stdio.h>
#include <string.h>
#ifdef GIREPO1
#include <girepository.h>
#else
#include <girepository/girepository.h>
#endif

int main(int argc, char **argv)
{
  GError *e = NULL;
  GIArgument in, ret;
  GIBaseInfo *b;

  if (argc != 2)
    return 1;
  in.v_size = G_TYPE_OBJECT;
#ifdef GIREPO1
  g_irepository_prepend_search_path(argv[1]);
  if (!g_irepository_require(NULL, "GObject", "2.0", 0, &e)) { fprintf(stderr, "require: %s\n", e->message); return 2; }
  b = g_irepository_find_by_name(NULL, "GObject", "type_name");
  if (b == NULL || !GI_IS_FUNCTION_INFO(b)) { fprintf(stderr, "no GObject.type_name\n"); return 3; }
  if (!g_function_info_invoke((GIFunctionInfo *) b, &in, 1, NULL, 0, &ret, &e)) { fprintf(stderr, "invoke: %s\n", e->message); return 4; }
#else
  GIRepository *r = gi_repository_new();
  gi_repository_prepend_search_path(r, argv[1]);
  if (!gi_repository_require(r, "GObject", "2.0", 0, &e)) { fprintf(stderr, "require: %s\n", e->message); return 2; }
  b = gi_repository_find_by_name(r, "GObject", "type_name");
  if (b == NULL || !GI_IS_FUNCTION_INFO(b)) { fprintf(stderr, "no GObject.type_name\n"); return 3; }
  if (!gi_function_info_invoke(GI_FUNCTION_INFO(b), &in, 1, NULL, 0, &ret, &e)) { fprintf(stderr, "invoke: %s\n", e->message); return 4; }
#endif
  printf("gi-invoke %s\n", (const char *) ret.v_string);
  return strcmp(ret.v_string, "GObject") == 0 ? 0 : 5;
}
