#!/usr/bin/env python3
"""illumos <sys/ccompile.h> defines a function-like __sentinel(n) macro; libc++'s ranges name a nested class
__sentinel.  Treat it as libc++ treats curses' refresh/erase: push/pop it and #undef it.  Run in libc++/src/include."""
c = orig = open("__config").read()
for op in ("push", "pop"):
    old = '_Pragma("%s_macro(\\"erase\\")")\n' % op
    new = '_Pragma("%s_macro(\\"erase\\")") _Pragma("%s_macro(\\"__sentinel\\")")\n' % (op, op)
    if new not in c:
        assert old in c, op
        c = c.replace(old, new)
# Write only on a change: every C++ object depends on __config, so a rewrite rebuilds the whole tree.
if c != orig:
    open("__config", "w").write(c)
u = open("__undef_macros").read()
if "__sentinel" not in u:
    open("__undef_macros", "w").write(u + "\n#ifdef __sentinel\n#  undef __sentinel\n#endif\n")
