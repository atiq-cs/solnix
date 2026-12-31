#!/usr/bin/env bash
# test-image-identity-gate.sh [gate]: solnix-image-identity-gate.sh against crafted images. Every case asserts the gate's EXIT
# CODE and its verdict line: the gate once printed "REJECT" and then "CLEAN" and exited 0 (findings raised in a pipeline
# subshell), and a test that read only the printed line passed it. The key material is fake (a valid-looking body prefix,
# no real key). Runs on Linux or illumos; needs GNU grep, gzip, tar, xorriso (else the ISO cases are SKIP and the test
# fails), nix-store for the NAR case, and python3 (the gate's image-bytes-scan.py; mk-zfs-fixture.py makes the label fixtures).
#   gate   the script to test (default: the one beside this file). Point it at an old gate for a negative control.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
G=${1:-$HERE/solnix-image-identity-gate.sh}
export LC_ALL=C
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
cd "$W" || exit 2
have() { command -v "$1" >/dev/null 2>&1; }
pass=0 fail=0 skip=0

# Assembled from parts so the committed text is no key block (it would trip gitleaks, as gate-checks.py's selftest does).
H='-----BEGIN OPENSSH PRIVATE ''KEY-----' T='-----END OPENSSH PRIVATE ''KEY-----'
KEY="$H
b3Blbn""NzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
$T"
# a root with the shape of the live media's root: passwd/shadow with locked accounts, an sshd binary-ish blob carrying the
# header TEMPLATE (as the openssh binaries do), a config naming ~/.ssh/id_ed25519
mkroot() { # mkroot <dir>
  mkdir -p "$1/etc/ssh" "$1/root" "$1/usr/bin" "$1/platform"
  printf 'root:x:0:0:Super-User:/root:/sbin/sh\nnobody:x:60001:60001::/:\n' > "$1/etc/passwd"
  printf 'root::19000::::::\nnobody:*LK*:6445::::::\n' > "$1/etc/shadow"
  printf '#IdentityFile ~/.ssh/id_ed25519\n' > "$1/etc/ssh/ssh_config"
  printf '\177ELF\0\0\0%s\0%%s\0' "$H" > "$1/usr/bin/ssh-keygen"
}
mkiso() { xorriso -as mkisofs -R -o "$1" "$2" >/dev/null 2>&1; }   # mkiso <out.iso> <dir>
mktar() { tar -C "$2" -cf "$1" .; }                                # mktar <out.tar> <dir>

# expect <want-exit> <want-line-regex> <name> <file>
expect() {
  local want=$1 re=$2 name=$3 f=$4 out rc
  [ -e "$f" ] || { echo "SKIP $name (fixture not built: missing tool)"; skip=$((skip + 1)); return; }
  out=$(env ${EXP_ENV:-} bash "$G" "$f" 2>&1); rc=$?   # EXP_ENV: extra VAR=value for this case
  if [ "$rc" = "$want" ] && printf '%s\n' "$out" | grep -qE -e "$re"; then echo "PASS $name (exit $rc)"; pass=$((pass + 1))
  else echo "FAIL $name: exit $rc (want $want), output:"; printf '%s\n' "$out" | sed 's/^/    /'; fail=$((fail + 1)); fi
}

# --- clean fixtures (must exit 0) ---
mkroot clean; mktar clean.tar clean
mkdir -p ciso/platform/i86pc/amd64; mkroot cba; mktar cba.tar cba; gzip -c cba.tar > ciso/platform/i86pc/amd64/boot_archive
mkroot cst; nix-store --dump cst > ciso/x.nar 2>/dev/null || true
have xorriso && mkiso clean.iso ciso
# --- bad fixtures (each must exit 1) ---
mkroot k1; printf '%s\n' "$KEY" > k1/etc/ssh/ssh_host_ed25519_key; mktar key.tar k1
mkroot c1; mkdir -p c1/root/.ssh; printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample nobody@example\n' > c1/root/.ssh/authorized_keys; mktar cred.tar c1
mkroot i1; printf 'gburd:x:1000:10::/home/user:/bin/sh\n' >> i1/etc/passwd; mktar ident.tar i1
mkroot i2; printf 'staff::10:gburd\n' > i2/etc/group; mktar ident-eol.tar i2
mkroot h1; printf 'bob:$6$abcdefgh$0123456789abcdefABCDEF./:19000::::::\n' >> h1/etc/shadow; mktar hash.tar h1
if have xorriso; then
  mkroot ba; printf '%s\n' "$KEY" > ba/etc/ssh/ssh_host_ed25519_key; mktar ba.tar ba
  mkdir -p kiso/platform/i86pc/amd64; gzip -c ba.tar > kiso/platform/i86pc/amd64/boot_archive; mkiso key-in-bootarchive.iso kiso
  mkdir -p inner; printf '%s\n' "$KEY" > inner/id_ed25519; mkiso inner.iso inner
  mkdir -p outer; mv inner.iso outer/solnix-store.iso; mkiso nested.iso outer
  # the key only in an appended partition (the ESP/scratch shape): not in any file the ISO's directory tree lists
  mkdir -p piso; printf 'x\n' > piso/README; printf '%s\n' "$KEY" > part.img; dd if=/dev/zero bs=1k count=64 >> part.img 2>/dev/null
  xorriso -as mkisofs -R -o key-in-partition.iso -append_partition 2 0xef part.img piso >/dev/null 2>&1
