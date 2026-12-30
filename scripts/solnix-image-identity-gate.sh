#!/usr/bin/env bash
# solnix-image-identity-gate.sh <image-file|root-dir> [...]
#
# Refuses any image (raw, raw.gz, .img, .img.gz, .zst, ISO, tar) that carries a personal identity or any credential
# material. The image equivalent of the NAR content gate. Run on the DECOMPRESSED bytes (we decompress here).
#
# infra 2026-11-06 asked it to refuse an image containing:
#   - a private key block (OpenSSH / PEM / PGP / PuTTY);
#   - a crypt hash for any account other than an empty or locked root;
#   - any authorized_keys, known_hosts, .netrc, .git-credentials, sops or age file;
#   - the strings `gburd`, `greg@burd.me` or `/home/gburd`.
#
# Exit 0 = clean (prints "CLEAN <file>"); 1 = REJECT (prints each finding, no secret VALUES — only the offending path and a
# label); 2 = usage, cannot read, or a container it found but could not open: never CLEAN on bytes it did not look at.
# It never prints a key body or a hash value.
#
# Scope: the content of the image and of every container inside it. An ISO or a tar is extracted (nothing is mounted) and
# every file in it is scanned: text files with the full rules, binary files with the strong-evidence byte rules
# (scan_bytes), and a file that is itself a container -- gzip, xz, zstd, bzip2, tar, cpio or ISO, recognised by its magic,
# not its name (the live media's boot_archive is a gzipped UFS image, solnix-store.iso an ISO of NARs) -- is opened and
# scanned the same way, down to GATE_MAXDEPTH (4) levels. An ISO is also byte-scanned whole, which covers its system area and
# the appended GPT partitions (ESP, scratch) that extraction does not see. A directory argument (an image root mounted
# read-only, or the ramdisk root before it is unmounted) gets the exact tree scan. A raw disk image is byte-scanned, and
# each ZFS pool in it is read through its datasets too (the pool tree scan, below): byte mode cannot see inside a
# compressed ZFS block (an image pool has compression=on; the 600aa649 EC2 image passed byte mode with the same three
# machine names its installer media, gated as trees, was rejected for), nor tell a credential FILE by its name.
# shortcut: byte mode cannot see a .gz file inside a UFS image either; gate the mounted root as a directory for that.
#
# Build-host identity (infra 2026-11-15: the 11-10 cloud images' pool said `hostname = <a LAN host>` in every vdev label and
# `uts <that host> ...` in its zpool history; neither is a file, so the rules above never saw them). Two more checks:
#   - S4, gate-checks.py's host contexts (imported by scripts/image-bytes-scan.py, so they cannot drift from the NAR gate)
#     around every private machine and account name in image-bytes-scan.py's HOST_NAMES, over every byte of every file at
#     every container level: "built on <host>", "<host>.lan". No allowlist: an image names none of them (maintainer
#     2026-11-21). In a solnix-channel source copy found as a tree, any CHANNEL_NAMES name is a finding in any context (S4-CHAN):
#     that copy is prose a user reads, and its uncompressed text is what counts, so gate the unpacked media or mounted root
#     too, not only the raw pool image (lz4 blocks split words there, and can hide or invent a context).
#   - the pools of a raw/disk image (every GPT partition whose vdev labels decode, or a bare vdev): each of the four labels'
#     hostname must be `solnix` (or absent) and its hostid absent or 0; and `zdb -e -hh` (no import: on a carved copy of the
#     partition) over the pool history: every record's host and the create record's uts nodename must be `solnix`.
#     Without zdb (a Linux helper) the history is not read: that is an ERROR (exit 2), never CLEAN; GATE_NO_ZDB=1 skips it
#     with a WARN, for the Linux banking helper whose image was already history-checked where it was built.
#   So an image's pool is made on a builder whose nodename is solnix and hostid 0 (zpool history cannot be scrubbed later).
#   - the pool tree scan (illumos, as root): the image is attached as a READ-ONLY labeled lofi (lofiadm -r -l -a) and its
#     pool imported read-only under a temporary name, with an altroot and no mounts, from a directory holding only that
#     lofi's nodes (zpool import -d <dir> -o readonly=on -R <tmp> -N -t <guid> <name>): the import scans none of the
#     host's disks and writes nothing to the image (no label rewrite, no history record; a read-only pool does not
#     autoexpand, so syseventd's lofi suspend cannot happen). Each filesystem is then mounted by itself (zfs mount -O, or
#     mount -F zfs for a legacy one) and gated as a tree; a canmount=off filesystem, which the image never mounts, must
#     hold no file (zdb -e on the exported pool), and a volume is byte-scanned through its block device. A snapshot is not read,
#     so one is an ERROR. Without lofiadm, zpool, zfs and zdb, or not as root, the contents are not read: an ERROR (exit 2),
#     never CLEAN; GATE_NO_POOLTREE=1 skips it with a WARN, for the Linux banking helper (the image was gated where it
#     was built). Run it on the image's own build host, never a shared one: an import that hangs holds the host.
#
# Needs GNU grep (-a, -r, -Z), gzip, tr, od, dd (no strings(1)), plus xz/zstd/bzip2/cpio/xorriso (or bsdtar)/nix-store when such a container
# is met; a missing one is exit 2. Temp space: $TMPDIR, as large as the biggest container unpacked. Tested by
# scripts/test-image-identity-gate.sh, which asserts every fixture's EXIT CODE: the gate once printed REJECT and then CLEAN
# and exited 0, because its findings were raised in pipeline subshells.
set -u
export LC_ALL=C   # bytes, not characters: a UTF-8 locale makes grep -a slow and tr's classes multibyte
SELF=${0##*/}
MAXDEPTH=${GATE_MAXDEPTH:-4}
rej=0 err=0 any_rej=0 any_err=0

# tools. GNU grep is required: illumos /usr/bin/grep has no -r/-a/-Z, and a grep that cannot run a pattern reports
# "no match", i.e. CLEAN. strings(1) is not used: Debian cloud images have no binutils.
have() { command -v "$1" >/dev/null 2>&1; }
GREP=grep; have ggrep && GREP=ggrep
$GREP --version 2>/dev/null | $GREP -q 'GNU grep' || { echo "$SELF: needs GNU grep (ggrep or grep)" >&2; exit 2; }
have gzip && have od && have dd && have tr || { echo "$SELF: needs gzip, od, dd and tr" >&2; exit 2; }
PY=${GATE_PYTHON:-python3}; SCAN="$(cd "$(dirname "$0")" && pwd)/image-bytes-scan.py"
"$PY" -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null && [ -r "$SCAN" ] \
  || { echo "$SELF: needs python3 >= 3.9 (GATE_PYTHON) and image-bytes-scan.py + gate-checks.py beside this script" >&2; exit 2; }
NEUTRAL_HOST=solnix

# patterns. Values are never printed; we print the LABEL and the file path only.
# Private-key block headers (any kind). Text files only: in a text file a header is a key file.
PK_RE='-----BEGIN (OPENSSH|RSA|DSA|EC|ENCRYPTED|PGP|OPENSSH\ )?\ ?PRIVATE KEY( BLOCK)?-----|PuTTY-User-Key-File-'
# crypt hashes: $1$,$2a/b/y$,$5$,$6$,$y$,$gy$ ... in a passwd/shadow context.
CRYPT_RE='\$(1|2[aby]|5|6|y|gy|7)\$[./A-Za-z0-9]'
# identity strings. gburd as a token: no letter or digit on either side, and a line edge counts as a side (the old
# [^a-z0-9]gburd[^a-z0-9] missed "gburd:x:1000:..." at the start of a passwd line and "staff::10:gburd" at the end).
ID_RE='greg@burd[.]me|/home/gburd|(^|[^a-z0-9])gburd([^a-z0-9]|$)'
# credential/identity FILES by basename.
CRED_FILES='authorized_keys known_hosts .netrc .git-credentials .pgpass'
# sops/age material. An age identity is the prefix plus its 58-character upper-case Bech32 body; the bare prefix is not key
# material (a recipe that redacts age-keygen's example by pattern names it, and B18 also needs a body).
SOPS_RE='sops:|ENC\[AES256_GCM|AGE-SECRET-KEY-1[QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L]{58}|-----BEGIN AGE ENCRYPTED FILE-----|age1[0-9a-z]{58}'
# strong evidence in raw bytes (binaries, filesystem blocks): real key material only, never a bare header. The openssh
# binaries carry "BEGIN OPENSSH PRIVATE KEY" and sshd_config names ~/.ssh/id_ed25519 as TEXT. b3BlbnNzaC1rZXkt is base64
# "openssh-key-", the body of every OpenSSH private key; a PEM header counts only with a base64 body line after it.
# (Assembled from parts: the literal header + body text in this file would itself trip a secret scanner.)
KEYBODY_RE="b3Blbn"'NzaC1rZXkt|-----BEGIN PGP PRIVATE ''KEY BLOCK-----|PuTTY-User-Key-File-[0-9]'
PEMHDR_RE='-----BEGIN (RSA|EC|DSA|ENCRYPTED) PRIVATE ''KEY-----'
AGE_RE='AGE-SECRET-KEY-1[0-9A-Z]{20,}|ENC\[AES256_GCM,data:'
SHADOWLINE_RE='(^|[^A-Za-z0-9_.-])[A-Za-z0-9_][A-Za-z0-9_.-]*:\$(1|2[aby]|5|6|y|gy)\$[./A-Za-z0-9]'
IDBYTES_RE='greg@burd[.]me|/home/gburd|(^|[^A-Za-z0-9])gburd([^A-Za-z0-9]|$)'
ANY_RE="$KEYBODY_RE|$PEMHDR_RE|$AGE_RE|$IDBYTES_RE|$SHADOWLINE_RE|BEGIN OPENSSH PRIVATE ""KEY"

finding() { echo "REJECT $1: $2"; rej=1; }
fatal()   { echo "$SELF: $1" >&2; err=1; }

# shadow check: a crypt hash is allowed ONLY for root when the field is locked (*LK*, !, *, or empty). Anything else rejects.
scan_shadow() { # scan_shadow <path-label> <file>
  local lbl=$1 f=$2 user pw
  [ -r "$f" ] || return 0
  while IFS=: read -r user pw _; do
    case "$pw" in
      ''|'*'|'!'|'!!'|'*LK*'|'NP'|'UP'|'*NP*') continue ;;   # locked / no-login
    esac
    if printf '%s' "$pw" | $GREP -Eq -e "$CRYPT_RE"; then
      [ "$user" = root ] && finding "$lbl" "root has a set password hash (must be locked/empty in a public image)" \
        || finding "$lbl" "account '$user' has a password hash"
    fi
  done < "$f"
}

