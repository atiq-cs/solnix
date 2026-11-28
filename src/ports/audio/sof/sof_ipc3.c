/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * sof_ipc3.c -- SOF IPC3 messages for one capture pipeline.
 *
 * Each builder writes one message into a zeroed SOF_IPC3_MSG_MAX slot, in
 * the packed little-endian layout of the SOF IPC3 ABI structures (the
 * vendored include/ipc/ headers), and the slot's length is the message's
 * hdr.size.  The field values come from the topology tuples exactly as
 * Linux's ipc3-topology.c maps them (its token tables), so the DSP sees the
 * same messages it sees under Linux for the same .tplg.
 */
#include "sof_ipc3.h"

#include "sof_abi.h"

/* topology tokens (SOF include/kernel/tokens.h, ABI 3.23) */
#define	TKN_BUF_SIZE		100
#define	TKN_BUF_CAPS		101
#define	TKN_BUF_FLAGS		102
#define	TKN_DAI_TYPE		154
#define	TKN_DAI_INDEX		155
#define	TKN_DAI_DIRECTION	156
#define	TKN_SCHED_PERIOD	200
#define	TKN_SCHED_PRIORITY	201
#define	TKN_SCHED_MIPS		202
#define	TKN_SCHED_CORE		203
#define	TKN_SCHED_FRAMES	204
#define	TKN_SCHED_TIME_DOMAIN	205
#define	TKN_VOLUME_RAMP_TYPE	250
#define	TKN_VOLUME_RAMP_MS	251
#define	TKN_PCM_DMAC_CONFIG	353
#define	TKN_COMP_PERIOD_SINK	400
#define	TKN_COMP_PERIOD_SOURCE	401
#define	TKN_COMP_FORMAT		402
#define	TKN_COMP_CORE_ID	404
#define	TKN_COMP_UUID		405
#define	TKN_DMIC_DRIVER_VERSION	600
#define	TKN_DMIC_CLK_MIN	601
#define	TKN_DMIC_CLK_MAX	602
#define	TKN_DMIC_DUTY_MIN	603
#define	TKN_DMIC_DUTY_MAX	604
#define	TKN_DMIC_NUM_PDM_ACTIVE	605
#define	TKN_DMIC_SAMPLE_RATE	608
#define	TKN_DMIC_FIFO_WORD_LEN	609
#define	TKN_DMIC_UNMUTE_RAMP_MS	610
#define	TKN_PDM_CTRL_ID		700
#define	TKN_PDM_MIC_A		701
#define	TKN_PDM_MIC_B		702
#define	TKN_PDM_POLARITY_A	703
#define	TKN_PDM_POLARITY_B	704
#define	TKN_PDM_CLK_EDGE	705
#define	TKN_PDM_SKEW		706
#define	TKN_PROCESS_TYPE	900

#define	VOLUME_FWL		16
#define	VOL_ZERO_DB		(1u << VOLUME_FWL)
#define	VOL_20TH_ROOT_OF_10	73533	/* 10^(1/20) in Q16 */
#define	VOL_40TH_ROOT_OF_10	69419
#define	VOL_HALF_DB_STEP	50

static void
zero(void *p, uint32_t n)
{
	uint8_t *b = p;

	while (n-- > 0)
		*b++ = 0;
}

static void
copy(void *dst, const void *src, uint32_t n)
{
	uint8_t *d = dst;
	const uint8_t *s = src;

	while (n-- > 0)
		*d++ = *s++;
}

static int
streq(const char *a, const char *b)
{
	while (*a != '\0' && *a == *b)
		a++, b++;
	return (*a == *b);
}

/* A token that may be absent keeps its default. */
static uint32_t
opt(const sof_tplg_priv_t *pr, uint32_t tkn, uint32_t nth, uint32_t dflt)
{
	uint32_t v;

	return (sof_tplg_word(pr, tkn, nth, &v) == 0 ? v : dflt);
}

