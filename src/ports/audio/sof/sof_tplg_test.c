/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * sof_tplg_test.c -- run sof_tplg.c and sof_ipc3.c on a real topology
 * (argv[1], sof-hda-generic-2ch.tplg from sof-bin v2025.12.2) and check
 * the DMIC capture pipeline and the IPC3 messages built from it.  Then
 * feed the parser damaged copies (negative controls).  With a second
 * argument (sof-adl.ri from sof-bin v2.2), find the mailbox windows in the
 * firmware's extended manifest, and refuse damaged and stripped copies.
 * Exit 0 = all passed.
 *
 *   cc -Iinclude -I. -o sof_tplg_test sof_tplg_test.c sof_tplg.c sof_ipc3.c
 *   ./sof_tplg_test sof-hda-generic-2ch.tplg [sof-adl.ri]
 *
 * The expected values were read from the same files with independent
 * Python dumpers (werk /scratch/solnix-sof1/tplgdump.py, and
 * werk /scratch/solnix-fanout1/mic1/xman.py for the manifest).
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "sof_tplg.h"
#include "sof_ipc3.h"
#include "sof_abi.h"

static int fails;

#define	CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", \
	__FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static int
find(const sof_tplg_pipe_t *tp, const char *name)
{
	uint32_t i;

	for (i = 0; i < tp->nwidget; i++)
		if (strcmp(tp->w[i].name, name) == 0)
			return ((int)i);
	return (-1);
}

static int
has_route(const sof_tplg_pipe_t *tp, const char *src, const char *sink)
{
	uint32_t i;
	int s = find(tp, src), k = find(tp, sink);

	for (i = 0; i < tp->nroute; i++)
		if (tp->r[i].source == s && tp->r[i].sink == k)
			return (1);
	return (0);
}

static void
check_pipe(const sof_tplg_pipe_t *tp)
{
	const sof_tplg_widget_t *dmic, *eq;
	uint32_t v;
	const char *s;

	CHECK(tp->pcm_id == 6 && tp->pipeline_id == 10, "pcm %u pipe %u",
	    tp->pcm_id, tp->pipeline_id);
	CHECK(tp->nwidget == 8 && tp->nroute == 6, "%u widgets %u routes",
	    tp->nwidget, tp->nroute);
	CHECK(strcmp(tp->w[tp->host].name, "PCM6C") == 0, "host %s",
	    tp->w[tp->host].name);
	CHECK(strcmp(tp->w[tp->dai].name, "DMIC0.IN") == 0 &&
	    strcmp(tp->w[tp->dai].sname, "dmic01") == 0, "dai");
	CHECK(strcmp(tp->w[tp->sched].name, "PIPELINE.10.DMIC0.IN") == 0,
	    "sched");
	CHECK(has_route(tp, "BUF10.0", "PCM6C") &&
	    has_route(tp, "Dmic0", "BUF10.0") &&
	    has_route(tp, "BUF10.1", "Dmic0") &&
	    has_route(tp, "EQIIR10.0", "BUF10.1") &&
	    has_route(tp, "BUF10.2", "EQIIR10.0") &&
	    has_route(tp, "DMIC0.IN", "BUF10.2"), "graph");

	CHECK(sof_tplg_word(&tp->w[tp->sched].priv, 200, 0, &v) == 0 &&
	    v == 1000, "sched period");
	CHECK(sof_tplg_word(&tp->w[tp->sched].priv, 202, 0, &v) == 0 &&
	    v == 5000, "sched mips");
	CHECK(sof_tplg_word(&tp->w[find(tp, "BUF10.1")].priv, 100, 0, &v)
	    == 0 && v == 768, "buffer size");
	CHECK(sof_tplg_str(&tp->w[tp->dai].priv, 154, &s) == 0 &&
	    strcmp(s, "DMIC") == 0, "dai type");

	dmic = &tp->w[find(tp, "Dmic0")];
	CHECK(dmic->type == SOF_TPLG_W_PGA && dmic->nkctl == 2, "pga");
	CHECK(strcmp(dmic->kctl[0].name, "Capture Volume") == 0 &&
	    dmic->kctl[0].max == 70 && dmic->kctl[0].nch == 2 &&
	    dmic->kctl[0].has_tlv && dmic->kctl[0].tlv_min == -5000 &&
	    dmic->kctl[0].tlv_step == 100 && dmic->kctl[0].tlv_mute == 1,
	    "capture volume");
	CHECK(dmic->kctl[1].max == 1 && dmic->kctl[1].index == 1,
	    "capture switch");
	eq = &tp->w[find(tp, "EQIIR10.0")];
	CHECK(eq->nkctl == 1 && eq->kctl[0].type == SOF_TPLG_CTL_BYTES &&
	    eq->kctl[0].data.len == 120, "eq blob %u", eq->kctl[0].data.len);

	CHECK(tp->link_id == 6, "link id %u", tp->link_id);
	CHECK(sof_tplg_word(&tp->link_priv, 601, 0, &v) == 0 &&
	    v == 2400000, "pdm clk min");
	CHECK(sof_tplg_word(&tp->link_priv, 608, 0, &v) == 0 && v == 48000,
	    "fs");
	CHECK(sof_tplg_word(&tp->link_priv, 701, 0, &v) == 0 && v == 1 &&
	    sof_tplg_word(&tp->link_priv, 702, 0, &v) == 0 && v == 1,
	    "pdm0 mic a/b");
	CHECK(sof_tplg_word(&tp->link_priv, 701, 1, &v) != 0,
	    "only one PDM tuple set");
}

