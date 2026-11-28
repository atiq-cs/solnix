# Reproducibility exceptions by category, each with a membership test

solnix.io publishes an out when `nix-store --realise --check` on the builder says SAME: the drv's builder ran twice
and wrote the same bytes.  A few outs can't pass that test for a reason we understand and have shown harmless.  Until
2026-11 each of those got a per-package row in infra's registry.repro_exceptions (nodejs, six Haskell libraries,
webkitgtk's -debug), and the maintainer approved each one by name.

This document replaces approval by name with approval by category.  The maintainer approves a category and its
validator once.  A package doesn't simply claim a category: `scripts/repro-category-check.py` must re-derive, from the
two builds' bytes, that every difference between them is one the category allows, and the publisher re-runs it on the
banked evidence before it accepts the row.  The taxonomy comes from the hard1 lane (POLICY.md §3 and §4, werk
/scratch/solnix-hard1).

The maintainer decided the categories on 2026-11-26:

| category | state |
|---|---|
| (a) self-path hashing, the GHC rules only | approved |
| (b) toolchain nondeterminism in debug-only outputs, scope as written below | approved |
| (e5) resource-limited checks | deferred: the validator stays, no standing approval |
| (c) runtime randomness, (e3) concurrency timing | no route, not even a temporary one: fix at the source |
| (d) secrets, (f) builder-kernel leakage | never excepted; detectors only |

The nodejs and nodejs-debug rows are retired (see the last section), and (f) needs a voter on a different kernel
(see Independence).

## The rule every category shares

A validator takes two builds of one drv output, A and B:

- A is the builder's out at its real store path.
- B is the second copy.  For (a) and (b) that's the `--check` copy (`<out>.check`, which Nix keeps under `-K` or
  `--option run-diff-hook true`), or for (a) a build at another real path (`--path-b`).  For (e5), were it
  approved, it's a second builder's real-path copy.

It PASSes only if every differing file, and every byte inside it, matches a rule of the category, and the report names
that rule (`EXPLAINED <rule> <file>: ...`).  Anything else is `UNEXPLAINED` and FAILs the run, including a file that
exists on one side only, a changed mode or symlink, or a file type the category has no rule for.  A passing diff
is necessary but not sufficient: every category also needs **two votes**, real-path builds of A from two different
builder ids whose NarHash is A's (`--vote ID,KERNEL,NARHASH`).  The diff explains why `--check` can't say SAME, and the
votes show the published bytes were built twice.

```sh
repro-category-check.py --category a|b|e5 [--vote ID,KERNEL,NARHASH]... [options] <outA> <outB>
repro-category-check.py detect [--vote ...] <outA> <outB>     # the (d)/(f) detectors: any difference FAILs
repro-category-check.py selftest                              # synthetic POS/NEG for every rule
repro-category-check.py selftest-real <cases.tsv>             # the real evidence pairs on a builder
```

The last line of a report reads `PASS|FAIL category=<c> failures=<n> validator=<v> report=<r>`.  `<v>` is the first 16
hex digits of the script's own sha256, and `<r>` is the sha256 of every report line above it.  An evidence row records
both, so a publisher who re-runs the same validator on the same evidence must get the same `<r>`.

Every rule in this document came from a measured case.  A rule nobody has needed is absent: the validator fails it
until a real case and a review add it.

## Approved categories

The approval names the rules below and the validator version that implements them, d25f3b309099b285 (main
5d3d8146).

### (a) self-path hashing

**Approved** by the maintainer on 2026-11-26, with the GHC rules only.

**What it is.**  The builders run Nix 2.24 without a sandbox, so `--check` of a valid out builds at a scratch path
(makeFallbackPath: `makeStorePath("rewrite:<drv>:<out>", sha256 of zeros, name)`) and then rewrites that path's hash
part to the real one.  A digest computed over a string that contains `$out` can't be rewritten, so the check copy
differs exactly where such a digest sits.  The out itself is deterministic, since two builds at the real path agree.

