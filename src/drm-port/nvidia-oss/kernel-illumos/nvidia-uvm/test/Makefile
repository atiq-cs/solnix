#
# Userland test of uvm_common_mit.c with the host compiler.
#
#   gmake check            (make check on a GNU-make host)
#
# uvm_common.h includes "uvm_types.h" and "uvm_linux.h", and a quoted
# include searches the including file's directory first, so the real
# header is copied next to the stubs; the copy is what gets tested.
#

NV_ROOT         ?= $(abspath ../../..)
KOPEN_UVM       := $(NV_ROOT)/kernel-open/nvidia-uvm
OUT             ?= _out
CC              ?= cc

CFLAGS          := -std=gnu11 -O2 -g -Wall -Wextra -Werror \
                   -Wno-unused-parameter -Wno-sign-compare -Wno-unused-function \
                   -iquote $(OUT) -iquote stub \
                   -I$(NV_ROOT)/kernel-open/common/inc -I../lkpi $(EXTRA_CFLAGS)

$(OUT)/uvm_common.h: $(KOPEN_UVM)/uvm_common.h
	@mkdir -p $(OUT)
	cp $< $@

$(OUT)/uvm_common_test: uvm_common_test.c ../uvm_common_mit.c $(OUT)/uvm_common.h \
                        stub/uvm_types.h stub/uvm_linux.h
	$(CC) $(CFLAGS) -o $@ uvm_common_test.c

.PHONY: check clean
check: $(OUT)/uvm_common_test
	$(OUT)/uvm_common_test

clean:
	rm -f $(OUT)/uvm_common_test $(OUT)/uvm_common.h