static uint32_t
cmd_of(const sof_ipc3_seq_t *q, uint32_t i)
{
	return (((const struct sof_ipc_cmd_hdr *)q->msg[i])->cmd);
}

/* Index of the first message with this cmd at or after from; -1 if none. */
static int
msg_at(const sof_ipc3_seq_t *q, uint32_t cmd, uint32_t from)
{
	uint32_t i;

	for (i = from; i < q->n; i++)
		if (cmd_of(q, i) == cmd)
			return ((int)i);
	return (-1);
}

#define	TPLG(x)	(SOF_IPC_GLB_TPLG_MSG | (x))

/* The IPC3 setup sequence for the DMIC pipeline, component ids from 100. */
static void
check_ipc3(const sof_tplg_pipe_t *tp)
{
	sof_ipc3_seq_t *q = malloc(sizeof (*q));
	const struct sof_ipc_pipe_new *pn;
	const struct sof_ipc_comp_volume *vol;
	const struct sof_ipc_comp_process *eq;
	const struct sof_ipc_comp_dai *dai;
	const struct sof_ipc_dai_config *dc;
	const struct sof_ipc_ctrl_data *cv;
	const struct sof_ipc_pipe_comp_connect *cc;
	const struct sof_ipc_comp_host *h;
	uint32_t i, ncon = 0, b0 = 100 + find(tp, "BUF10.0");
	int r, k, sawcon = 0;

	r = sof_ipc3_pipeline(tp, 100, q);
	CHECK(r == 0, "pipeline build: %d", r);
	if (r != 0)
		return;
	CHECK(q->n == 18, "%u messages", q->n);
	for (i = 0; i < q->n; i++) {
		CHECK(q->len[i] == ((const struct sof_ipc_cmd_hdr *)
		    q->msg[i])->size && q->len[i] <= SOF_IPC3_MSG_MAX,
		    "msg %u size", i);
		if (cmd_of(q, i) == TPLG(SOF_IPC_TPLG_COMP_CONNECT))
			sawcon = 1;
		else
			CHECK(!sawcon || i == q->n - 1,
			    "msg %u after the connects", i);
	}

	pn = (const void *)q->msg[0];
	CHECK(cmd_of(q, 0) == TPLG(SOF_IPC_TPLG_PIPE_NEW) &&
	    pn->pipeline_id == 10 && pn->period == 1000 &&
	    pn->period_mips == 5000 && pn->time_domain == 1 &&
	    pn->comp_id == q->sched_id && pn->sched_id == 100 + tp->dai,
	    "PIPE_NEW");
	CHECK(cmd_of(q, q->n - 1) == TPLG(SOF_IPC_TPLG_PIPE_COMPLETE) &&
	    ((const struct sof_ipc_pipe_ready *)q->msg[q->n - 1])->comp_id
	    == q->sched_id, "PIPE_COMPLETE last");

	k = msg_at(q, TPLG(SOF_IPC_TPLG_COMP_NEW), 0);
	h = (const void *)q->msg[k];
	CHECK(k > 0 && h->comp.type == SOF_COMP_HOST &&
	    h->comp.id == q->host_id &&
	    h->direction == SOF_IPC_STREAM_CAPTURE &&
	    h->comp.hdr.size == sizeof (*h) + 16 &&
	    h->comp.ext_data_length == 16 && h->config.periods_source == 2,
	    "host COMP_NEW (+uuid)");

	for (k = 0, i = 0; i < q->n; i++) {
		const struct sof_ipc_comp *c = (const void *)q->msg[i];

		if (cmd_of(q, i) != TPLG(SOF_IPC_TPLG_COMP_NEW))
			continue;
		if (c->type == SOF_COMP_VOLUME)
			vol = (const void *)c;
		if (c->type == SOF_COMP_EQ_IIR)
			eq = (const void *)c;
		if (c->type == SOF_COMP_DAI) {
			dai = (const void *)c;
			k = (int)i;
		}
	}
	CHECK(vol->config.frame_fmt == SOF_IPC_FRAME_S32_LE &&
	    vol->initial_ramp == 250 && vol->channels == 2 &&
	    vol->min_value == 0 && vol->max_value > 650000 &&
	    vol->max_value < 660000, "volume: min %u max %u", vol->min_value,
	    vol->max_value);
	CHECK(eq->type == SOF_PROCESS_EQIIR && eq->size == 88 &&
	    eq->comp.hdr.size == sizeof (*eq) + 88 + 16 &&
	    eq->comp.ext_data_length == 16, "EQIIR inline blob, size %u",
	    eq->size);
	CHECK(dai->type == SOF_DAI_INTEL_DMIC && dai->dai_index == 0 &&
	    dai->direction == 1 && dai->config.frame_fmt == SOF_IPC_FRAME_S32_LE,
	    "DAI COMP_NEW");

	dc = (const void *)q->msg[k + 1];
	CHECK(cmd_of(q, k + 1) == (SOF_IPC_GLB_DAI_MSG | SOF_IPC_DAI_CONFIG) &&
	    dc->type == SOF_DAI_INTEL_DMIC && dc->dai_index == 0 &&
	    dc->flags == SOF_DAI_CONFIG_FLAGS_HW_PARAMS &&
	    dc->dmic.driver_ipc_version == 1 &&
	    dc->dmic.pdmclk_min == 2400000 && dc->dmic.pdmclk_max == 4800000 &&
	    dc->dmic.duty_min == 40 && dc->dmic.duty_max == 60 &&
	    dc->dmic.fifo_fs == 48000 && dc->dmic.fifo_bits == 32 &&
	    dc->dmic.unmute_ramp_time == 200 && dc->dmic.num_pdm_active == 1 &&
	    dc->dmic.pdm[0].id == 0 && dc->dmic.pdm[0].enable_mic_a == 1 &&
	    dc->dmic.pdm[0].enable_mic_b == 1 && dc->dmic.pdm[1].id == 0,
	    "DAI_CONFIG (DMIC) after the DAI component");

	k = msg_at(q, SOF_IPC_GLB_COMP_MSG | SOF_IPC_COMP_SET_VALUE, 0);
	cv = (const void *)q->msg[k];
	CHECK(k > 0 && cv->comp_id == vol->comp.id &&
	    cv->cmd == SOF_CTRL_CMD_VOLUME && cv->num_elems == 2 &&
	    cv->index == 0 && cv->chanv[1].value == 0x10000, "volume 0 dB");
	k = msg_at(q, SOF_IPC_GLB_COMP_MSG | SOF_IPC_COMP_SET_VALUE, k + 1);
	cv = (const void *)q->msg[k];
	CHECK(k > 0 && cv->cmd == SOF_CTRL_CMD_SWITCH && cv->index == 1 &&
	    cv->chanv[0].value == 1, "switch on");

	for (i = 0; i < q->n; i++) {
		if (cmd_of(q, i) != TPLG(SOF_IPC_TPLG_COMP_CONNECT))
			continue;
		cc = (const void *)q->msg[i];
		ncon++;
		if (cc->sink_id == q->host_id)
			CHECK(cc->source_id == b0, "BUF10.0 -> host");
	}
	CHECK(ncon == 6, "%u connects", ncon);
	free(q);
}