/* The string-valued tokens Linux maps through lookup tables. */
static int
frame_fmt(const sof_tplg_priv_t *pr, uint32_t *fmt)
{
	const char *s;

	if (sof_tplg_str(pr, TKN_COMP_FORMAT, &s) != 0) {
		*fmt = SOF_IPC_FRAME_S16_LE;	/* zero: what Linux leaves */
		return (0);
	}
	if (streq(s, "s16le"))
		*fmt = SOF_IPC_FRAME_S16_LE;
	else if (streq(s, "s24le"))
		*fmt = SOF_IPC_FRAME_S24_4LE;
	else if (streq(s, "s32le"))
		*fmt = SOF_IPC_FRAME_S32_LE;
	else if (streq(s, "float"))
		*fmt = SOF_IPC_FRAME_FLOAT;
	else
		return (SOF_IPC3_EINVAL);
	return (0);
}

/* Q16 rounding shift, as Linux's vol_shift_64(). */
static uint32_t
vshift(uint64_t i, uint32_t x)
{
	return ((uint32_t)(((i >> (x - 1)) + 1) >> 1));
}

/* a^exp in Q16 for a in Q16, as Linux's vol_pow32() (fwl = 16). */
static uint32_t
vpow(uint32_t a, int exp)
{
	uint32_t p = VOL_ZERO_DB;
	int i, n = exp < 0 ? -exp : exp;

	for (i = 0; i < n; i++)
		p = vshift((uint64_t)p * a, VOLUME_FWL);
	if (exp >= 0)
		return (p);
	return ((uint32_t)(((uint64_t)1 << (2 * VOLUME_FWL)) / p));
}

uint32_t
sof_ipc3_vol_gain(const sof_tplg_kctl_t *k, uint32_t v)
{
	int min = k->tlv_min / 100, step = k->tlv_step;
	uint32_t g;

	if (v == 0 && k->tlv_mute)
		return (0);
	g = vpow(VOL_20TH_ROOT_OF_10, min + (int)(v * step) / 100);
	if (step - step / 100 == VOL_HALF_DB_STEP && (v & 1))
		g = vshift((uint64_t)g * VOL_40TH_ROOT_OF_10, VOLUME_FWL);
	return (g);
}

/* Reserve the next message slot of len bytes; NULL when full. */
static void *
slot(sof_ipc3_seq_t *seq, uint32_t len)
{
	void *m;

	if (seq->n == SOF_IPC3_MAX_MSGS || len > SOF_IPC3_MSG_MAX)
		return (NULL);
	m = seq->msg[seq->n];
	zero(m, SOF_IPC3_MSG_MAX);
	seq->len[seq->n++] = len;
	return (m);
}

/*
 * The common struct sof_ipc_comp header, plus the 16-byte UUID extension
 * Linux appends when the widget has a UUID token (sof_comp_alloc()).
 * base is the size of the component's own struct; returns the message.
 */
static void *
comp_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp,
    const sof_tplg_widget_t *w, uint32_t id, uint32_t base, uint32_t type)
{
	const uint8_t *uuid;
	int ext = sof_tplg_uuid(&w->priv, TKN_COMP_UUID, &uuid) == 0;
	uint32_t len = base + (ext ? SOF_UUID_SIZE : 0);
	struct sof_ipc_comp *c = slot(seq, len);

	if (c == NULL)
		return (NULL);
	c->hdr.size = len;
	c->hdr.cmd = SOF_IPC_GLB_TPLG_MSG | SOF_IPC_TPLG_COMP_NEW;
	c->id = id;
	c->type = type;
	c->pipeline_id = tp->pipeline_id;
	c->core = opt(&w->priv, TKN_COMP_CORE_ID, 0, 0);
	if (ext) {
		copy((uint8_t *)c + base, uuid, SOF_UUID_SIZE);
		c->ext_data_length = SOF_UUID_SIZE;
	}
	return (c);
}

