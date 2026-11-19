# appstream-no-itstool.py <data/meson.build> -- appstream 1.1.3 builds appstreamcli's metainfo file with i18n.itstool_join, which
# runs itstool (and so libxml2's Python module). Replace that one call with a plain copy of the untranslated file, to the same
# output name and install dir. Fails unless the exact upstream block is there once.
import sys

OLD = """metainfo_i18n = i18n.itstool_join(
    input:  metainfo_with_relinfo,
    output: 'org.freedesktop.appstream.cli.metainfo.xml',
    mo_targets: i18n_result[0],
    its_files: [join_paths(meson.current_source_dir(), 'its', 'metainfo.its')],
    install: true,
    install_dir: metainfo_dir,
)
"""
NEW = """metainfo_i18n = custom_target('metainfo-untranslated',
    input:  metainfo_with_relinfo,
    output: 'org.freedesktop.appstream.cli.metainfo.xml',
    command: ['cp', '@INPUT@', '@OUTPUT@'],
    install: true,
    install_dir: metainfo_dir,
)
"""

path = sys.argv[1]
text = open(path).read()
if text.count(OLD) != 1:
    sys.exit(f"FATAL: {path}: the itstool_join block is not there exactly once")
open(path, "w").write(text.replace(OLD, NEW))