/* PCM_PARAMS, the page table, and the replies the DSP sends. */
static void
check_stream(void)
{
	uint8_t m[SOF_IPC3_MSG_MAX], tbl[8];
	const struct sof_ipc_pcm_params *pp = (const void *)m;
	struct sof_ipc_fw_ready fr;
	struct sof_ipc_reply rp;
	sof_ipc3_pcm_t p = { 100, 1, 0x12345000, 2, 8192, 1920, 48000, 2, 32 };
	uint64_t pfn[3] = { 0xabcde, 0x12345, 0x6789a };
	sof_ipc3_ready_t rd;
	int32_t err;

	CHECK(sof_ipc3_pcm_params(&p, m, sizeof (m)) == (int)sizeof (*pp) &&
	    pp->params.direction == SOF_IPC_STREAM_CAPTURE &&
	    pp->params.frame_fmt == SOF_IPC_FRAME_S32_LE &&
	    pp->params.sample_container_bytes == 4 &&
	    pp->params.stream_tag == 1 && pp->params.buffer.pages == 2 &&
	    pp->params.no_stream_position == 1,
	    "PCM_PARAMS");
	p.sample_bits = 24;
	CHECK(sof_ipc3_pcm_params(&p, m, sizeof (m)) < 0, "24-bit refused");

	sof_ipc3_page_table(pfn, 3, tbl);
	CHECK(tbl[0] == 0xde && tbl[1] == 0xbc && tbl[2] == 0x5a &&
	    tbl[3] == 0x34 && tbl[4] == 0x12 && tbl[5] == 0x9a &&
	    tbl[6] == 0x78 && tbl[7] == 0x06, "page table packing");

	memset(&fr, 0, sizeof (fr));
	fr.hdr.cmd = SOF_IPC_FW_READY;
	fr.hdr.size = sizeof (fr);
	fr.version.abi_version = SOF_ABI_VER(3, 23, 0);
	fr.dspbox_size = 0x1000;
	CHECK(sof_ipc3_fw_ready((void *)&fr, sizeof (fr), &rd) == 0 &&
	    rd.dspbox_size == 0x1000, "FW_READY");
	fr.version.abi_version = SOF_ABI_VER(4, 0, 0);
	CHECK(sof_ipc3_fw_ready((void *)&fr, sizeof (fr), &rd) < 0,
	    "ABI 4 refused");
	fr.hdr.cmd = SOF_IPC_GLB_REPLY;
	CHECK(sof_ipc3_fw_ready((void *)&fr, sizeof (fr), &rd) < 0,
	    "not FW_READY refused");

	rp.hdr.cmd = SOF_IPC_GLB_REPLY;
	rp.hdr.size = sizeof (rp);
	rp.error = -22;
	CHECK(sof_ipc3_reply_error((void *)&rp, sizeof (rp), &err) == 0 &&
	    err == -22, "reply error");
	CHECK(sof_ipc3_reply_error((void *)&rp, 4, &err) < 0, "short reply");
}