static int
comp_config(const sof_tplg_widget_t *w, struct sof_ipc_comp_config *cf)
{
	cf->hdr.size = sizeof (*cf);
	cf->periods_sink = opt(&w->priv, TKN_COMP_PERIOD_SINK, 0, 0);
	cf->periods_source = opt(&w->priv, TKN_COMP_PERIOD_SOURCE, 0, 0);
	return (frame_fmt(&w->priv, &cf->frame_fmt));
}

static int
pipe_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp, uint32_t first)
{
	const sof_tplg_priv_t *pr = &tp->w[tp->sched].priv;
	struct sof_ipc_pipe_new *p = slot(seq, sizeof (*p));
	uint32_t i;

	if (p == NULL)
		return (SOF_IPC3_E2BIG);
	p->hdr.size = sizeof (*p);
	p->hdr.cmd = SOF_IPC_GLB_TPLG_MSG | SOF_IPC_TPLG_PIPE_NEW;
	p->comp_id = first + tp->sched;
	p->pipeline_id = tp->pipeline_id;
	p->period = opt(pr, TKN_SCHED_PERIOD, 0, 0);
	p->priority = opt(pr, TKN_SCHED_PRIORITY, 0, 0);
	p->period_mips = opt(pr, TKN_SCHED_MIPS, 0, 0);
	p->core = opt(pr, TKN_SCHED_CORE, 0, 0);
	p->frames_per_sched = opt(pr, TKN_SCHED_FRAMES, 0, 0);
	p->time_domain = opt(pr, TKN_SCHED_TIME_DOMAIN, 0, 0);

	/* The scheduling component: the widget the scheduler's sname names. */
	for (i = 0; i < tp->nwidget; i++) {
		if (sof_tplg_streq(tp->w[i].name, tp->w[tp->sched].sname)) {
			p->sched_id = first + i;
			return (0);
		}
	}
	return (SOF_IPC3_EINVAL);
}

static int
buffer_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp,
    const sof_tplg_widget_t *w, uint32_t id)
{
	struct sof_ipc_buffer *b = slot(seq, sizeof (*b));

	if (b == NULL)
		return (SOF_IPC3_E2BIG);
	b->comp.hdr.size = sizeof (*b);
	b->comp.hdr.cmd = SOF_IPC_GLB_TPLG_MSG | SOF_IPC_TPLG_BUFFER_NEW;
	b->comp.id = id;
	b->comp.type = SOF_COMP_BUFFER;
	b->comp.pipeline_id = tp->pipeline_id;
	b->comp.core = opt(&w->priv, TKN_COMP_CORE_ID, 0, 0);
	if (sof_tplg_word(&w->priv, TKN_BUF_SIZE, 0, &b->size) != 0)
		return (SOF_IPC3_EINVAL);
	b->caps = opt(&w->priv, TKN_BUF_CAPS, 0, 0);
	b->flags = opt(&w->priv, TKN_BUF_FLAGS, 0, 0);
	return (0);
}

static int
host_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp,
    const sof_tplg_widget_t *w, uint32_t id)
{
	struct sof_ipc_comp_host *h = comp_new(seq, tp, w, id, sizeof (*h),
	    SOF_COMP_HOST);

	if (h == NULL)
		return (SOF_IPC3_E2BIG);
	h->direction = SOF_IPC_STREAM_CAPTURE;
	h->dmac_config = opt(&w->priv, TKN_PCM_DMAC_CONFIG, 0, 0);
	return (comp_config(w, &h->config));
}

/*
 * PGA: the volume table bounds come from the widget's first mixer
 * control with a dB scale, as Linux takes them from its volume table.
 */
static int
pga_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp,
    const sof_tplg_widget_t *w, uint32_t id)
{
	struct sof_ipc_comp_volume *v = comp_new(seq, tp, w, id, sizeof (*v),
	    SOF_COMP_VOLUME);
	const sof_tplg_kctl_t *k;
	uint32_t i;

	if (v == NULL)
		return (SOF_IPC3_E2BIG);
	v->ramp = opt(&w->priv, TKN_VOLUME_RAMP_TYPE, 0, 0);
	v->initial_ramp = opt(&w->priv, TKN_VOLUME_RAMP_MS, 0, 0);
	for (i = 0; i < w->nkctl; i++) {
		k = &w->kctl[i];
		if (k->type == SOF_TPLG_CTL_MIXER && k->has_tlv) {
			v->min_value = sof_ipc3_vol_gain(k, k->min);
			v->max_value = sof_ipc3_vol_gain(k, k->max);
			v->channels = k->nch;
			break;
		}
	}
	return (comp_config(w, &v->config));
}