fi
mkroot n1; printf '%s\n' "$KEY" > n1/etc/ssh/ssh_host_ed25519_key; nix-store --dump n1 > key.nar 2>/dev/null || rm -f key.nar
[ -s key.nar ] && gzip -c key.nar > key.nar.gz
# raw byte mode (what ami-bank.sh runs on the raw device): a key in the middle of a sparse-ish raw image, past BIG
{ dd if=/dev/zero bs=1M count=70 2>/dev/null; printf '%s\n' "$KEY"; dd if=/dev/zero bs=1M count=2 2>/dev/null; } > key-raw.img
{ dd if=/dev/zero bs=1M count=70 2>/dev/null; printf 'nothing\n'; } > clean-raw.img
{ dd if=/dev/zero bs=1k count=8 2>/dev/null; printf 'gburd:x:1000:10::/export/home/x:/bin/sh\n'; } > ident-raw.img
# a tar holding a device node (util-tests' cpio fixtures do): extraction cannot mknod unprivileged; the regular files
# must still be scanned, clean -> exit 0, with a key beside the node -> exit 1. Built with python's tarfile (no root).
if have python3; then
  python3 - "$KEY" <<'PY'
import io, sys, tarfile
for name, extra in (("devnode.tar", None), ("devnode-key.tar", sys.argv[1].encode() + b"\n")):
    with tarfile.open(name, "w", format=tarfile.USTAR_FORMAT) as t:
        n = tarfile.TarInfo("node"); n.type = tarfile.BLKTYPE; n.devmajor, n.devminor = 13, 17; t.addfile(n)
        d = b"hello\n"; i = tarfile.TarInfo("etc/motd"); i.size = len(d); t.addfile(i, io.BytesIO(d))
        if extra: i = tarfile.TarInfo("etc/ssh/ssh_host_ed25519_key"); i.size = len(extra); t.addfile(i, io.BytesIO(extra))
PY
fi
# a corrupt container must not read as CLEAN
printf '\037\213\010\000garbage' > corrupt.gz
# age identities. The bare prefix with a pattern (a recipe that redacts age-keygen's example by shape) is no key material;
# prefix + a 58-char upper-case Bech32 body is. Both assembled from parts here, as the key above is.
AP='AGE-SECRET-''KEY-1' AB=$(printf 'QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L%.0s' 1 2) AB=${AB:0:58}
mkroot ag0; printf "      k='%s[02-9ACDEFGHJKLMNPQRSTUVWXYZ]\\{58\\}'\n      sed -i \"s/\$k/%s.../\" keygen.go\n" "$AP" "$AP" > ag0/recipe.nix
mktar age-pattern.tar ag0   # ag0 itself is the tree case the image hit (a lone file is byte-scanned, which needs a body)
printf '# created: 2026-11-09\n%s%s\n' "$AP" "$AB" > age-id.txt
mkroot ag1; cp age-id.txt ag1/root/key.txt; mktar age-id.tar ag1
mkroot ag2; cp age-id.txt ag2/etc/x.txt; mktar ag2.tar ag2; mkdir -p agba/platform/i86pc/amd64; gzip -c ag2.tar > agba/platform/i86pc/amd64/boot_archive
mktar age-id-bootarchive.tar agba
# build-host identity (infra 2026-11-15): S4 host names in bytes and ZFS vdev labels naming the build host. The label fixtures
# are synthetic (image-bytes-scan.py reads the XDR config; zdb cannot open them), so the zdb history step is skipped for
# them with GATE_NO_ZDB: the history half has its own negative control on a real pool, made where zdb exists (zpool create on
# illumos: the build host's identity-gate run, or test-image-identity-gate.sh POOLDIR=<dir with lixi.raw and solnix.raw>).
MKZ="$HERE/mk-zfs-fixture.py"
if have python3 && [ -r "$MKZ" ]; then
  python3 "$MKZ" zlabel-lixi.img lixi && python3 "$MKZ" zlabel-solnix.img solnix && python3 "$MKZ" zlabel-hostid.img solnix 0x8a3f12
  python3 "$MKZ" zlabel-bare.img lixi - --bare
