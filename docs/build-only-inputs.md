# Build-only inputs and the publish rules

What a builder and infra require of an input that a build reads and no client runs (a patched source tree, a
compiler bundle, a build tool).  Line numbers are at solnix 3f9d31bd; infra's are of
`infra/k8s/authority-build.py` and `infra/k8s/eval-anchored.sql` as read on 2026-12-30.

## What the code requires today

There are two ways an out reaches cache.solnix.io, and they ask different things of its build inputs.

**The row path** (a reviewed recipes.tsv row names the out).  infra's `authority-build.py` main() (lines 246 to
297) anchors the out to its row, then walks the RUNTIME closure from the staged narinfo's references: every
reference must already be published (lines 276 to 297).  It never looks at the derivation's inputs.  Our side
agrees: `scripts/pre-submit-check.sh --leaf` runs step 8 (lines 121 to 130, references served or earlier in the
batch) and skips step 8b.

**The eval path** (no row; the out is anchored to infra's own evaluation of `packages.<system>.<attr>`).
`authority-build.py` eval_anchor() lines 172 to 196: every DIRECT non-fixed-output input of the leaf's
derivation, and only the outputs the leaf takes from it (`root_outs`), must be published (narinfo 200), or be in
`batch_outs`, or be the leaf.  `batch_outs` (eval-anchored.sql lines 448 to 453) is the leaf of every other
eval submission by the same builder at the same commit that has reached `finalizing` or later.  A batch member
is a submission of its own: it needs an attr, a queued job with its pname and version, and it faces the content
gate.  There is no "rebuilt here" case.  Fixed-output inputs are skipped (line 187).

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
