/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * sof_ipc3.h -- build the SOF IPC3 messages that set up, run and tear down
 * one capture pipeline parsed by sof_tplg.c, and read the replies the DSP
 * sends.  Plain C, no kernel or libc calls (shared with sof_tplg_test.c).
 *
 * Message layouts are the SOF stable-v2.2 IPC3 ABI (include/ipc/, BSD-3,
 * ABI 3.23).  The order and the field values follow Linux's
 * sound/soc/sof/ipc3-topology.c, ipc3-control.c and ipc3-pcm.c, used
 * under the BSD-3-Clause option of their dual licence.
 */
#ifndef	_SOF_IPC3_H
#define	_SOF_IPC3_H

#include <stdint.h>
#include "sof_tplg.h"

#define	SOF_IPC3_MSG_MAX	384	/* SOF_IPC_MSG_MAX_SIZE */
#define	SOF_IPC3_MAX_MSGS	40	/* setup messages for one pipeline */

typedef struct sof_ipc3_seq {
	uint32_t	n;
	uint32_t	len[SOF_IPC3_MAX_MSGS];
	uint8_t		msg[SOF_IPC3_MAX_MSGS][SOF_IPC3_MSG_MAX];
	uint32_t	host_id;	/* comp id for PCM_PARAMS/triggers */
	uint32_t	sched_id;	/* comp id of the pipeline */
} sof_ipc3_seq_t;

/* Error returns (negative); 0 = success. */
#define	SOF_IPC3_EINVAL	(-1)	/* a token the pipeline needs is absent */
#define	SOF_IPC3_E2BIG	(-2)	/* a message or the sequence overflows */
#define	SOF_IPC3_ENOENT	(-3)	/* no extended manifest, or no window in it */

/*
 * Fill seq with the setup messages for tp, in the order Linux sends them
 * for a dynamic pipeline: PIPE_NEW; each widget's COMP_NEW/BUFFER_NEW,
 * the DAI's DAI_CONFIG after its component, each widget's kcontrol
 * values after it; then a COMP_CONNECT per route; then PIPE_COMPLETE.
 * Component ids are first_id, first_id + 1, ... in widget order.
 */
int sof_ipc3_pipeline(const sof_tplg_pipe_t *tp, uint32_t first_id,
    sof_ipc3_seq_t *seq);

/* Stream parameters for sof_ipc3_pcm_params(). */
typedef struct sof_ipc3_pcm {
	uint32_t	comp_id;	/* the host component */
	uint32_t	stream_tag;	/* the HDA host DMA stream, from 1 */
	uint32_t	page_table;	/* DMA address of the page table */
	uint32_t	pages;
	uint32_t	bytes;		/* buffer size */
	uint32_t	period_bytes;
	uint32_t	rate;
	uint32_t	channels;
	uint32_t	sample_bits;	/* 16 or 32 */
} sof_ipc3_pcm_t;

/* STREAM_PCM_PARAMS for a capture stream.  Returns the length, or < 0. */
int sof_ipc3_pcm_params(const sof_ipc3_pcm_t *p, uint8_t *buf,
    uint32_t len);

/*
 * A message with only a component id: STREAM_TRIG_START/STOP,
 * STREAM_PCM_FREE, TPLG_PIPE_FREE, TPLG_COMP_FREE ... (cmd is the
 * complete SOF_IPC_GLB_* | SOF_IPC_* word).  Returns the length.
 */
int sof_ipc3_comp_cmd(uint32_t cmd, uint32_t comp_id, uint8_t *buf,
    uint32_t len);

/*
 * Fill the SOF host page table: 20-bit page frame numbers packed 2.5
 * bytes each (Linux sof-utils.c snd_sof_create_page_table()).  pfn[i] is
 * page i's physical address >> 12.  tbl must hold (5 * n + 1) / 2 bytes.
 */
void sof_ipc3_page_table(const uint64_t *pfn, uint32_t n, uint8_t *tbl);

/*
 * Check a FW_READY message read from the DSP's outbox: its command word,
 * its size, and that the firmware's ABI major is 3 (what we were built
 * against).  On success fills the version and the mailbox geometry.
 */
typedef struct sof_ipc3_ready {
	uint16_t	major, minor, micro, build;
	uint32_t	abi;
	uint32_t	dspbox_off, dspbox_size;
	uint32_t	hostbox_off, hostbox_size;
} sof_ipc3_ready_t;

int sof_ipc3_fw_ready(const uint8_t *buf, uint32_t len,
    sof_ipc3_ready_t *r);

/* A reply's error field (0 = success), or SOF_IPC3_EINVAL if malformed. */
/*
 * Find the mailboxes in the extended data that follows FW_READY in the
 * DSP's outbox (buf starts just after struct sof_ipc_fw_ready): the
 * SOF_IPC_EXT_WINDOW record's UPBOX (DSP to host) and DOWNBOX (host to
 * DSP).  id is the platform's SRAM window number; the caller maps it.
 * Returns 0 when both were found, SOF_IPC3_EINVAL otherwise.
 */
typedef struct sof_ipc3_box {
	uint32_t	id;
	uint32_t	off;
	uint32_t	size;
} sof_ipc3_box_t;

int sof_ipc3_ext_windows(const uint8_t *buf, uint32_t len,
    sof_ipc3_box_t *up, sof_ipc3_box_t *down);

/*
 * Find the mailboxes in the extended manifest at the head of a .ri image
 * (img, len bytes: the whole file): its WINDOW element carries the same
 * struct sof_ipc_window record as FW_READY's ext data.  SOF 2.x cAVS
 * firmware (sof-adl.ri v2.2) publishes the windows only here, so a host
 * reads them before the boot, as Linux's sof_ipc3_fw_parse_ext_man()
 * does.  Returns 0 when both boxes were found; SOF_IPC3_ENOENT when the
 * image has no manifest ("XMan") or no WINDOW element in it, so the
 * caller falls back to FW_READY; SOF_IPC3_EINVAL when the manifest is
 * malformed (Linux then refuses the firmware) or lacks a box.
 */
#define	SOF_IPC3_XMAN_MAGIC	0x6e614d58U	/* "XMan" */

int sof_ipc3_ext_man_windows(const uint8_t *img, uint32_t len,
    sof_ipc3_box_t *up, sof_ipc3_box_t *down);

int sof_ipc3_reply_error(const uint8_t *buf, uint32_t len, int32_t *err);

/* The linear Q16 gain Linux puts in the volume table for step v. */
uint32_t sof_ipc3_vol_gain(const sof_tplg_kctl_t *k, uint32_t v);

#endif	/* _SOF_IPC3_H */