**Method.**  The two votes are real-path builds by different builders.  The diff comes from a `--check` copy (or a
build at a second real path, rewritten with `--path-b` the way Nix's RewritingSink does it).

**Validator rules (GHC, the only case we have today).**
- `a-ghc-hi`: a `.hi`/`.dyn_hi`.  The validator reads both sides with the ghc that wrote them (`--ghc`, using `ghc
  --show-iface`) and requires:
  1. The two interface texts are equal once every 32-hex fingerprint is masked.
  2. The bytes are equal except at the fingerprints' own encodings (two ULEB128 Word64 halves, as
     GHC.Utils.Binary writes a Fingerprint) and at the 4-byte big-endian Bin pointers, whose values must map through
     the A-to-B offset shift those encodings cause.  A shifted pointer is accepted only when its new value is the old
     target's new position.
  3. The fingerprint renaming is one bijection across all files of the out.
  4. src_hash may differ only in a module whose interface names `$out` (a Cabal Paths_ module), and flag, opt, hpc
     and plugin hashes never differ.
  5. Every other changed module records a changed hash of such a module (the closure is computed, so an importer
     of an importer is accepted, and nothing else is).
- `a-ghc-conf-abi`: a `package.conf.d/*.conf`.  Only its `abi:` line differs, and on each side that value is
  recomputed as `ghc --abi-hash` computes it: md5 of hiVersion (a Binary Integer) followed by each exposed module's ABI
  hash, read from that side's own interfaces.  Re-exported modules are skipped.
- `a-ghc-package-cache`: `package.cache` equals the other side once the conf abi strings proven above are substituted.

**Not implemented: an ELF build-id over `$out`.**  The ungoogled-chromium case (lld's build-id hashed a RUNPATH naming
`$out`) was retired at the package level (`selfRunpath = false`), and solnix's own build-id note
(pkgs/illumos/split-debug.sh) is `sha1(buildKey:path-in-out)`, which doesn't depend on `$out`.  So no current out has
this difference, and an ELF diff in (a) is `UNEXPLAINED`.  If a case appears, the rule to add is: the differing bytes
are exactly the NT_GNU_BUILD_ID descriptor, and recomputing it the way the linker does over the B file with its
scratch hash part rewritten back gives B's id.  It gets added together with that case and its NEG.

**Retired by.**  A real-path check on the builders (delete the out, or check in a second store, and compare NarHashes).
When that ships, (a) has no members left and is retired (see "Retiring a category").

### (b) toolchain nondeterminism in debug-only outputs

**Approved** by the maintainer on 2026-11-26, with the scope as written here.

**What it is.**  The compiler's own state leaks into DWARF while the code stays identical.  webkitgtk 2.54.3's -debug is
the one case: gcc's precompiled header is a dump of its GC heap, so the .gch differs between runs, and a TU compiled
against it gets different `.debug_loclists` (w12i).  The executable out is `--check` SAME.

**Method.**  Two votes on the -debug output.  Every sibling output of the drv must be shown identical too.

**Validator rules.**
- Scope (checked on A, before any diff): the output's name ends in `-debug`.  It holds only
  `lib/debug/.build-id/xx/<38 hex>.debug` files and `.executable` symlinks, as split-debug.sh writes them, and every
  `.debug` file is an ELF whose allocated sections are all SHT_NOBITS (no code or data bytes).  Every other output
  of the drv is given with `--sibling NAME=H1,H2`, the two builds' NarHashes, which must be equal (with `--drv`, a
  missing sibling FAILs).  Note that Nix's `--check` stops at the first output that differs, in reference order, and
  a -debug output references its out, so the out is compared first.  The sibling hashes still come from real builds,
  not from the check's silence.
- `b-debug-sections`, inside each differing file: the ELF header is equal except `e_shoff`, the program headers are
  equal, and each section header is equal except `sh_offset` (and `sh_size` for `.debug_*`).  Section bytes may
  differ only in sections named `.debug_*`, and bytes outside every section must be equal or zero padding.  So a
  changed `.symtab`, `.strtab`, `.note.*` or any allocated section FAILs.

**Why the symbol table is not debug-only: the crabtime case.**  cosmic-initial-setup's Rust proc-macro crabtime 1.1.4
wrote the wall-clock start time, a duration and a pid-keyed directory into every expansion's doc comment (leak1,
2026-11-25).  That changed 8 codegen units' module hashes, so rustc's `.llvm.<n>` suffixes on promoted locals changed:
2080 symbols in one ELF, with the code bytes the same.  It was fixed at the source (main 872bba64), not excepted.  A
validator that accepted symbol-table-only differences would have taken it, and a symbol-table difference can hide a
code change: the names are how a debugger and the dynamic linker find code.  The real-case run (`selftest-real`)
uses the real pre-fix pair twice as a NEG for (b): as it stands (outside the debug scope, so it FAILs), and with both ELFs reduced to
separate-debug files by `gobjcopy --only-keep-debug` and the siblings claimed SAME.  In the second form only
`.symtab .strtab` and the header offsets differ, and it still FAILs.