/*
 * EFFECT: a process component.  The bytes controls' payloads (without
 * their SOF ABI headers) ride inline when the message fits, else they are
 * sent later as COMP_SET_DATA (sof_process_load()).
 */
static int
effect_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp,
    const sof_tplg_widget_t *w, uint32_t id)
{
	struct sof_ipc_comp_process *p;
	const char *s;
	uint32_t type, i, dsz = 0, off = 0, ext;
	const uint8_t *uuid;

	if (sof_tplg_str(&w->priv, TKN_PROCESS_TYPE, &s) != 0 ||
	    !streq(s, "EQIIR"))
		return (SOF_IPC3_EINVAL);
	for (i = 0; i < w->nkctl; i++)
		if (w->kctl[i].type == SOF_TPLG_CTL_BYTES)
			dsz += w->kctl[i].data.len -
			    sizeof (struct sof_abi_hdr);
	ext = sof_tplg_uuid(&w->priv, TKN_COMP_UUID, &uuid) == 0 ?
	    SOF_UUID_SIZE : 0;
	if (sizeof (*p) + dsz + ext > SOF_IPC3_MSG_MAX)
		dsz = 0;
	type = SOF_COMP_EQ_IIR;
	p = comp_new(seq, tp, w, id, sizeof (*p) + dsz, type);
	if (p == NULL)
		return (SOF_IPC3_E2BIG);
	p->type = SOF_PROCESS_EQIIR;
	p->size = dsz;
	for (i = 0; dsz != 0 && i < w->nkctl; i++) {
		const sof_tplg_kctl_t *k = &w->kctl[i];

		if (k->type != SOF_TPLG_CTL_BYTES)
			continue;
		copy(p->data + off, k->data.p + sizeof (struct sof_abi_hdr),
		    k->data.len - sizeof (struct sof_abi_hdr));
		off += k->data.len - sizeof (struct sof_abi_hdr);
	}
	return (comp_config(w, &p->config));
}

static int
dai_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp,
    const sof_tplg_widget_t *w, uint32_t id)
{
	struct sof_ipc_comp_dai *d = comp_new(seq, tp, w, id, sizeof (*d),
	    SOF_COMP_DAI);
	const char *s;

	if (d == NULL)
		return (SOF_IPC3_E2BIG);
	if (sof_tplg_str(&w->priv, TKN_DAI_TYPE, &s) != 0 || !streq(s, "DMIC"))
		return (SOF_IPC3_EINVAL);
	d->type = SOF_DAI_INTEL_DMIC;
	d->dai_index = opt(&w->priv, TKN_DAI_INDEX, 0, 0);
	d->direction = opt(&w->priv, TKN_DAI_DIRECTION, 0, 0);
	return (comp_config(w, &d->config));
}