# grep's exit: 0 match, 1 none, >1 it could not read -- which must not read as "none"
g() { "$GREP" "$@"; local r=$?; [ $r -gt 1 ] && fatal "grep failed (rc $r) on ${*: -1}"; [ $r = 0 ]; }

# byte scan of one file: a raw image (or block device), or a binary file inside a tree. One streaming pass: tr -cs turns
# every run of non-printable bytes into one newline (grep -a buffers a whole "line", and a raw image's gigabytes of zeros
# would be one line), and grep keeps only the lines that can hold a finding, plus the next one (a PEM body follows its
# header). Every pattern is printable ASCII, so the reduction loses none, and a run boundary is a word boundary for the
# identity rule as any non-alphanumeric byte is. A read error is an error, never "no match".
scan_bytes() { # scan_bytes <file> <label>
  local f=$1 lbl=$2 h=$TMPD/hits ps
  tr -cs '\040-\176' '\n' < "$f" 2>/dev/null | $GREP -aE -A1 -e "$ANY_RE" > "$h"; ps="${PIPESTATUS[0]} ${PIPESTATUS[1]}"
  case "$ps" in "0 0"|"0 1") : ;; *) fatal "$lbl: could not read it (tr/grep rc $ps)"; return ;; esac
  { g -aqE -e "$KEYBODY_RE" "$h" || $GREP -aA1 -E -e "$PEMHDR_RE" "$h" | $GREP -aqE '^[A-Za-z0-9+/]{40}'; } \
    && finding "$lbl" "private key BODY (byte scan: real key material)"
  g -aqE -e "$AGE_RE" "$h" && finding "$lbl" "age secret / sops ciphertext (byte scan)"
  g -aqE -e "$IDBYTES_RE" "$h" && finding "$lbl" "maintainer identity string (byte scan)"
  g -aqE -e "$SHADOWLINE_RE" "$h" && finding "$lbl" "shadow-shaped line with a password hash (byte scan)"
  # inconclusive marker -> WARN only (the ssh binaries carry this header as a template)
  if g -aq "BEGIN OPENSSH PRIVATE ""KEY" "$h" && ! g -aq "b3Blbn""NzaC1rZXkt" "$h"; then
    echo "WARN $lbl: BEGIN-OPENSSH marker with no key body (likely the ssh binaries template)"; fi
  return 0
}