/* The mailbox windows after FW_READY, and damaged records. */
static void
check_windows(void)
{
	struct {
		struct sof_ipc_ext_data_hdr cc;
		uint32_t ccpad[2];
		struct sof_ipc_window w;
	} __attribute__((packed, aligned(4))) x;
	uint32_t wsz = sizeof (x.w) - (SOF_IPC_MAX_ELEMS - 3) *
	    sizeof (struct sof_ipc_window_elem);
	sof_ipc3_box_t up, dn;

	memset(&x, 0, sizeof (x));
	x.cc.hdr.cmd = SOF_IPC_FW_READY;
	x.cc.hdr.size = sizeof (x.cc) + sizeof (x.ccpad);
	x.cc.type = SOF_IPC_EXT_CC_INFO;
	x.w.ext_hdr.hdr.cmd = SOF_IPC_FW_READY;
	x.w.ext_hdr.hdr.size = wsz;
	x.w.ext_hdr.type = SOF_IPC_EXT_WINDOW;
	x.w.num_windows = 3;
	x.w.window[0].type = SOF_IPC_REGION_REGS;
	x.w.window[1].type = SOF_IPC_REGION_UPBOX;
	x.w.window[1].id = 0;
	x.w.window[1].offset = 0x1000;
	x.w.window[1].size = 0x1000;
	x.w.window[2].type = SOF_IPC_REGION_DOWNBOX;
	x.w.window[2].id = 1;
	x.w.window[2].size = 0x1000;
	CHECK(sof_ipc3_ext_windows((void *)&x, sizeof (x), &up, &dn) == 0 &&
	    up.id == 0 && up.off == 0x1000 && dn.id == 1 &&
	    dn.size == 0x1000, "ext windows");
	x.w.num_windows = 2;
	CHECK(sof_ipc3_ext_windows((void *)&x, sizeof (x), &up, &dn) < 0,
	    "no DOWNBOX refused");
	x.w.num_windows = SOF_IPC_MAX_ELEMS + 1;
	CHECK(sof_ipc3_ext_windows((void *)&x, sizeof (x), &up, &dn) < 0,
	    "too many windows refused");
	x.w.num_windows = 3;
	x.w.ext_hdr.hdr.size = 0x10000;
	CHECK(sof_ipc3_ext_windows((void *)&x, sizeof (x), &up, &dn) < 0,
	    "record past the buffer refused");
}