/* DAI_CONFIG for the DMIC link, from the link tuples (sof_link_dmic_load). */
static int
dai_config(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp)
{
	const sof_tplg_priv_t *pr = &tp->link_priv;
	struct sof_ipc_dai_config *c = slot(seq, sizeof (*c));
	struct sof_ipc_dai_dmic_params *m;
	uint32_t i, n;

	if (c == NULL)
		return (SOF_IPC3_E2BIG);
	c->hdr.size = sizeof (*c);
	c->hdr.cmd = SOF_IPC_GLB_DAI_MSG | SOF_IPC_DAI_CONFIG;
	c->type = SOF_DAI_INTEL_DMIC;
	c->dai_index = opt(&tp->w[tp->dai].priv, TKN_DAI_INDEX, 0, 0);
	c->format = (uint16_t)tp->link_fmt;
	c->flags = SOF_DAI_CONFIG_FLAGS_HW_PARAMS;
	m = &c->dmic;
	m->driver_ipc_version = opt(pr, TKN_DMIC_DRIVER_VERSION, 0, 0);
	m->pdmclk_min = opt(pr, TKN_DMIC_CLK_MIN, 0, 0);
	m->pdmclk_max = opt(pr, TKN_DMIC_CLK_MAX, 0, 0);
	m->fifo_fs = opt(pr, TKN_DMIC_SAMPLE_RATE, 0, 0);
	m->duty_min = (uint16_t)opt(pr, TKN_DMIC_DUTY_MIN, 0, 0);
	m->duty_max = (uint16_t)opt(pr, TKN_DMIC_DUTY_MAX, 0, 0);
	m->fifo_bits = (uint16_t)opt(pr, TKN_DMIC_FIFO_WORD_LEN, 0, 0);
	m->unmute_ramp_time = opt(pr, TKN_DMIC_UNMUTE_RAMP_MS, 0, 0);
	n = opt(pr, TKN_DMIC_NUM_PDM_ACTIVE, 0, 0);
	if (n == 0 || n > SOF_DAI_INTEL_DMIC_NUM_CTRL)
		return (SOF_IPC3_EINVAL);
	m->num_pdm_active = n;
	for (i = 0; i < n; i++) {
		m->pdm[i].id = (uint16_t)opt(pr, TKN_PDM_CTRL_ID, i, 0);
		m->pdm[i].enable_mic_a = (uint16_t)opt(pr, TKN_PDM_MIC_A, i, 0);
		m->pdm[i].enable_mic_b = (uint16_t)opt(pr, TKN_PDM_MIC_B, i, 0);
		m->pdm[i].polarity_mic_a =
		    (uint16_t)opt(pr, TKN_PDM_POLARITY_A, i, 0);
		m->pdm[i].polarity_mic_b =
		    (uint16_t)opt(pr, TKN_PDM_POLARITY_B, i, 0);
		m->pdm[i].clk_edge = (uint16_t)opt(pr, TKN_PDM_CLK_EDGE, i, 0);
		m->pdm[i].skew = (uint16_t)opt(pr, TKN_PDM_SKEW, i, 0);
	}
	return (0);
}

/*
 * A mixer kcontrol's initial value (COMP_SET_VALUE): a switch on, a volume
 * at 0 dB on every channel (sof_ipc3_control_load_volume()).  Bytes
 * controls already rode inline in the process component.
 */
static int
kctl_set(sof_ipc3_seq_t *seq, const sof_tplg_kctl_t *k, uint32_t id)
{
	struct sof_ipc_ctrl_data *d;
	uint32_t i, len;

	if (k->type != SOF_TPLG_CTL_MIXER)
		return (0);
	len = sizeof (*d) + k->nch * sizeof (struct sof_ipc_ctrl_value_chan);
	if ((d = slot(seq, len)) == NULL)
		return (SOF_IPC3_E2BIG);
	d->rhdr.hdr.size = len;
	d->rhdr.hdr.cmd = SOF_IPC_GLB_COMP_MSG | SOF_IPC_COMP_SET_VALUE;
	d->comp_id = id;
	d->type = SOF_CTRL_TYPE_VALUE_CHAN_SET;
	d->cmd = k->max == 1 ? SOF_CTRL_CMD_SWITCH : SOF_CTRL_CMD_VOLUME;
	d->index = k->index;
	d->num_elems = k->nch;
	for (i = 0; i < k->nch; i++) {
		d->chanv[i].channel = i;
		d->chanv[i].value = k->max == 1 ? 1 : VOL_ZERO_DB;
	}
	return (0);
}