**Retired by.**  Per package: a deterministic PCH (a gcc fix), building without PCH
(`-DCMAKE_DISABLE_PRECOMPILE_HEADERS=ON`), or `-fno-var-tracking`.  The category stays, since any compiler can grow a new
case.

## Deferred

### (e5) resource-limited checks

**Deferred** by the maintainer on 2026-11-26, until a package needs it.  No out needs it today.  The validator's (e5)
rule and its selftest stay, so a future approval has its test ready, but there is no standing approval: the
publisher rejects an (e5) row.  An out whose check can't finish waits for a builder big enough to run `--check`, or
for the maintainer to approve (e5) when that out comes up.

**What it is.**  The out's `--check` can't finish on the builder (out of disk or memory).  Nothing is known to be
nondeterministic.

**Method and validator.**  B is a second builder's real-path copy, and its NarHash must equal A's.  `--log` is the log
of the check that couldn't finish: it must show a resource failure (ENOSPC, "No space left on device", "Cannot
allocate memory", "virtual memory exhausted", std::bad_alloc, an OOM kill), and it must not contain Nix's "may not
be deterministic" (a check that ran to the end and found a difference is not (e5)).  Two votes, as everywhere.

**This is a vote, not a diff.**  It shows that two builders agree.  It can't show why the check failed, and it can't
rule out a (c) or (f) difference that both builders share (two builders on one kernel, see Independence).  That
makes it the weakest category.  If it's approved later, its rows should carry an expiry (90 days was proposed) and
move to a plain `--check` on a big enough builder.

## What never gets a standing exception

### (c) runtime randomness and (e3) concurrency timing

A tool makes a choice that depends on something random per process (hash-table order, pointer-keyed sorting, readdir
order, the clock, the pid, thread timing) and the choice shows in its output.  Examples, all fixed at the source:
crabtime's timestamps in cosmic-initial-setup (above), xmltree's HashMap in COSMIC metainfo, Perl hash order in
libhubbub, LuaJIT string ids in neovim, illumos ld's pointer-keyed relocation sort.  The fix is to sort on a stable key
or pin the seed, and then `--check` SAME.

There's no standing exception, for two reasons.  The rate matters: a (c) bug passes one `--check` by luck, so SAME
once proves less here than it does for (a).  And the difference can land anywhere, including in symbols and code
layout (crabtime), where a waiver would also hide a real change.

**No temporary form either.**  The maintainer decided on 2026-11-26 that (c) gets no route at all: an out with a
known (c) mechanism waits for its fix at the source, and publishes when `--check` says SAME.  A time-limited row
("c-temp", proposed with a 14-day deadline and k = 3 agreeing builds) was rejected.  The wait is short in practice:
cosmic-initial-setup waited about 2 hours for its crabtime fix.  `repro-category-check.py` has no (c) rule, so a
(c) pair FAILs every category.

### (d) secrets or randomness baked into an output