/* Overwrite the 32-bit little-endian word at byte off of c. */
static void
put32(uint8_t *c, uint32_t off, uint32_t v)
{
	memcpy(c + off, &v, sizeof (v));
}

/*
 * The windows in sof-adl.ri v2.2's extended manifest: full_size 0x300,
 * the WINDOW element at 0x10 (size 0x1a0, 7 regions; region i at
 * 0x28 + 24 * i), UPBOX (region 1) in window 0 at 0x1000, 4 KiB, and
 * DOWNBOX (region 2) in window 1 at 0, 8 KiB.  Then damaged copies.
 */
static void
check_ext_man(const uint8_t *d, uint32_t n)
{
	sof_ipc3_box_t up, dn;
	uint8_t *c = malloc(n);
	uint32_t full, cut;
	int r;

	r = sof_ipc3_ext_man_windows(d, n, &up, &dn);
	CHECK(r == 0 && up.id == 0 && up.off == 0x1000 && up.size == 0x1000 &&
	    dn.id == 1 && dn.off == 0 && dn.size == 0x2000,
	    "manifest windows: %d up %u/%#x/%#x down %u/%#x/%#x", r, up.id,
	    up.off, up.size, dn.id, dn.off, dn.size);
	memcpy(&full, d + 4, sizeof (full));
	CHECK(full == 0x300, "full_size %#x", full);

	/* The image after the manifest (what the DSP gets) has none. */
	CHECK(sof_ipc3_ext_man_windows(d + full, n - full, &up, &dn) ==
	    SOF_IPC3_ENOENT, "stripped image: manifest found");
	/* FW_READY's ext data in a cleared window, as v2.2 leaves it. */
	memset(c, 0, 4096);
	CHECK(sof_ipc3_ext_windows(c, 4096, &up, &dn) == SOF_IPC3_EINVAL,
	    "windows found in zeroed FW_READY ext data");
	for (cut = 0; cut < full; cut += 7)
		CHECK(sof_ipc3_ext_man_windows(d, cut, &up, &dn) ==
		    SOF_IPC3_EINVAL, "manifest cut at %u accepted", cut);

	memcpy(c, d, n);
	put32(c, 0x10, 99);
	CHECK(sof_ipc3_ext_man_windows(c, n, &up, &dn) == SOF_IPC3_ENOENT,
	    "no WINDOW element: windows found");
	memcpy(c, d, n);
	put32(c, 0x14, 0x1000);
	CHECK(sof_ipc3_ext_man_windows(c, n, &up, &dn) == SOF_IPC3_EINVAL,
	    "element past the manifest accepted");
	memcpy(c, d, n);
	put32(c, 0x14, 4);
	CHECK(sof_ipc3_ext_man_windows(c, n, &up, &dn) == SOF_IPC3_EINVAL,
	    "element smaller than its header accepted");
	memcpy(c, d, n);
	put32(c, 0x0c, 0x02000000);
	CHECK(sof_ipc3_ext_man_windows(c, n, &up, &dn) == SOF_IPC3_EINVAL,
	    "manifest version 2 accepted");
	memcpy(c, d, n);
	put32(c, 0x24, SOF_IPC_MAX_ELEMS + 1);
	CHECK(sof_ipc3_ext_man_windows(c, n, &up, &dn) == SOF_IPC3_EINVAL,
	    "too many regions accepted");
	memcpy(c, d, n);
	put32(c, 0x28 + 24 * 2 + 4, SOF_IPC_REGION_TRACE);
	CHECK(sof_ipc3_ext_man_windows(c, n, &up, &dn) == SOF_IPC3_EINVAL,
	    "no DOWNBOX accepted");
	free(c);
}