/* One widget's messages: its component, then its DAI config or controls. */
static int
widget_new(sof_ipc3_seq_t *seq, const sof_tplg_pipe_t *tp, uint32_t i,
    uint32_t id)
{
	const sof_tplg_widget_t *w = &tp->w[i];
	uint32_t k;
	int r;

	switch (w->type) {
	case SOF_TPLG_W_BUFFER:
		return (buffer_new(seq, tp, w, id));
	case SOF_TPLG_W_AIF_OUT:
		return (host_new(seq, tp, w, id));
	case SOF_TPLG_W_DAI_OUT:
		if ((r = dai_new(seq, tp, w, id)) != 0)
			return (r);
		return (dai_config(seq, tp));
	case SOF_TPLG_W_PGA:
		r = pga_new(seq, tp, w, id);
		break;
	case SOF_TPLG_W_EFFECT:
		r = effect_new(seq, tp, w, id);
		break;
	case SOF_TPLG_W_SCHEDULER:
		return (0);	/* PIPE_NEW, sent first */
	default:
		return (SOF_IPC3_EINVAL);
	}
	for (k = 0; r == 0 && k < w->nkctl; k++)
		r = kctl_set(seq, &w->kctl[k], id);
	return (r);
}

int
sof_ipc3_pipeline(const sof_tplg_pipe_t *tp, uint32_t first_id,
    sof_ipc3_seq_t *seq)
{
	struct sof_ipc_pipe_comp_connect *c;
	struct sof_ipc_pipe_ready *rd;
	uint32_t i;
	int r;

	seq->n = 0;
	seq->host_id = first_id + tp->host;
	seq->sched_id = first_id + tp->sched;
	if ((r = pipe_new(seq, tp, first_id)) != 0)
		return (r);
	for (i = 0; i < tp->nwidget; i++)
		if ((r = widget_new(seq, tp, i, first_id + i)) != 0)
			return (r);

	/* IPC3 connects only buffer <-> component edges. */
	for (i = 0; i < tp->nroute; i++) {
		if (tp->w[tp->r[i].source].type != SOF_TPLG_W_BUFFER &&
		    tp->w[tp->r[i].sink].type != SOF_TPLG_W_BUFFER)
			continue;
		if ((c = slot(seq, sizeof (*c))) == NULL)
			return (SOF_IPC3_E2BIG);
		c->hdr.size = sizeof (*c);
		c->hdr.cmd = SOF_IPC_GLB_TPLG_MSG | SOF_IPC_TPLG_COMP_CONNECT;
		c->source_id = first_id + tp->r[i].source;
		c->sink_id = first_id + tp->r[i].sink;
	}

	if ((rd = slot(seq, sizeof (*rd))) == NULL)
		return (SOF_IPC3_E2BIG);
	rd->hdr.size = sizeof (*rd);
	rd->hdr.cmd = SOF_IPC_GLB_TPLG_MSG | SOF_IPC_TPLG_PIPE_COMPLETE;
	rd->comp_id = seq->sched_id;
	return (0);
}

int
sof_ipc3_pcm_params(const sof_ipc3_pcm_t *p, uint8_t *buf, uint32_t len)
{
	struct sof_ipc_pcm_params *m = (struct sof_ipc_pcm_params *)buf;

	if (len < sizeof (*m) || (p->sample_bits != 16 && p->sample_bits != 32))
		return (SOF_IPC3_E2BIG);
	zero(m, sizeof (*m));
	m->hdr.size = sizeof (*m);
	m->hdr.cmd = SOF_IPC_GLB_STREAM_MSG | SOF_IPC_STREAM_PCM_PARAMS;
	m->comp_id = p->comp_id;
	m->params.hdr.size = sizeof (m->params);
	m->params.buffer.phy_addr = p->page_table;
	m->params.buffer.pages = p->pages;
	m->params.buffer.size = p->bytes;
	m->params.direction = SOF_IPC_STREAM_CAPTURE;
	m->params.frame_fmt = p->sample_bits == 16 ? SOF_IPC_FRAME_S16_LE :
	    SOF_IPC_FRAME_S32_LE;
	m->params.buffer_fmt = SOF_IPC_BUFFER_INTERLEAVED;
	m->params.rate = p->rate;
	m->params.stream_tag = (uint16_t)p->stream_tag;
	m->params.channels = (uint16_t)p->channels;
	m->params.sample_valid_bytes = (uint16_t)(p->sample_bits / 8);
	m->params.sample_container_bytes = (uint16_t)(p->sample_bits / 8);
	m->params.host_period_bytes = p->period_bytes;
	/* The host reads the position from DPIB; no position IPCs. */
	m->params.no_stream_position = 1;
	return ((int)sizeof (*m));
}