# what a file is, by its first bytes (ISO9660: "CD001" at byte 32769). Prints gz|xz|zst|bz2|cpio|nar|iso|tar or nothing.
kind_of() { # kind_of <file>
  local m
  m=$(od -An -tx1 -N6 "$1" 2>/dev/null | tr -d ' \n')
  case "$m" in
    1f8b*) echo gz; return ;; fd377a585a00) echo xz; return ;; 28b52ffd*) echo zst; return ;; 425a68*) echo bz2; return ;;
    303730373031*|303730373032*|303730373037*|c771*|71c7*) echo cpio; return ;;
    0d0000000000) [ "$(dd if="$1" bs=1 skip=8 count=13 2>/dev/null | tr -d '\000')" = nix-archive-1 ] && { echo nar; return; } ;;
  esac
  [ "$(dd if="$1" bs=1 skip=32769 count=5 2>/dev/null | tr -d '\000')" = CD001 ] && { echo iso; return; }
  [ "$(dd if="$1" bs=1 skip=257 count=5 2>/dev/null | tr -d '\000')" = ustar ] && echo tar
}

# true iff every error line names a device node it could not create (mknod), plus the tools' summary lines
only_mknod() { # only_mknod <stderr-file>
  [ -s "$1" ] || return 1
  ! $GREP -vE 'Cannot mknod: Operation not permitted|Exiting with failure status due to previous errors|^[0-9]+ blocks?$' "$1" | $GREP -q .
}

