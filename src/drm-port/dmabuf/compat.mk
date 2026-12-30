# compat.mk -- obsd-compat's kernel objects with misc/dmabuf's shared slot table in place of obsd_file.c's
# private one, for the drm modules that depend on misc/dmabuf (i915, nouveau).  Read after obsd-compat's own
# Makefile, from the compat directory:
#
#   gmake -C <obsd-compat> -f Makefile -f <dmabuf>/compat.mk shared GATE_INC=<proto>/usr/include
#
# KOBJS and KFLAGS are the compat Makefile's, so a new compat object joins the set by itself.
DMABUF := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
SHOBJS  = $(filter-out obsd_file.o,$(KOBJS)) obsd_dmabuf.o

shared: $(SHOBJS)
obsd_dmabuf.o: $(DMABUF)/obsd_dmabuf.c $(DMABUF)/dmabuf_il.h obsd_prelude.h obsd_kern.h
	$(CC) $(KFLAGS) -c $< -o $@

.PHONY: shared