int
sof_ipc3_comp_cmd(uint32_t cmd, uint32_t comp_id, uint8_t *buf, uint32_t len)
{
	struct sof_ipc_stream *m = (struct sof_ipc_stream *)buf;

	if (len < sizeof (*m))
		return (SOF_IPC3_E2BIG);
	zero(m, sizeof (*m));
	m->hdr.size = sizeof (*m);
	m->hdr.cmd = cmd;
	m->comp_id = comp_id;
	return ((int)sizeof (*m));
}

void
sof_ipc3_page_table(const uint64_t *pfn, uint32_t n, uint8_t *tbl)
{
	uint32_t i, idx, v;
	uint8_t *t;

	for (i = 0; i < n; i++) {
		idx = (5 * i) >> 1;
		t = tbl + idx;
		v = (uint32_t)pfn[i];
		if (i & 1)
			v = (t[0] & 0xf) | v << 4;
		t[0] = v & 0xff;
		t[1] = (v >> 8) & 0xff;
		t[2] = (v >> 16) & 0xff;
		t[3] = (v >> 24) & 0xff;
	}
}

int
sof_ipc3_fw_ready(const uint8_t *buf, uint32_t len, sof_ipc3_ready_t *r)
{
	struct sof_ipc_fw_ready m;

	if (len < sizeof (m))
		return (SOF_IPC3_EINVAL);
	copy(&m, buf, sizeof (m));
	if (m.hdr.cmd != SOF_IPC_FW_READY || m.hdr.size < sizeof (m))
		return (SOF_IPC3_EINVAL);
	r->major = m.version.major;
	r->minor = m.version.minor;
	r->micro = m.version.micro;
	r->build = m.version.build;
	r->abi = m.version.abi_version;
	r->dspbox_off = m.dspbox_offset;
	r->dspbox_size = m.dspbox_size;
	r->hostbox_off = m.hostbox_offset;
	r->hostbox_size = m.hostbox_size;
	if (SOF_ABI_VERSION_MAJOR(r->abi) != SOF_ABI_MAJOR)
		return (SOF_IPC3_EINVAL);
	return (0);
}

/*
 * One struct sof_ipc_window record of at most avail bytes (its hdr.size
 * says how many it uses): keep its UPBOX and DOWNBOX regions.  Returns 0,
 * or SOF_IPC3_EINVAL when the record is malformed.
 */
static int
window_rec(const uint8_t *rec, uint32_t avail, sof_ipc3_box_t *up,
    sof_ipc3_box_t *down)
{
	struct sof_ipc_ext_data_hdr h;
	struct sof_ipc_window_elem e;
	uint32_t n, i, eoff;

	if (avail < sizeof (h) + sizeof (n))
		return (SOF_IPC3_EINVAL);
	copy(&h, rec, sizeof (h));
	if (h.hdr.size < sizeof (h) + sizeof (n) || h.hdr.size > avail)
		return (SOF_IPC3_EINVAL);
	copy(&n, rec + sizeof (h), sizeof (n));
	if (n > SOF_IPC_MAX_ELEMS ||
	    h.hdr.size < sizeof (h) + sizeof (n) + n * sizeof (e))
		return (SOF_IPC3_EINVAL);
	for (i = 0; i < n; i++) {
		eoff = sizeof (h) + sizeof (n) + i * sizeof (e);
		copy(&e, rec + eoff, sizeof (e));
		if (e.type == SOF_IPC_REGION_UPBOX) {
			up->id = e.id;
			up->off = e.offset;
			up->size = e.size;
		} else if (e.type == SOF_IPC_REGION_DOWNBOX) {
			down->id = e.id;
			down->off = e.offset;
			down->size = e.size;
		}
	}
	return (0);
}