# unpack a container into <dest>: archives as a tree, streams as <dest>/data. Nonzero if it cannot.
open_container() { # open_container <kind> <file> <dest>
  local k=$1 f=$2 d=$3
  case "$k" in
    gz)   gzip -dc "$f" > "$d/data" ;;
    xz)   have xz && xz -dc "$f" > "$d/data" ;;
    zst)  have zstd && zstd -qdc "$f" > "$d/data" ;;
    bz2)  have bzip2 && bzip2 -dc "$f" > "$d/data" ;;
    # A device node in an archive (test fixtures: util-tests' cpio/files hold a block node) cannot be created without
    # privilege and carries no content; the archive's regular files still extract, so that one refusal is not an error.
    tar)  tar -C "$d" -xf "$f" 2>"$d.err" || only_mknod "$d.err" ;;
    # GNU cpio, else bsdtar (both refuse absolute names). illumos /usr/bin/cpio takes neither GNU option and would write an
    # absolute name where it says, so without either tool the archive is scanned as opaque bytes: cpio stores file data
    # unencoded, so the byte rules and S4 see every member (rc 3 tells scan_file).
    cpio) if cpio --version 2>/dev/null | $GREP -q 'GNU cpio'; then
            (cd "$d" && cpio -idm --quiet --no-absolute-filenames 2>"$d.err") < "$f" || only_mknod "$d.err"
          elif have bsdtar; then bsdtar -C "$d" -xf "$f" 2>"$d.err" || only_mknod "$d.err"
          else return 3; fi ;;
    nar)  have nix-store && nix-store --restore "$d/nar" < "$f" 2>/dev/null ;;
    iso)  { if have xorriso; then xorriso -osirrox on -indev "$f" -extract / "$d" >/dev/null 2>&1
            elif have bsdtar; then bsdtar -C "$d" -xf "$f" 2>/dev/null; else false; fi; } || return 1
          chmod -R u+rwX "$d" 2>/dev/null; return 0 ;;   # xorriso keeps the ISO's read-only modes; the temp dir must go
    *)    false ;;
  esac
}