fi
printf 'x\0built on lixi by y\0' > s4-raw.img
mkroot s4t; printf '# measured on lixi, 2026-11-15\n' > s4t/etc/notes; mktar s4.tar s4t
mkroot s4w; printf 'dixieland lixir floki_x DIXI\n' > s4w/etc/words; mktar s4-words.tar s4w
# negative control for the scanner's window edge: an S4 hit straddling its 4 MiB read size
{ dd if=/dev/zero bs=1 count=$(( (4 << 20) - 10 )) 2>/dev/null; printf 'built on lixi\0'; } > s4-edge.img
# every private name, not only the NAR gate's five: a machine (werk) and an EC2 account (woof) in a host context
mkroot s4x; printf 'built on werk\nbuilt on woof\n' > s4x/etc/notes; mktar s4-more-names.tar s4x
# the solnix-channel copy: a bare machine name in a comment REJECTs there (any case), and not elsewhere; the same tree with
# the comment reworded and a package that shares an account's name (melody) is CLEAN
CH=nix/store/00000000000000000000000000000000-solnix-channel/pkgs
mkroot chb; mkdir -p chb/$CH; printf '# measured on the test laptop, 2026-11-21\nmelody = pkg { };\n' > chb/$CH/a.nix; mktar chan-clean.tar chb
mkroot cha; mkdir -p cha/$CH; printf '# Lixi saw it, 2026-11-21\n' > cha/$CH/a.nix; mktar chan-name.tar cha
mkroot chm; mkdir -p chm/$CH; printf '# from meh home.packages\n' > chm/$CH/a.nix; mktar chan-word.tar chm
# chiuso is an account and Italian for "closed": in third-party text (glib's it/glib20.mo) it is prose even after "on",
# in our own source copy it is the account, and a real host name in the same third-party file still REJECTs
MO=share/locale/it/LC_MESSAGES
mkroot itw; mkdir -p itw/$MO; printf 'built on chiuso \0stato chiuso\0' > itw/$MO/glib20.mo; mktar it-word.tar itw
mkroot ith; mkdir -p ith/$MO; printf 'stato chiuso\0built on floki \0' > ith/$MO/glib20.mo; mktar it-host.tar ith
mkroot chc; mkdir -p chc/$CH; printf '# built on chiuso \n' > chc/$CH/a.nix; mktar chan-it.tar chc
mkroot chn; mkdir -p chn/etc; printf '# Lixi saw it, 2026-11-21\n' > chn/etc/notes; mktar chan-outside.tar chn
# cpio: opened by GNU cpio or bsdtar, else scanned as opaque bytes (illumos /usr/bin/cpio): a key inside REJECTs either way
python3 - "$KEY" <<'PY'
import sys
def newc(members):
    out = b""
    for i, (name, data) in enumerate(members + [("TRAILER!!!", b"")]):
        n = name.encode() + b"\0"
        out += b"070701" + b"".join(b"%08X" % v for v in (i + 1, 0o100644, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(n), 0)) + n
        out += b"\0" * (-(110 + len(n)) % 4) + data + b"\0" * (-len(data) % 4)
    return out
open("clean.cpio", "wb").write(newc([("etc/motd", b"hello\n")]))
open("key.cpio", "wb").write(newc([("etc/motd", b"hello\n"), ("etc/ssh/ssh_host_ed25519_key", sys.argv[1].encode() + b"\n")]))
PY
mkroot cpt; cp key.cpio cpt/fixture.cpio; mktar key-cpio.tar cpt
# S4 inside a gzipped boot_archive in an ISO: only a scan at every container level sees it
if have xorriso; then mkdir -p s4iso/platform/i86pc/amd64; gzip -c s4.tar > s4iso/platform/i86pc/amd64/boot_archive; mkiso s4-bootarchive.iso s4iso; fi