int
sof_ipc3_ext_windows(const uint8_t *buf, uint32_t len, sof_ipc3_box_t *up,
    sof_ipc3_box_t *down)
{
	struct sof_ipc_ext_data_hdr h;
	uint32_t off;

	zero(up, sizeof (*up));
	zero(down, sizeof (*down));
	for (off = 0; len - off >= sizeof (h); off += h.hdr.size) {
		copy(&h, buf + off, sizeof (h));
		if (h.hdr.cmd != SOF_IPC_FW_READY)
			break;
		if (h.hdr.size < sizeof (h) || h.hdr.size > len - off)
			return (SOF_IPC3_EINVAL);
		if (h.type == SOF_IPC_EXT_WINDOW &&
		    window_rec(buf + off, h.hdr.size, up, down) != 0)
			return (SOF_IPC3_EINVAL);
	}
	if (up->size == 0 || down->size == 0)
		return (SOF_IPC3_EINVAL);
	return (0);
}

/*
 * The extended manifest (SOF src/include/kernel/ext_manifest.h, version
 * 1.x): a 16-byte header of four words (magic, full_size, header_size,
 * header_version), then elements of {type, size} plus a payload, size
 * counting the 8-byte element header.  The checks are Linux's
 * (ipc3-loader.c sof_ipc3_fw_parse_ext_man()).
 */
#define	XMAN_HDR_WORDS		4
#define	XMAN_ELEM_WINDOW	1	/* SOF_EXT_MAN_ELEM_WINDOW */
#define	XMAN_VERSION_MAJOR	1	/* SOF_EXT_MAN_VERSION, bits 31:24 */

int
sof_ipc3_ext_man_windows(const uint8_t *img, uint32_t len, sof_ipc3_box_t *up,
    sof_ipc3_box_t *down)
{
	uint32_t h[XMAN_HDR_WORDS], e[2], off, end;
	int found = 0;

	zero(up, sizeof (*up));
	zero(down, sizeof (*down));
	if (len < sizeof (h))
		return (SOF_IPC3_EINVAL);
	copy(h, img, sizeof (h));
	if (h[0] != SOF_IPC3_XMAN_MAGIC)
		return (SOF_IPC3_ENOENT);
	if ((h[3] >> 24) != XMAN_VERSION_MAJOR || h[2] < sizeof (h) ||
	    h[2] > h[1] || h[1] > len)
		return (SOF_IPC3_EINVAL);

	/* Walk the elements; together they must fill the manifest exactly. */
	end = h[1];
	for (off = h[2]; off < end; off += e[1]) {
		if (end - off < sizeof (e))
			return (SOF_IPC3_EINVAL);
		copy(e, img + off, sizeof (e));
		if (e[1] < sizeof (e) || e[1] > end - off)
			return (SOF_IPC3_EINVAL);
		if (e[0] != XMAN_ELEM_WINDOW)
			continue;
		/* The payload is the record FW_READY's ext data may carry. */
		if (window_rec(img + off + sizeof (e), e[1] - sizeof (e), up,
		    down) != 0)
			return (SOF_IPC3_EINVAL);
		found = 1;
	}
	if (!found)
		return (SOF_IPC3_ENOENT);
	if (up->size == 0 || down->size == 0)
		return (SOF_IPC3_EINVAL);
	return (0);
}

int
sof_ipc3_reply_error(const uint8_t *buf, uint32_t len, int32_t *err)
{
	struct sof_ipc_reply m;

	if (len < sizeof (m))
		return (SOF_IPC3_EINVAL);
	copy(&m, buf, sizeof (m));
	if (m.hdr.size < sizeof (m))
		return (SOF_IPC3_EINVAL);
	*err = m.error;
	return (0);
}
