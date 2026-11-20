# Userland check of the SOF topology parser and IPC3 builder against the real
# topology from sof-bin: gmake test TPLG=sof-hda-generic-2ch.tplg
TPLG	?= sof-hda-generic-2ch.tplg
SRCS	= sof_tplg_test.c sof_tplg.c sof_ipc3.c

test: $(SRCS) sof_tplg.h sof_ipc3.h sof_abi.h
	gcc -std=gnu11 -Wall -Wextra -Werror -Iinclude -I. -o sof_tplg_test $(SRCS)
	./sof_tplg_test $(TPLG)