# scan one file: a container is opened and what is inside scanned; anything else is byte-scanned
scan_file() { # scan_file <file> <label> <depth>
  local f=$1 lbl=$2 dep=$3 k sub rc
  k=$(kind_of "$f")
  [ -n "$k" ] || { scan_bytes "$f" "$lbl"; s4_scan "$f" "$lbl"; return; }
  [ "$dep" -lt "$MAXDEPTH" ] || { fatal "$lbl: $k container nested deeper than $MAXDEPTH (GATE_MAXDEPTH)"; return; }
  sub=$(mktemp -d "$TMPD/c.XXXXXX") || { fatal "mktemp failed"; return; }
  open_container "$k" "$f" "$sub"; rc=$?
  if [ $rc = 3 ]; then
    echo "WARN $lbl: no GNU cpio or bsdtar here: cpio archive scanned as bytes (no per-member file rules)"
    scan_bytes "$f" "$lbl"; s4_scan "$f" "$lbl"
  elif [ $rc = 0 ]; then
    case "$k" in
      gz|xz|zst|bz2) scan_file "$sub/data" "$lbl!$k" $((dep + 1)) ;;
      *) scan_tree "$sub" "$lbl!$k:" $((dep + 1)); [ "$k" = iso ] && { scan_bytes "$f" "$lbl(whole iso)"; s4_scan "$f" "$lbl(whole iso)"; } ;;
    esac
  else
    fatal "$lbl: cannot open the $k container (missing tool, or corrupt)"
  fi
  rm -rf "$sub"
}

# scan a tree. Every finding is raised in THIS shell (process substitution), never in `cmd | while`: a finding raised in a
# pipeline subshell is lost with that subshell.
scan_tree() { # scan_tree <root> <label-prefix> <depth>
  local root=$1 pfx=$2 dep=$3 f n s
  for n in $CRED_FILES; do
    while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "credential file '$n'"; done \
      < <(find "$root" -xdev -name "$n" -type f -print0 2>/dev/null)
  done
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "sops/age file"; done \
    < <(find "$root" -xdev -type f \( -name '*.sops.yaml' -o -name '*.agekey' -o -name 'keys.txt' \) -path '*sops*' -print0 2>/dev/null)
  for s in etc/shadow etc/security/passwd; do [ -f "$root/$s" ] && scan_shadow "$pfx/$s" "$root/$s"; done
  # text files: the full rules
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "private key block"; done < <($GREP -rIlZE -e "$PK_RE" "$root" 2>/dev/null)
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "sops/age-encrypted content"; done < <($GREP -rIlZE -e "$SOPS_RE" "$root" 2>/dev/null)
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "maintainer identity string"; done < <($GREP -rIlZE -e "$ID_RE" "$root" 2>/dev/null)
  # a file the scan cannot read would be "no match": refuse instead
  while IFS= read -r -d '' f; do fatal "$pfx${f#"$root"}: unreadable, not scanned"; done < <(find "$root" -xdev -type f ! -readable -print0 2>/dev/null)
  # the files -I skipped (binary, plus empty ones): containers are opened and scanned; the rest get the byte rules, in bulk
  local bin; bin=$(mktemp "$TMPD/b.XXXXXX") || { fatal "mktemp failed"; return; }
  while IFS= read -r -d '' f; do
    [ -s "$f" ] || continue
    if [ -n "$(kind_of "$f")" ]; then scan_file "$f" "$pfx${f#"$root"}" "$dep"; else printf '%s\0' "$f" >> "$bin"; fi
  done < <($GREP -rLZI -e '' "$root" 2>/dev/null)
  bulk_bytes "$bin" "$root" "$pfx"
  s4_scan "$root" "$pfx"
  rm -f "$bin"
}

