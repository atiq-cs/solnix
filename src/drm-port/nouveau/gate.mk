# SPDX-License-Identifier: MIT
# gate.mk -- solnix N1 compile gate for the vendored Linux nouveau (src/drm-port/nouveau/linux).
#
#   gmake -f gate.mk OBSD=<OpenBSD drm tree at 37a498de> GATE=<gate proto> UTSSRC=<illumos usr/src/uts> [J=16]
#        [XF=<extra cc flags>]
#
# Steps, each a target:
#   tree     copy linux/ and the OpenBSD drm tree to $(W); apply i915's two OpenBSD patches (the module the
#            drm core ships in), port/nouveau-glue.patch (the OS glue OpenBSD rewrites in every Linux
#            driver it ports), port/nv50-instobj-kmap-unlock.patch (a lock fix for upstream) and
#            port/transform.sed to nouveau.  linux/ itself is never edited.
#   objs     compile every object of nouveau's Kbuild lists (X86 + ACPI + backlight; see port/objs.txt) and
#            the drm core (files.drm drm + ttm + drm_sched, + drm_drv.c and drm_gpuvm.c) with the i915 flags.
#            Writes $(W)/report/{ok,fail}.txt and one log per object.  Never fails: the counts are the result.
#   link     ld -r the objects that compiled with the compat layer into $(W)/nouveau.o, then list every
#            undefined symbol neither the objects, the compat layer, unix, genunix nor the misc modules
#            nouveau may depend on define: $(W)/report/unresolved.txt.
#   negctl   the negative control: one object calling a function nothing defines must show up as
#            unresolved, and one object with a broken include must fail to compile.  Fails if either
#            check does not catch its fault.
#   gate     (default) tree + objs + link + negctl, then a one-line summary.  It exits 0 when the gate RAN
#            and the negative control caught its faults; the counts say how far N1 is.  W is scratch: start
#            over by removing it.  `gmake -f gate.mk
#            strict` additionally fails unless every object compiles and nothing is unresolved (N1's end).
#
# Runs on an illumos build host (gcc 14 + binutils + gmake from pkgs.solnix.solnix-dev, GNU sed and patch).

