# gate.mk -- solnix compile-gate goals for the vendored NVIDIA illumos port.
#
# This is a NEW solnix file (the vendored kernel-illumos/Makefile is kept
# verbatim). It `include`s the upstream Makefile and adds two off-hardware
# compile goals, one for the display modules and one for nvidia_uvm.
#
# Both goals compile EVERY glue .o and need NO nv-kernel.o / nv-modeset-kernel.o
# (no RM link, no GPU) -- exactly the upstream `objs:` target, split by license.
#
#   gmake -f gate.mk gate-mit   (DEFAULT) nvidia + nvidia_modeset + nvidia_i2c
#                               = MIT/permissive only, ZERO GPL obligation.
#                               The display / KMS / i2c path.
#   gmake -f gate.mk gate-uvm   nvidia_uvm (CUDA Unified Memory), MIT too:
#                               nvidia-uvm/uvm_common_mit.c stands in for
#                               the GPL-2.0-only kernel-open/nvidia-uvm/
#                               uvm_common.c, which the tree does not carry.
#   gmake -f gate.mk gate-all   both (for a full inventory; still off-hardware).
#
# Pass ILLUMOS_SRC=<illumos-gate tree> as to the upstream build.

include Makefile

# NVIDIA_OBJS, NVIDIA_MODESET_OBJS, NVIDIA_I2C_OBJS, NVIDIA_UVM_OBJS are all
# defined by the included Makefile; the per-%.o rules are too. We only add
# goals that select which object lists get built.

.PHONY: gate-mit gate-uvm gate-all
.DEFAULT_GOAL := gate-mit

# No file compiled by either goal carries a GPL header.
gate-mit: $(NVIDIA_OBJS) $(NVIDIA_MODESET_OBJS) $(NVIDIA_I2C_OBJS)
	@echo "gate-mit OK: compiled nvidia + nvidia_modeset + nvidia_i2c objects (MIT/permissive, zero GPL)"

# The upstream Makefile takes uvm_common.c from the Kbuild list; the module
# build changes that with nvidia-oss-uvm-patches/0003, and the gate, which
# applies no patches, swaps the object here.
GATE_UVM_OBJS := $(filter-out $(OUTPUTDIR)/nvidia-uvm/kopen/uvm_common.o,$(NVIDIA_UVM_OBJS)) \
                 $(OUTPUTDIR)/nvidia-uvm/kpi/uvm_common_mit.o

gate-uvm: $(GATE_UVM_OBJS)
	@echo "gate-uvm OK: compiled nvidia_uvm objects (CUDA UVM, MIT)"

gate-all: gate-mit gate-uvm
	@echo "gate-all OK"
