# Userland check of the SOF topology parser, the IPC3 builder and the
# firmware's extended manifest against the real files from sof-bin:
# gmake test TPLG=sof-hda-generic-2ch.tplg RI=sof-adl.ri
TPLG	?= sof-hda-generic-2ch.tplg
RI	?= sof-adl.ri
SRCS	= sof_tplg_test.c sof_tplg.c sof_ipc3.c

test: $(SRCS) sof_tplg.h sof_ipc3.h sof_abi.h
	gcc -std=gnu11 -Wall -Wextra -Werror -Iinclude -I. -o sof_tplg_test $(SRCS)
	./sof_tplg_test $(TPLG) $(RI)