/* Repeated tokens (one tuple set per PDM controller) and a short array. */
static void
check_tuples(void)
{
	/* one word array: 3 elements, token 700 twice */
	static const uint8_t a[] = {
		36, 0, 0, 0,  2, 0, 0, 0,  3, 0, 0, 0,
		0xbc, 2, 0, 0,  5, 0, 0, 0,
		0xbd, 2, 0, 0,  1, 0, 0, 0,
		0xbc, 2, 0, 0,  7, 0, 0, 0 };
	sof_tplg_priv_t pr = { a, sizeof (a) };
	uint32_t v = 0;

	CHECK(sof_tplg_word(&pr, 700, 0, &v) == 0 && v == 5, "700[0]");
	CHECK(sof_tplg_word(&pr, 700, 1, &v) == 0 && v == 7, "700[1]");
	CHECK(sof_tplg_word(&pr, 700, 2, &v) != 0, "700[2] absent");
	pr.len = sizeof (a) - 1;
	CHECK(sof_tplg_word(&pr, 701, 0, &v) != 0, "array past the end read");
}

/* Negative controls: each damaged copy must be refused, never read past. */
static void
check_damage(const uint8_t *d, uint32_t n)
{
	sof_tplg_pipe_t tp;
	uint8_t *c = malloc(n);
	uint32_t cut;

	memcpy(c, d, n);
	c[0] ^= 1;
	CHECK(sof_tplg_parse(c, n, "DMIC", &tp) == SOF_TPLG_EFORMAT,
	    "bad magic accepted");
	memcpy(c, d, n);
	c[24] = 0xff, c[25] = 0xff, c[26] = 0xff, c[27] = 0x7f;
	CHECK(sof_tplg_parse(c, n, "DMIC", &tp) == SOF_TPLG_EFORMAT,
	    "payload size overflow accepted");
	for (cut = 0; cut < n; cut += 97) {
		/* every prefix: refused, or a clean "not found" */
		int r = sof_tplg_parse(d, cut, "DMIC", &tp);
		CHECK(r < 0, "truncated at %u accepted (%d)", cut, r);
	}
	CHECK(sof_tplg_parse(d, n, "NoSuchPCM", &tp) == SOF_TPLG_ENOPCM,
	    "missing pcm");
	CHECK(sof_tplg_parse(d, n, "HDMI1", &tp) == SOF_TPLG_ENOPCM,
	    "playback-only pcm taken for capture");
	free(c);
}

/* Read a whole file into a malloc'd buffer; NULL on any failure. */
static uint8_t *
slurp(const char *path, long *n)
{
	FILE *f = fopen(path, "rb");
	uint8_t *d = NULL;

	if (f == NULL)
		return (NULL);
	if (fseek(f, 0, SEEK_END) == 0 && (*n = ftell(f)) > 0) {
		rewind(f);
		d = malloc(*n);
		if (d != NULL && fread(d, 1, *n, f) != (size_t)*n) {
			free(d);
			d = NULL;
		}
	}
	fclose(f);
	return (d);
}

int
main(int argc, char **argv)
{
	uint8_t *d, *ri;
	long n, rn;
	sof_tplg_pipe_t tp;
	int r;

	if (argc < 2 || argc > 3 || (d = slurp(argv[1], &n)) == NULL ||
	    (argc == 3 && (ri = slurp(argv[2], &rn)) == NULL)) {
		fprintf(stderr, "usage: sof_tplg_test file.tplg [file.ri]\n");
		return (2);
	}

	r = sof_tplg_parse(d, (uint32_t)n, "DMIC", &tp);
	CHECK(r == 0, "parse: %d", r);
	if (r == 0) {
		check_pipe(&tp);
		check_ipc3(&tp);
	}
	check_stream();
	check_windows();
	check_tuples();
	check_damage(d, (uint32_t)n);
	if (argc == 3) {
		check_ext_man(ri, (uint32_t)rn);
		free(ri);
	}
	printf("%s: %d failure(s)\n", fails ? "FAIL" : "PASS", fails);
	free(d);
	return (fails != 0);
}