# scan_bytes's rules over a NUL-separated list of (binary, non-container) files, one grep per rule for the whole list.
# The template WARN is left out here: every ssh binary would raise it.
bulk_bytes() { # bulk_bytes <list> <root> <label-prefix>
  local l=$1 root=$2 pfx=$3 f
  [ -s "$l" ] || return 0
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "private key BODY (byte scan: real key material)"; done \
    < <(xargs -0 $GREP -alZE -e "$KEYBODY_RE" < "$l")
  while IFS= read -r -d '' f; do $GREP -aA1 -E -e "$PEMHDR_RE" "$f" | $GREP -aqE '^[A-Za-z0-9+/]{40}' \
      && finding "$pfx${f#"$root"}" "private key BODY (byte scan: PEM)"; done < <(xargs -0 $GREP -alZE -e "$PEMHDR_RE" < "$l")
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "age secret / sops ciphertext (byte scan)"; done \
    < <(xargs -0 $GREP -alZE -e "$AGE_RE" < "$l")
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "maintainer identity string (byte scan)"; done \
    < <(xargs -0 $GREP -alZE -e "$IDBYTES_RE" < "$l")
  while IFS= read -r -d '' f; do finding "$pfx${f#"$root"}" "shadow-shaped line with a password hash (byte scan)"; done \
    < <(xargs -0 $GREP -alZE -e "$SHADOWLINE_RE" < "$l")
}

# S4 over one file's bytes or every file of a tree, at every container level (called from scan_bytes and scan_tree).
# Every finding is raised in THIS shell: the scanner's output goes to a temp file first.
s4_scan() { # s4_scan <file|dir> <label-prefix>
  local x=$1 pfx=$2 out rc k a w
  out=$(mktemp "$TMPD/s4.XXXXXX") || { fatal "mktemp failed"; return; }
  "$PY" "$SCAN" s4 "$x" > "$out" 2>"$out.err"; rc=$?
  [ $rc = 0 ] || fatal "$pfx: image-bytes-scan s4 failed (rc $rc): $(head -c 300 "$out.err")"
  while read -r k a w; do
    case "$k" in
      S4) finding "$pfx${w%@*}" "host name '$a' in a host context (S4, offset ${w##*@})" ;;
      S4-MORE) echo "  ($pfx${w%@*}: $a more S4 hits)" ;;
      S4-CHAN) finding "$pfx${w%@*}" "private name '$a' in the solnix-channel source copy (S4-CHAN, offset ${w##*@})" ;;
      S4-CHAN-MORE) echo "  ($pfx${w%@*}: $a more S4-CHAN hits)" ;;
      ERR) fatal "$pfx: $a $w" ;;
    esac
  done < "$out"
  rm -f "$out" "$out.err"
}

# the pools of a disk image (a file argument): each vdev label's hostname/hostid, then the pool history.
pool_scan() { # pool_scan <file> <label>
  local img=$1 lbl=$2 out=$TMPD/pools rc k a b c d e
  "$PY" "$SCAN" pools "$img" > "$out" 2>"$out.err"; rc=$?
  [ $rc = 0 ] || fatal "$lbl: image-bytes-scan pools failed (rc $rc): $(head -c 300 "$out.err")"
  while read -r k a b c d e; do
    case "$k" in
      LABEL)
        [ "$c" = BAD ] && { fatal "$lbl: pool $a vdev label $b does not decode (not CLEAN on bytes not read)"; continue; }
        [ "$c" = - ] || [ "$c" = "$NEUTRAL_HOST" ] || finding "$lbl" "pool $a vdev label $b: hostname '$c' (want $NEUTRAL_HOST)"
        [ "$d" = - ] || [ "$d" = 0 ] || finding "$lbl" "pool $a vdev label $b: hostid $d (want none/0)" ;;
      POOL) pool_history "$img" "$lbl" "$a" "$b" "$c" "$d" "$e"; pool_tree "$img" "$lbl" "$a" "$b" "$d" "$e" ;;
      ERR) fatal "$lbl: $a $b $c $d $e" ;;
    esac
  done < "$out"
}