OBSD   ?= $(error set OBSD to the OpenBSD sys/dev/pci/drm tree at 37a498de)
GATE   ?= $(error set GATE to the illumos gate proto (its usr/include and kernel/))
UTSSRC ?= $(error set UTSSRC to an illumos usr/src/uts (kernelNdSrcPatched's), for src/drm-port/dgpu-pr3)
W      ?= $(CURDIR)/gate-work
J      ?= 16
XF     ?=
CC     ?= gcc
NM     ?= gnm
LD     ?= /usr/bin/ld
SED    ?= sed
PATCH  ?= patch

HERE   := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
PORT   := $(abspath $(HERE)/..)
COMPAT := $(PORT)/obsd-compat
NV     := $(W)/nouveau/drivers/gpu/drm/nouveau
OB     := $(W)/obsd
INC    := $(GATE)/usr/include
R      := $(W)/report

# The i915 kernel flags (pkgs/illumos/i915-driver.nix), plus nouveau's own Kbuild include dirs and its
# Kconfig debug levels (CONFIG_NOUVEAU_DEBUG 5 = info, the Linux default).
KF  = -m64 -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -D_KERNEL -ffreestanding -nostdinc -std=gnu11 -O2
KF += -fno-strict-aliasing -D__HAVE_ACPI -DNACPI=1 -include $(COMPAT)/obsd_prelude.h -I$(COMPAT) $(XF)
NF  = $(KF) -include $(HERE)/port/nouveau_prelude.h -I$(NV)/include -I$(NV)/include/nvkm -I$(NV)/nvkm
NF += -I$(NV)/nvkm/subdev/gsp -I$(NV) -I$(W)/nouveau/include -I$(HERE)/port/include -I$(PORT)/dmabuf
NF += -I$(OB)/include -I$(OB)/include/uapi -I$(OB) -I$(INC)
NF += -DCONFIG_NOUVEAU_DEBUG=5 -DCONFIG_NOUVEAU_DEBUG_DEFAULT=3 -DCONFIG_DRM_NOUVEAU_BACKLIGHT=1
# nvkm's own i2c bit-banger (nvkm/subdev/i2c/bit.c): port/nv_linux.c's i2c_bit_add_bus runs on it.
NF += -DCONFIG_NOUVEAU_I2C_INTERNAL=1
# PS_EXITING: OpenBSD sys/proc.h's flag, which scheduler/sched_entity.c (not in i915's build) reads.
DF  = $(KF) -I$(OB)/include -I$(OB)/include/uapi -I$(OB) -I$(INC) -DPS_EXITING=0x00000008
# port/nv_busdma.h: ttm_pool.c's #ifdef bus_dmamem_alloc_range path, so GTT pages may lie above 4 GB.
DF += -include $(HERE)/port/nv_busdma.h

# A plain illumos kernel file (src/drm-port/dgpu-pr3): the kernel flags without the OpenBSD prelude.
PF  = -m64 -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -D_KERNEL -D_SYSCALL32 -D_ELF64 -ffreestanding -nostdinc
PF += -std=gnu11 -O2 -fno-strict-aliasing -fno-common -Wall -Werror -Wno-unknown-pragmas $(XF)
PF += -I$(INC) -idirafter $(UTSSRC)/intel -idirafter $(UTSSRC)/common

# Symbols the module may take from the kernel: unix, genunix, and the misc modules a GPU driver depends on
# (gfx_private for the console handover, as i915; acpica for _DSM/_PR3).
# DMABUF_MOD: a built misc/dmabuf (pkgs.solnix.dmabuf-module's kernel/misc/amd64/dmabuf), whose exports resolve
# the shared dma-buf table's calls; unset, they count as unresolved.
DMABUF_MOD ?=
KSYMS_FROM = $(GATE)/platform/i86pc/kernel/amd64/unix $(GATE)/kernel/amd64/genunix \
             $(GATE)/platform/i86pc/kernel/misc/amd64/gfx_private $(GATE)/kernel/misc/amd64/acpica $(DMABUF_MOD)

.PHONY: gate strict tree objs link negctl cc1
.DEFAULT_GOAL := gate

$(W)/.tree: $(HERE)/port/transform.sed $(HERE)/port/nouveau-glue.patch $(HERE)/port/nv50-instobj-kmap-unlock.patch \
            $(HERE)/port/obsd-nouveau-selfimport.patch \
            $(HERE)/port/ttm-tt-nocopyswap.patch $(HERE)/port/drm-gem-ttm-dumb-map.patch \
            $(PORT)/i915/obsd-minorindex.patch $(PORT)/i915/obsd-jiffies.patch \
            $(PORT)/dmabuf/obsd-primeimport.patch
	mkdir -p $(W)
	cp -R $(HERE)/linux $(W)/nouveau.new && chmod -R u+w $(W)/nouveau.new
	cd $(W)/nouveau.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(HERE)/port/nouveau-glue.patch
	cd $(W)/nouveau.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(HERE)/port/nv50-instobj-kmap-unlock.patch
	# same-device PRIME import (smithay's compositor re-imports its own GBM scanout buffer on card1).
	# -F3: nouveau-glue.patch (applied above) shifts driver_stub's line numbers, so the selfimport
	# hunk's @@ -1346 no longer lands with -F0; fuzz lets patch match it by context instead.
	cd $(W)/nouveau.new && $(PATCH) -p1 --no-backup-if-mismatch -F3 < $(HERE)/port/obsd-nouveau-selfimport.patch
	find $(W)/nouveau.new -name '*.[ch]' -exec $(SED) -i -f $(HERE)/port/transform.sed {} +
	cp -R $(OBSD) $(W)/obsd.new && chmod -R u+w $(W)/obsd.new
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-norcu.patch
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-errno.patch
	# The drm-core fixes i915-driver.nix applies after those two (lixi vmdumps 4 and 5: idr/xarray lock,
	# Linux refcount semantics, atomic_dec_and_lock).  obsd-rculookup.patch only edits i915 files.
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-idrlock.patch
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-refcount.patch
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-declock.patch
	# TTM's page limits fail the allocation instead of copying BOs into wired uao memory (nouveau only).
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(HERE)/port/ttm-tt-nocopyswap.patch
	# drm_gem_ttm_dumb_map_offset: OpenBSD left it a STUB; fill in the real dumb-map path (MAP_DUMB).
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(HERE)/port/drm-gem-ttm-dumb-map.patch
	# drmopen leaves drm_minor.index the xarray key, so the minors leave drm_minors_xa (as i915-driver.nix).
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-minorindex.patch
	# jiffies read from lbolt on each use (as i915-driver.nix).
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/i915/obsd-jiffies.patch
	# a foreign dma-buf (misc/dmabuf hands them to every registered driver) is EOPNOTSUPP, not the notyet panic
	cd $(W)/obsd.new && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(PORT)/dmabuf/obsd-primeimport.patch
	# obsd-compat/obsd_vm.c defines kmap_atomic_prot/kunmap_atomic; rename OpenBSD's, as i915-driver.nix does.
	$(SED) -i 's/^kmap_atomic_prot(struct vm_page \*pg, pgprot_t prot)$$/obsd_orig_kmap_atomic_prot(struct vm_page *pg, pgprot_t prot)/; s/^kunmap_atomic(void \*addr)$$/obsd_orig_kunmap_atomic(void *addr)/' $(W)/obsd.new/drm_linux.c
	test $$(grep -c '^obsd_orig_k' $(W)/obsd.new/drm_linux.c) -eq 2
	mv $(W)/nouveau.new $(W)/nouveau && mv $(W)/obsd.new $(W)/obsd
	touch $@
tree: $(W)/.tree

# drm core list: the same files.drm selection i915-driver.nix makes, minus inteldrm, plus drm_gpuvm.c
# (commented out in OpenBSD's files.drm; nouveau's VM_BIND needs it).
$(W)/drm-files.txt: $(W)/.tree
	awk '$$1=="file" && ($$3=="drm" || ($$3=="ttm" && NF==3) || $$3=="drm_sched") \
	    {sub("dev/pci/drm/","",$$2); print $$2}' $(OB)/files.drm > $@.new
	echo drm_drv.c >> $@.new
	echo drm_gpuvm.c >> $@.new
	mv $@.new $@

# Compile one list.  $(1) = list, $(2) = source dir, $(3) = flags, $(4) = object prefix.  Each object writes
# its log next to it and its rc into the .rc file; the loop runs J at a time.
define compile_list
	mkdir -p $(W)/obj $(R)
	cd $(2) && n=0; for f in $$(cat $(1)); do \
	  o=$(W)/obj/$(4)$$(echo $$f | tr / _ | sed 's/\.c$$//').o; \
	  ( $(CC) $(3) -c $$f -o $$o > $$o.log 2>&1; echo "$$? $$f" > $$o.rc ) & \
	  n=$$((n + 1)); [ $$((n % $(J))) -eq 0 ] && wait; \
	done; wait
endef

$(W)/.objs: $(W)/.tree $(W)/drm-files.txt $(HERE)/port/objs.txt $(HERE)/port/nouveau_prelude.h \
             $(HERE)/port/port-objs.txt $(HERE)/port/nv_busdma.h $(wildcard $(HERE)/port/*.c) \
             $(wildcard $(PORT)/dgpu-pr3/*)
	@test -d "$(UTSSRC)/common/sys" || { echo "UTSSRC=$(UTSSRC) has no common/sys (an illumos usr/src/uts)"; exit 1; }
	rm -f $(W)/obj/*.o $(W)/obj/*.rc
	$(call compile_list,$(HERE)/port/objs.txt,$(NV),$(NF),nv-)
	$(call compile_list,$(W)/drm-files.txt,$(OB),$(DF),drm-)
	$(call compile_list,$(HERE)/port/port-objs.txt,$(HERE)/port,$(NF),nvport-)
	# The DDI attach file is a plain illumos driver file, built as i915_illumos.c is: the compat prelude only.
	cd $(HERE)/port && { $(CC) $(KF) -I$(PORT)/i915 -I$(PORT)/nvidia-drm -I$(PORT)/dgpu-pr3 -I$(INC) -Wall -Werror \
	  -c nouveau_illumos.c -o $(W)/obj/nvport-nouveau_illumos.o > $(W)/obj/nvport-nouveau_illumos.o.log 2>&1; \
	  echo "$$? nouveau_illumos.c" > $(W)/obj/nvport-nouveau_illumos.o.rc; }
	# The D3cold helper (src/drm-port/dgpu-pr3) is a plain illumos kernel file: no compat prelude, and the
	# uts headers the proto lacks (sys/pci_cap.h, sys/acpi/, sys/acpica.h) from UTSSRC, as dgputemp's.
	cd $(PORT)/dgpu-pr3 && { $(CC) $(PF) -c dgpu_pr3.c -o $(W)/obj/nvport-dgpu_pr3.o > $(W)/obj/nvport-dgpu_pr3.o.log 2>&1; \
	  echo "$$? dgpu_pr3.c" > $(W)/obj/nvport-dgpu_pr3.o.rc; }
	cat $(W)/obj/nv-*.rc | awk '$$1==0 {print $$2}' | sort > $(R)/ok.txt
	cat $(W)/obj/nv-*.rc | awk '$$1!=0 {print $$2}' | sort > $(R)/fail.txt
	cat $(W)/obj/drm-*.rc | awk '$$1!=0 {print $$2}' | sort > $(R)/drm-fail.txt
	cat $(W)/obj/nvport-*.rc | awk '$$1!=0 {print $$2}' | sort > $(R)/port-fail.txt
	touch $@
objs: $(W)/.objs

# One nouveau object with the gate's flags (nouveau-driver.nix's SIMD negative control):
#   gmake -f gate.mk ... CCONLY=<file under nouveau/> CCOUT=<object> cc1
cc1: $(W)/.tree
	cd $(NV) && $(CC) $(NF) -c $(CCONLY) -o $(CCOUT)

# nouveau links a private copy of the compat objects with port/obsd-compat-dma32.patch (GFP_DMA32 pages
# below 4 GB) and port/obsd-compat-busdma.patch (TTM's bus_dma calls are port/nv_busdma.c's), so
# obsd-compat/ itself, which i915 and nvidia-drm build from, is unchanged.  W is fresh per run (see the
# header), so compat/ is new here.
$(W)/compat/obsd_kern.o: $(HERE)/port/obsd-compat-dma32.patch $(HERE)/port/obsd-compat-busdma.patch $(PORT)/dmabuf/compat.mk
	mkdir -p $(W)/compat && cp $(COMPAT)/*.c $(COMPAT)/*.h $(COMPAT)/Makefile $(W)/compat/
	for d in dev lib machine sys uvm ddb; do cp -R $(COMPAT)/$$d $(W)/compat/; done
	chmod -R u+w $(W)/compat
	cd $(W)/compat && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(HERE)/port/obsd-compat-dma32.patch
	cd $(W)/compat && $(PATCH) -p1 --no-backup-if-mismatch -F0 < $(HERE)/port/obsd-compat-busdma.patch
	cd $(W)/compat && gmake -f Makefile -f $(PORT)/dmabuf/compat.mk shared GATE_INC=$(INC) CC=$(CC)

$(W)/.link: $(W)/.objs $(W)/compat/obsd_kern.o
	ls $(W)/obj/*.o > $(W)/link-objs.txt
	$(LD) -r -o $(W)/nouveau.o $$(cat $(W)/link-objs.txt) $(W)/compat/obsd_*.o > $(R)/ld.log 2>&1
	for k in $(KSYMS_FROM); do $(NM) -g --defined-only $$k | awk '{print $$3}'; done | sort -u > $(W)/kernel.txt
	$(NM) -u $(W)/nouveau.o | awk '{print $$2}' | sort -u > $(R)/undef.txt
	comm -23 $(R)/undef.txt $(W)/kernel.txt > $(R)/unresolved.txt
	touch $@
link: $(W)/.link

# Negative control.  (1) An object that calls a function nothing defines, linked the way `link` links,
# must leave that name unresolved.  (2) A nouveau file whose first include is broken must fail to compile
# with the gate's own flags.  Either check passing silently means the gate cannot see the fault it exists
# to find.
negctl: $(W)/.link
	mkdir -p $(W)/negctl
	printf 'extern void nvk1_negctl_no_such_function(void);\nvoid nvk1_negctl(void) { nvk1_negctl_no_such_function(); }\n' > $(W)/negctl/call.c
	$(CC) $(NF) -c $(W)/negctl/call.c -o $(W)/negctl/call.o
	$(LD) -r -o $(W)/negctl/m.o $(W)/nouveau.o $(W)/negctl/call.o
	$(NM) -u $(W)/negctl/m.o | awk '{print $$2}' | sort -u | comm -23 - $(W)/kernel.txt > $(W)/negctl/unresolved.txt
	@grep -qx nvk1_negctl_no_such_function $(W)/negctl/unresolved.txt || \
	  { echo "NEGATIVE CONTROL DID NOT FAIL: the unresolved check missed nvk1_negctl_no_such_function"; exit 1; }
	@test $$(wc -l < $(W)/negctl/unresolved.txt) -eq $$(($$(wc -l < $(R)/unresolved.txt) + 1)) || \
	  { echo "NEGATIVE CONTROL: unresolved count did not grow by exactly one"; exit 1; }
	{ echo '#include <linux/nvk1_negctl_no_such_header.h>'; cat $(NV)/nvif/object.c; } > $(NV)/nvif/negctl.c
	@if cd $(NV) && $(CC) $(NF) -c nvif/negctl.c -o $(W)/negctl/inc.o > $(W)/negctl/inc.log 2>&1; then \
	  echo "NEGATIVE CONTROL DID NOT FAIL: a broken include compiled"; rm -f $(NV)/nvif/negctl.c; exit 1; fi
	rm -f $(NV)/nvif/negctl.c
	@echo "negative control FAILS as required: 1 extra unresolved symbol, broken include rejected"

gate: negctl
	@echo "nouveau gate: objects $$(wc -l < $(R)/ok.txt)/$$(wc -l < $(HERE)/port/objs.txt) compile" \
	  "(fail $$(wc -l < $(R)/fail.txt)); drm core fail $$(wc -l < $(R)/drm-fail.txt);" \
	  "port fail $$(wc -l < $(R)/port-fail.txt);" \
	  "undefined $$(wc -l < $(R)/undef.txt), unresolved vs kernel $$(wc -l < $(R)/unresolved.txt)"

strict: gate
	@test ! -s $(R)/fail.txt && test ! -s $(R)/drm-fail.txt && test ! -s $(R)/port-fail.txt && test ! -s $(R)/unresolved.txt