expect 0 '^CLEAN clean.tar$'  "clean tar"                   clean.tar
expect 0 '^CLEAN clean.iso$'  "clean ISO (gz boot_archive + NAR inside)" clean.iso
expect 0 '^CLEAN clean-raw.img$' "clean raw image (byte mode)" clean-raw.img
expect 1 'REJECT key.tar.*private key'   "private key in a tar"       key.tar
expect 1 "REJECT cred.tar.*credential file 'authorized_keys'" "credential file in a tar" cred.tar
expect 1 'REJECT ident.tar.*identity'    "identity string at line start in a tar" ident.tar
expect 1 'REJECT ident-eol.tar.*identity' "identity string at line end in a tar" ident-eol.tar
expect 1 "REJECT hash.tar.*account 'bob' has a password hash" "non-root password hash in a tar" hash.tar
expect 1 'REJECT key-in-bootarchive.iso!iso:/platform/i86pc/amd64/boot_archive!gz!tar:/etc/ssh/ssh_host_ed25519_key' \
         "key in a gzipped boot_archive inside an ISO" key-in-bootarchive.iso
expect 1 'REJECT nested.iso!iso:/solnix-store.iso!iso:/id_ed25519' "key in an ISO inside an ISO" nested.iso
expect 1 'REJECT key-in-partition.iso\(whole iso\)' "key only in an appended ISO partition" key-in-partition.iso
expect 1 'REJECT key.nar' "key in a NAR"                key.nar
expect 1 'REJECT key.nar.gz!gz' "key in a gzipped NAR"   key.nar.gz
expect 1 'REJECT key-raw.img: private key BODY' "key in a raw image (byte mode, ami-bank.sh)" key-raw.img
expect 1 'REJECT ident-raw.img: maintainer identity' "identity at line start in a raw image (byte mode)" ident-raw.img
expect 2 '^ERROR corrupt.gz' "corrupt gzip: not CLEAN"   corrupt.gz
expect 0 '^CLEAN devnode.tar$' "tar with a device node: CLEAN" devnode.tar
expect 1 'REJECT devnode-key.tar.*private key' "tar with a device node and a key: REJECT" devnode-key.tar
expect 0 '^CLEAN ag0$' "bare age prefix in a redaction pattern (root tree): CLEAN" ag0
expect 0 '^CLEAN age-pattern.tar$' "bare age prefix in a redaction pattern (tar): CLEAN" age-pattern.tar
expect 1 'REJECT age-id.txt: (age secret|sops/age)' "age identity (prefix + 58-char body) in a text file" age-id.txt
expect 1 'REJECT age-id.tar!tar:/root/key.txt: sops/age' "age identity in a tar" age-id.tar
expect 1 'REJECT age-id-bootarchive.tar!tar:/platform/i86pc/amd64/boot_archive!gz!tar:/etc/x.txt: sops/age' \
         "age identity in a gzipped boot_archive" age-id-bootarchive.tar
EXP_ENV='GATE_NO_ZDB=1 GATE_NO_POOLTREE=1'
expect 1 "REJECT zlabel-lixi.img: pool 0 vdev label L0: hostname 'lixi'" "vdev label names the build host (GPT disk)" zlabel-lixi.img
expect 1 "REJECT zlabel-bare.img: pool 0 vdev label L3: hostname 'lixi'" "vdev label names the build host (bare vdev)" zlabel-bare.img
expect 1 'REJECT zlabel-hostid.img: pool 0 vdev label L0: hostid 9060114' "vdev label carries a hostid" zlabel-hostid.img
expect 0 '^CLEAN zlabel-solnix.img$' "vdev labels hostname solnix, no hostid: CLEAN" zlabel-solnix.img
EXP_ENV='GATE_NO_ZDB= GATE_NO_POOLTREE=1'
expect 2 '^ERROR zlabel-solnix.img' "a pool whose history zdb cannot read (synthetic labels) is not CLEAN" zlabel-solnix.img
EXP_ENV=
expect 1 "REJECT s4-raw.img: host name 'lixi'" "S4 host name in a raw image (byte mode)" s4-raw.img
expect 1 "REJECT s4-edge.img: host name 'lixi'" "S4 host name across the scanner's 4 MiB window edge" s4-edge.img
expect 1 "REJECT s4.tar!tar:/etc/notes: host name 'lixi'" "S4 host name in a comment in a tar" s4.tar
expect 1 "REJECT s4-bootarchive.iso!iso:/platform/i86pc/amd64/boot_archive!gz!tar:/etc/notes: host name 'lixi'" \
         "S4 host name in a gzipped boot_archive inside an ISO" s4-bootarchive.iso