# zdb -e -hh on a sparse copy of the vdev (no lofi, no import: never zpool import here). Field lines, from zdb.c
# dump_history: "history hostname: '<n>'" per record and "uts <nodename> <release>" in the create record's internal str.
pool_history() { # pool_history <img> <label> <idx> <offset> <length> <guid> <name>
  local img=$1 lbl=$2 i=$3 off=$4 len=$5 guid=$6 h=$TMPD/hist$3 v=$TMPD/v$3 n
  if [ -n "${GATE_NO_ZDB:-}" ]; then echo "WARN $lbl: pool $i ($7) history NOT read (GATE_NO_ZDB set)"; return; fi
  have zdb || { fatal "$lbl: pool $i ($7): no zdb here, so its history was not read (GATE_NO_ZDB=1 to skip with a WARN)"; return; }
  mkdir -p "$v" && "$PY" "$SCAN" carve "$img" "$off" "$len" "$v/vdev" \
    || { fatal "$lbl: pool $i: cannot carve the vdev (TMPDIR space?)"; return; }
  zdb -e -p "$v" -hh "$guid" > "$h" 2>&1; n=$?
  rm -f "$v/vdev"; rmdir "$v"
  [ $n = 0 ] || { fatal "$lbl: pool $i ($7): zdb -e -hh failed (rc $n): $(head -c 200 "$h")"; return; }
  $GREP -q '^History:' "$h" || { fatal "$lbl: pool $i ($7): zdb printed no history"; return; }
  while read -r n; do finding "$lbl" "pool $i ($7) history: a record made on host '$n' (want $NEUTRAL_HOST)"; done \
    < <($GREP -oE "^ +history hostname: '[^']*'" "$h" | sed -E "s/.*: '(.*)'/\1/" | sort -u | $GREP -vxF "$NEUTRAL_HOST")
  while read -r n; do finding "$lbl" "pool $i ($7) history: create record uts nodename '$n' (want $NEUTRAL_HOST)"; done \
    < <($GREP -oE "uts [^ ']+ " "$h" | awk '{print $2}' | sort -u | $GREP -vxF "$NEUTRAL_HOST")
  $GREP -qE "uts [^ ']+ " "$h" || fatal "$lbl: pool $i ($7): no create record (uts) in the history: not CLEAN on what was not read"
}

