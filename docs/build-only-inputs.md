# Build-only inputs and the publish rules

What a builder and infra require of an input that a build reads and no client runs (a patched source tree, a
compiler bundle, a build tool).  Line numbers are at solnix 3f9d31bd; infra's are of
`infra/k8s/authority-build.py` and `infra/k8s/eval-anchored.sql` as read on 2026-12-30.

## What the code requires today

There are two ways an out reaches cache.solnix.io, and they ask different things of its build inputs.

**The row path** (a reviewed recipes.tsv row names the out).  infra's `authority-build.py` main() (lines 246 to
297) anchors the out to its row, then walks the RUNTIME closure from the staged narinfo's references: every
reference must already be published (lines 277 to 297).  It never looks at the derivation's inputs.  Our side
agrees: `scripts/pre-submit-check.sh --leaf` runs step 8 (lines 121 to 130, references served or earlier in the
batch) and skips step 8b.

**The eval path** (no row; the out is anchored to infra's own evaluation of `packages.<system>.<attr>`).
`authority-build.py` eval_anchor() lines 172 to 196: every DIRECT non-fixed-output input of the leaf's
derivation, and only the outputs the leaf takes from it (`root_outs`), must be published (narinfo 200), or be in
`batch_outs`, or be the leaf.  `batch_outs` (eval-anchored.sql lines 448 to 453) is the leaf of every other
eval submission by the same builder at the same commit that has reached `finalizing` or later.  A batch member
is a submission of its own: it needs an attr, a queued job with its pname and version, and it faces the content
gate.  There is no "rebuilt here" case.  Fixed-output inputs are skipped (lines 186 to 187).

Our side of the eval path is stricter than infra's in two ways:

- `gate-checks.py inputs` (build_inputs(), lines 2616 to 2642) walks the whole derivation closure, stopping only
  at a non-fixed input whose needed outputs are served (line 2641).  It walks through an unserved input and
  through every fixed-output input, so it lists inputs infra never asks about (chromium's `dawn-go-module` is an
  input of a vendor fixed-output derivation, and `typescript-7.0.2-tsc` an input of `tsgo`).
- `solnix-builder.sh` eready() lines 915 to 922 accepts only "served": it has no batch.  An unserved input
  that a served row names is first-published the row way (lines 919 to 920); any other makes the job wait
  (line 922).  `pre-submit-check.sh` step 8b (lines 131 to 138) does accept an input earlier in the same
  invocation.

The builder's row path has a rule of its own: cand() lines 477 to 498 declines a first publish whose dry run
would build a non-fixed input here that no served row names (line 498).  That is the builder's promise to build
from served inputs alone; infra does not ask for it.

So an input may be published, or (to infra) be another eval submission of the same builder at the same commit.
It may never be "built here and not published", unless it is fixed-output.  An input with no flake attr can do
neither: it has no row and can be no eval submission.

## What NixOS does

Measured on 2026-12-30 against cache.nixos.org, for nixpkgs at the revision our flake pins (7f81d69c):

- Hydra publishes every output of every job and of their build closures.  `applyPatches` outputs, the patched
  source trees that are the `src` of a package, are served (gobusybox, goconvey, prowlarr: 200), although
  `applyPatches` sets `allowSubstitutes = false` and runs no fixup phase, so nothing rewrites their shebangs
  (pkgs/build-support/trivial-builders/default.nix lines 1052 to 1062).  A patched tree of our own making, which
  Hydra never built, is not there (404, the control).
- gobusybox's served `source-patched` fails our gate: four B9 findings, `#!/bin/bash` in its build scripts.
  cache.nixos.org applies no content check to any output.
- The tree out-of-tree kernel modules compile against is not the kernel source.  It is the kernel's `dev`
  output, pruned in the kernel's own build to headers, Makefiles, and scripts
  (pkgs/os-specific/linux/kernel/build.nix lines 383 to 432), and it is served.
- A compiler wrapper (`gcc-wrapper-15.3.0`) is served.  A package that needs a compiler and make puts each on
  PATH through `nativeBuildInputs`; nixpkgs builds no merged profile of them for one package.

NixOS can serve a source tree with `#!/bin/bash` in it because its build sandbox has no /bin/bash: a build that
ran such a script would fail.  illumos has no such sandbox.

## Which checks a build-only output should face

Our content checks do three jobs, and a build-only output is excused from none of them outright:

- **Identity** (S3, S4, B8's run directories, B18): a host name, a build account's home, a key.  These guard
  what is PUBLISHED, whoever reads it.  They apply to every output.
- **Closure shape** (B12, B20, B21): a file that names a gate proto or a compiler makes Nix ship 440 to 660 MB
  of sysroot to whoever installs the out.  A served out can be installed by anyone, so these apply to every
  output too.  TOOLCHAIN_FILES lists the outs whose purpose is to name a compiler.
- **Host tool paths** (B9, B13, B15, S1, S2): on a client they keep a program from running a tool the client
  does not have.  On a builder they stand in for the sandbox: a consumer's build that runs a script from an
  input tree whose `#!` names /usr/bin/perl runs the build host's perl, and neither the drv gate nor
  path-gate.sh sees it, since both read PATH.  So these matter for a build-only output exactly where a
  consumer executes or sources the file, and not where it only reads it (a header, a .c file).

A NAR does not say which of its files a consumer will run.  A class of "build-only tree" with fewer checks
would have to guess, and what it waves through is the one hazard NixOS closes with its sandbox and we do not.
We therefore add no such class.  The three cases are handled without one, each the way NixOS handles it:
publish only the part of a tree that consumers read, do not build an output nobody needs, and give every
remaining input a name.

## The four cases at 3f9d31bd, and what was done

**A patched source tree (`illumos-src-patched`, attr kernelNdSrcPatched).**  It was the whole illumos-gate tree,
846 MB, and failed the gate 334 times (7 B13, 327 B9), every one outside the kernel's own source: the test
suites, smatch, the commands' scripts.  Its consumers (dgputemp, touchpad, tphkey, ucsi, tbt-nhi, nouveau, and
the NVIDIA modules) read usr/src/uts and nothing else, and uts itself includes one file outside uts
(usr/src/common/pci/pci_strings.h).  The derivation now patches the whole tree and keeps usr/src/uts and
usr/src/common.  Gate code is not touched.  What it gives up: a consumer that wants another part of the patched
tree must add that part here.

**A build bundle (`solnix-kmod-dev`, `solnix-kmod-dev-drm`).**  A buildEnv that linked gcc-wrapper-15.3.0,
binutils, and GNU make into one bin/ for the NVIDIA module builds.  It failed B20 (its bin/cc is a symlink to a
compiler wrapper), and no attr named it.  The five outs it linked are all served.  The builds now put those
outs' bin directories on PATH themselves, and the bundle is gone.  No TOOLCHAIN_FILES row, no attr.  A bundle
that users install, as solnix-dev is, keeps its rows.

**Chromium's tools.**  esbuild 0.28.2 and tsgo are direct inputs of the browser and pass the gate; they only
lacked a name.  They are now attrs (`esbuild_0_28`, `tsgo`), with the two trees behind them (`tsgoSrc`,
`dawnGoModule`).  tsgoSrc's one FAIL, x/sys's vendored mkerrors.sh, is upstream text and has an exact
UPSTREAM_TEXT entry.  infra's rule never asks for the two trees (one is an input of tsgo, the other of a
fixed-output vendor directory); our builder's whole-closure walk does, until tsgo and the vendor directory
are served.

**A false positive (emacs's ZIRANMA.elc).**  An exact allowance, S4_UPSTREAM: that file, three keys, the shape
of the cell they close.

## Left open

- `gate-checks.py inputs` walks through fixed-output inputs and lists their non-fixed inputs (dawn-go-module
  for chromium).  infra asks only for the direct inputs.  Stopping our walk at a fixed-output input would match
  infra and NixOS (a fixed output is checked by its hash, whatever built it); it is a change to the deps-first
  rule and was not made here.
- `solnix-builder.sh` has no batch: an input must be served before the dependent's tick, where infra would
  take both in one batch.
- `modules/config/community/builder.nix` kernelBatch makes every builder skip illumos-src-patched, the NVIDIA
  modules, dgputemp, touchpad-driver, and tphkey-driver by default.  Its stated reasons (the tree and the
  bundle can never be served) no longer hold after this change; the list is the kernel batch owner's to change.