expect 0 '^CLEAN s4-words.tar$' "S4 words that are not host names (dixieland, lixir, DIXI): CLEAN" s4-words.tar
expect 1 "REJECT s4-more-names.tar!tar:/etc/notes: host name 'werk'" "S4 a machine beyond the NAR gate's five" s4-more-names.tar
expect 1 "REJECT s4-more-names.tar!tar:/etc/notes: host name 'woof'" "S4 an EC2 account name" s4-more-names.tar
expect 0 '^CLEAN chan-clean.tar$' "channel copy, generic wording + a package named like an account: CLEAN" chan-clean.tar
expect 1 "REJECT chan-name.tar!tar:/$CH/a.nix: private name 'lixi' in the solnix-channel" \
         "NEG channel copy: a bare machine name in a comment REJECTs" chan-name.tar
expect 1 "REJECT chan-word.tar!tar:/$CH/a.nix: private name 'meh' in the solnix-channel" \
         "NEG channel copy: a machine that is a common word (meh) REJECTs there" chan-word.tar
expect 1 "REJECT chan-it.tar!tar:/$CH/a.nix: private name 'chiuso' in the solnix-channel" \
         "NEG channel copy: an account that is an Italian word (chiuso) REJECTs there" chan-it.tar
expect 0 '^CLEAN it-word.tar$' "chiuso in a third-party message catalogue, after 'on' too: CLEAN" it-word.tar
expect 1 "REJECT it-host.tar!tar:/$MO/glib20.mo: host name 'floki'" "NEG a real host name in that same catalogue REJECTs" it-host.tar
expect 0 '^CLEAN chan-outside.tar$' "the same bare word outside a channel copy (prose, no host context): CLEAN" chan-outside.tar
expect 0 '^CLEAN clean.cpio$' "clean cpio archive: CLEAN" clean.cpio
expect 1 'REJECT key.cpio.*private key' "private key in a cpio archive" key.cpio
expect 1 'REJECT key-cpio.tar!tar:/fixture.cpio.*private key' "private key in a cpio inside a tar" key-cpio.tar
# the zdb history half, on REAL pools (zpool create on illumos; the fixture maker for these is the build host's job):
#   POOLDIR/lixi.raw      created and exported under nodename lixi -> REJECT (labels, history, S4 in the label bytes)
#   POOLDIR/lixihist.raw  created under lixi, exported under solnix: export rewrites the labels, the history keeps the
#                         host -> REJECT on the history alone (the labels are clean: the case a label-only check misses)
#   POOLDIR/solnix.raw    all under solnix -> CLEAN
if [ -n "${POOLDIR:-}" ]; then
  expect 1 "REJECT lixi.raw: pool 0 vdev label L0: hostname 'lixi'" "real pool exported on host lixi: label" "$POOLDIR/lixi.raw"
  expect 1 "REJECT lixi.raw: pool 0 [(][^)]*[)] history: create record uts nodename 'lixi'" "real pool made on host lixi: history" "$POOLDIR/lixi.raw"
  expect 1 "REJECT lixihist.raw: pool 0 [(][^)]*[)] history: a record made on host 'lixi'" \
         "real pool made on lixi, exported on solnix (labels clean): history" "$POOLDIR/lixihist.raw"
  expect 0 '^CLEAN solnix.raw$' "real pool made and exported on host solnix: CLEAN" "$POOLDIR/solnix.raw"
fi
# the pool tree half, on REAL compressed pools (scripts/mk-pooltree-fixture.sh makes them on an illumos build
# host, as root; the gate imports them read-only, so this runs there too):
#   POOLTREE/pooltree-host.raw   a machine name in a gzip-compressed dataset (deflate's Huffman codes leave no
#                                plain text): REJECT through the dataset, and byte mode alone (GATE_NO_POOLTREE) does not
#                                see it: the blind spot this closes.  (lz4, the images' compression=on, keeps the first
#                                copy of a text as a literal and back-references the rest, so it hides names by chance.)
#   POOLTREE/pooltree-clean.raw  the same layout, clean -> CLEAN
if [ -n "${POOLTREE:-}" ]; then
  expect 1 "REJECT pooltree-host.raw!zfs:[^ ]*/var/log:/notes.txt: host name 'lixi'" \
         "NEG a machine name in a compressed dataset REJECTs" "$POOLTREE/pooltree-host.raw"
  EXP_ENV='GATE_NO_POOLTREE=1'
  expect 0 '^CLEAN pooltree-host.raw$' "the same image in byte mode only: CLEAN (the blind spot)" "$POOLTREE/pooltree-host.raw"
  EXP_ENV=
  expect 0 '^CLEAN pooltree-clean.raw$' "a clean compressed pool read through its datasets: CLEAN" "$POOLTREE/pooltree-clean.raw"
fi

echo "test-image-identity-gate: $pass pass, $fail fail, $skip skip ($G)"
[ $fail = 0 ] && [ $skip = 0 ]