# the pool tree scan (see the header): every dataset of the pool <guid> in a raw image, through a read-only import.
pool_tree() { # pool_tree <img> <label> <idx> <offset> <guid> <name>
  local img=$1 lbl=$2 i=$3 off=$4 guid=$5 name=$6 n t d tp k=0 ds ty cm mp m offs="" z
  if [ -n "${GATE_NO_POOLTREE:-}" ]; then echo "WARN $lbl: pool $i ($name) datasets NOT read (GATE_NO_POOLTREE set)"; return; fi
  have lofiadm && have zpool && have zfs && have zdb && [ "$(id -u)" = 0 ] \
    || { fatal "$lbl: pool $i ($name): reading its datasets needs root with lofiadm, zpool, zfs and zdb (GATE_NO_POOLTREE=1 to skip with a WARN)"; return; }
  n=$(lofiadm -r -l -a "$(cd "$(dirname "$img")" && pwd)/${img##*/}" 2>&1) || { fatal "$lbl: pool $i: lofiadm -r -l -a: $n"; return; }
  # A GPT image's pool is in a slice (s1); a bare vdev is the whole device (p0). Link only those nodes.
  t=${n##*/}; t=${t%p0}; d=$TMPD/pdev$i; tp=solnixgate$$p$i; mkdir -p "$d" "$TMPD/palt$i"
  if [ "$off" = 0 ]; then ln -s "/dev/dsk/${t}p0" "$d/"; else for m in /dev/dsk/"$t"s*; do ln -s "$m" "$d/"; done; fi
  if ! timeout 120 zpool import -d "$d" -o readonly=on -R "$TMPD/palt$i" -N -t "$guid" "$tp" > "$TMPD/pimp$i" 2>&1; then
    fatal "$lbl: pool $i ($name): read-only import failed: $(head -c 200 "$TMPD/pimp$i")"; lofiadm -d "$n"; return
  fi
  [ -z "$(zfs list -H -o name -t snapshot -r "$tp" 2>/dev/null)" ] || fatal "$lbl: pool $i ($name): it has snapshots, which are not read"
  while read -r ds ty cm mp; do
    k=$((k + 1)); m=$TMPD/pfs$i.$k; ds=${ds#"$tp"}; ds=$name$ds
    if [ "$ty" = volume ]; then scan_bytes "/dev/zvol/dsk/$tp${ds#"$name"}" "$lbl!zfs:$ds"; continue; fi
    if [ "$mp" = legacy ]; then
      mkdir -p "$m" && mount -F zfs -o ro "$tp${ds#"$name"}" "$m" 2>"$m.err" \
        || { fatal "$lbl: pool $i: cannot mount $ds: $(head -c 200 "$m.err")"; continue; }
    elif [ "$cm" = off ] || [ "$mp" = none ]; then
      offs="$offs $ds"; continue   # never mounted by the image: checked for files after the export (zdb -e)
    else
      zfs mount -O "$tp${ds#"$name"}" 2>"$m.err" || { fatal "$lbl: pool $i: cannot mount $ds: $(head -c 200 "$m.err")"; continue; }
      m=$mp
    fi
    scan_tree "$m" "$lbl!zfs:$ds:" 1
    if [ "$mp" = legacy ]; then umount "$m"; else zfs unmount "$tp${ds#"$name"}"; fi \
      || fatal "$lbl: pool $i: cannot unmount $ds (pool $tp stays imported)"
  done < <(zfs list -H -o name,type,canmount,mountpoint -t filesystem,volume -r "$tp" 2>/dev/null)
  [ $k -gt 0 ] || fatal "$lbl: pool $i ($name): no dataset listed: not CLEAN on what was not read"
  zpool export "$tp" 2>"$TMPD/pex$i" || fatal "$lbl: pool $i: zpool export $tp: $(head -c 200 "$TMPD/pex$i")"
  # A dataset the image never mounts must hold nothing: no ZFS plain file object (a file, symlink or device node) and
  # every ZFS directory object (its root, and the shares directory every ZPL dataset has) with 0 entries. zdb opens the
  # exported pool from the same nodes, read-only, and prints object types and counts, never names or data.
  for ds in $offs; do
    # zdb names a pool's root dataset "<pool>/": "<pool>" alone would dump the pool's metaslabs, not the dataset
    case "$ds" in */*) z=$ds ;; *) z=$ds/ ;; esac
    zdb -e -p "$d" -dddd "$z" > "$TMPD/pz$i" 2>&1 || { fatal "$lbl: pool $i: zdb -e -dddd $ds failed: $(head -c 200 "$TMPD/pz$i")"; continue; }
    z=$(awk '/^ +Object +lvl/ { dir = 0; getline; dir = / ZFS directory$/; dirs += dir; if (/ ZFS plain file$/) bad++; next }
             dir && /microzap: .* entries$/ { if ($(NF - 1) + 0 != 0) bad++ }
             dir && /Fat ZAP/ { bad++ }
             END { print (dirs > 0 && bad == 0) ? "empty" : "not" }' "$TMPD/pz$i")
    [ "$z" = empty ] || fatal "$lbl: pool $i: $ds (canmount=off or no mountpoint) holds files the image never mounts: not read"
  done
  lofiadm -d "$n" || fatal "$lbl: pool $i: lofiadm -d $n failed"
}

process() { # process <file|dir>
  local img=$1 base=${1##*/}
  rej=0 err=0
  if [ -d "$img" ]; then scan_tree "$img" "$base:" 0
  elif [ -r "$img" ]; then scan_file "$img" "$base" 0   # a raw disk image is no container: byte scan
  else fatal "cannot read $img"; fi
  [ -f "$img" ] && pool_scan "$img" "$base"
  [ $rej = 0 ] && [ $err = 0 ] && echo "CLEAN $base"
  [ $err = 1 ] && [ $rej = 0 ] && echo "ERROR $base: not fully scanned (see stderr); not CLEAN"
  any_rej=$((any_rej | rej)); any_err=$((any_err | err))
}

[ $# -ge 1 ] || { echo "usage: $SELF <image|root-dir> [...]" >&2; exit 2; }
TMPD=$(mktemp -d) || exit 2
trap 'rm -rf "$TMPD"' EXIT
for a in "$@"; do process "$a"; done
[ $any_rej = 1 ] && exit 1
[ $any_err = 1 ] && exit 2
exit 0