Never allowed: a secret in a public output is public, and a per-build secret makes the output unverifiable.  The
detector (`detect`, and the same check inside every category's report) flags an unexplained difference that is a run of
16 or more high-entropy bytes of equal length on both sides, which is what a key, seed or UUID looks like.  It's a
detector, not a proof: the publisher treats a flagged row as rejected until someone shows the bytes are something else.

### (f) builder-kernel leakage

A configure step asks the running system a question whose answer belongs to the target and bakes it in.  perl
5.42.2's Configure ran a program that printed SIGRTMAX, which illumos computes with `sysconf()`, so the served perl
x0ff7s4j carries the stock kernel's 73 while the headers and our lx kernel say 74 (hard1 HOLD).  The fix is always the
recipe (take the value from the store headers).  The detectors:
- Votes from different kernels (see Independence).  A same-kernel pair of votes can't see this class.
- A KSCAN-style scan (hard1 KSCAN.md): an unexplained difference in a build-configuration record (`config.h`,
  `Config*.pl`, `_sysconfigdata*.py`, `rbconfig.rb`, `*.pc`, `*-config`, `Makefile*`, `*.cmake`, `config.log`) is
  flagged, and so is an output that names a voting builder's id.  Every category's report carries these flags.

The real perl pair is in the real-case run and FAILs (a), (b), (e5) and `detect`.

## Independence

- Two votes must come from different builder ids, or the validator FAILs.
- Each vote records the builder's kernel (`uname -v`), CPU count and RAM.  Votes from one kernel are independent for
  (a) and (b).  They are not independent for (f), because both builders answer a kernel probe the same way, and the
  report says so (`NOTE votes share one kernel`).
- Two builders run **different kernels** when their `uname -v` strings differ.  solnix's string is `solnix-` and
  the first 12 hex digits of the illumos-gate rev (pkgs/illumos/kernel-nd.nix), and an OpenIndiana kernel prints
  `illumos-<hash>` (the OI build host's is `illumos-960edb1c89`).  So a different string means a kernel built from
  different source, whose sysconf and signal answers can differ.  A different builder id, CPU count or RAM on the
  same `uname -v` is not a different kernel.  Note that the string names the gate rev, not solnix's patch set: a
  4a5822399e kernel built without the lx patches (0015 to 0017) also prints `solnix-4a5822399e3f`, though it
  answers SIGRTMAX 73 (the lx patches raise it to 74, hard1 HOLD).  The rule never counts one kernel as two, but it
  can't count that one as different either, so the (f) voter needs a kernel whose `uname -v` differs.  Recording the
  kernel's build identity (the gate rev plus its patch set) would close that gap; it is a design item for the next
  kernel wave.
- The maintainer decided on 2026-11-26 to keep one builder on a different kernel as the (f) voter.  A vote from it
  is required for an out whose recipe runs configure probes of the running system (perl's Configure, autoconf
  `AC_RUN_IFELSE`, anything that compiles and runs a program to learn a value).  Its NarHash must equal the other
  votes'.  A mismatch holds the out, as a suspected (f) case, until the recipe is fixed.
  scripts/fvote-setup.sh sets that voter up on a stock OpenIndiana host, and scripts/fvote.sh casts its votes.
- Today dixi-x1 and dixi-x2 run one BE (kernel solnix-4a5822399e3f) and differ only in CPU count and RAM (KSCAN).
  They can stand as the two votes for (a) and (b), but between them they can't detect (f): both would vote for a
  perl that no stock-kernel builder reproduces.

## Evidence format (one row per pname, version, system and output)

| field | content |
|---|---|
| category | a or b (the approved ones) |
| votes | two or more of (builder id, `uname -v`, CPU count, RAM, NarHash, build time); for an out whose recipe runs configure probes, one of them from a different `uname -v` |
| pair | where A and B are banked (an export stream with its sha256), so the publisher can re-run the validator |
| validator | the version (`validator=`), the exact command line, the report hash (`report=`), and the report |
| siblings | (b) every other output's NarHash from both builds |
| expiry | (a) when real-path checks ship; (b) when the package's cause is fixed |

## Approving and retiring a category

A category is approved by the maintainer.  The approval names its rules and the validator version that implements
them, and it needs a synthetic POS and NEG in `selftest` and a real case that passes and a real NEG that fails in
the real-case run.  Adding a rule (the ELF
build-id rule, say) is a validator change and needs the same review plus its own POS and NEG.  A changed validator
version doesn't invalidate earlier rows, but their re-proof uses the new one.

A category is retired when its cause is fixed for the class ((a) when the builders' check runs at the real path), or
when the maintainer withdraws it.  Its rows are then marked for re-proof: each out must pass plain `--check`, or show
it belongs to another approved category, by a date.  A row whose validator FAILs on re-proof is withdrawn.

## The 8 approvals made by name, re-checked and migrated

Measured on dixi-x2 on 2026-11-26 (`selftest-real`, 17 cases, validator d25f3b309099b285; the case table and the
reports are in werk /scratch/solnix-cat1/evidence, real.tsv and real.out).  The seven rows that PASS move to their
category, and the maintainer retired the nodejs rows on 2026-11-26.

| out | category | result |
|---|---|---|
| regex-base 0.94.0.3, fgl 5.8.3.0, transformers-compat 0.7.2, regex-tdfa 1.3.2.5, ShellCheck 0.11.0 | (a) | PASS: only the Paths_ module and its importers' fingerprints differ |
| happy-lib 2.1.7 | (a) | PASS: as above, plus 3 conf `abi:` values recomputed and package.cache |
| webkitgtk 2.54.3 -debug | (b) | PASS: one .debug file, only .debug_info .debug_loclists .debug_line |
| nodejs 24.18.0 (+ -debug) | retired | its (a) case, the V8 snapshot checksum over `$out`, was fixed at the source (lazy `process.config`, main 88d6dd7c), and the current nodejs is `--check` SAME on dixi-x1 and x2.  It needs no exception. |
