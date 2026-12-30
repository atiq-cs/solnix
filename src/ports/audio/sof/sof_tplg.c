/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * sof_tplg.c -- the topology (.tplg) walk behind sof_tplg_parse().
 *
 * A .tplg file is a run of blocks.  Each block is a 36-byte header (magic
 * "CoSA", ABI 5, type, header size, payload size, index, count) and a
 * payload of count elements of that type.  We read four types: DAPM
 * widgets (5), graph routes (4), PCMs (7) and back-end DAI links (10).
 * The block index of a widget or route block is its pipeline id.
 *
 * Finding the pipeline for a capture PCM follows what the Linux ASoC core
 * does with the same file: the PCM's capture stream caps carry a name; the
 * AIF_OUT widget whose stream name equals it is the host end; every widget
 * and route in that widget's block index forms the pipeline; and the
 * pipeline's DAI widget names (by stream name) the DAI link that holds the
 * DMIC configuration tokens.
 *
 * Element sizes are read from the file (each element starts with its own
 * size), never assumed, and each one is checked against the end of its
 * block before any field is read.
 */
#include "sof_tplg.h"

#define	TPLG_MAGIC	0x41536f43u	/* "CoSA" */
#define	TPLG_ABI	5
#define	TPLG_HDR_LEN	36

#define	TPLG_T_GRAPH	4
#define	TPLG_T_WIDGET	5
#define	TPLG_T_PCM	7
#define	TPLG_T_LINK	10

/* fixed element layouts (topology ABI 5, packed little-endian) */
#define	W_NAME		8
#define	W_SNAME		52
#define	W_NKCTL		124
#define	W_PRIV		128
#define	W_LEN		132
#define	G_SINK		0
#define	G_SOURCE	88
#define	G_LEN		132
#define	P_NAME		4
#define	P_CAPTURE	104
#define	P_CAPS1		(692 + 104)	/* caps[1], the capture caps */
#define	P_LEN		912
#define	CAPS_NAME	4
#define	CAPS_FORMATS	48
#define	CAPS_RATE_MIN	60
#define	CAPS_RATE_MAX	64
#define	CAPS_CH_MIN	68
#define	CAPS_CH_MAX	72
#define	L_ID		4
#define	L_NAME		8
#define	L_HW0_FMT	(676 + 8)
#define	L_NHW		1636
#define	L_LEN		1656
#define	K_TYPE		4
#define	K_NAME		8
#define	K_TLV_SIZE	68
#define	K_TLV_TYPE	72
#define	K_TLV_MIN	76
#define	K_TLV_STEP	80
#define	K_TLV_MUTE	84
#define	K_HDR_LEN	204
#define	KM_MIN		4	/* mixer fields, after the control header */
#define	KM_MAX		8
#define	KM_NCH		20

#define	TLV_DB_SCALE	1

#define	TUPLE_UUID	0
#define	TUPLE_STRING	1
#define	TUPLE_ARR_HDR	12

static uint32_t
rd32(const uint8_t *p)
{
	return ((uint32_t)p[0] | (uint32_t)p[1] << 8 |
	    (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24);
}

int
sof_tplg_streq(const char *a, const char *b)
{
	int i;

	for (i = 0; i < SOF_TPLG_NAME; i++) {
		if (a[i] != b[i])
			return (0);
		if (a[i] == '\0')
			return (1);
	}
	return (1);
}

/* Copy a fixed 44-byte name field, always NUL-terminated. */
static void
cpname(char *dst, const uint8_t *src)
{
	int i;

	for (i = 0; i < SOF_TPLG_NAME - 1 && src[i] != '\0'; i++)
		dst[i] = (char)src[i];
	for (; i < SOF_TPLG_NAME; i++)
		dst[i] = '\0';
}

/* Is [off, off + n) inside [0, end)?  Written so it cannot overflow. */
static int
fits(uint32_t off, uint32_t n, uint32_t end)
{
	return (off <= end && n <= end - off);
}

/*
 * Walk the tuple arrays in pr and return the element of token's nth
 * occurrence.  *typ gets the array's tuple type.
 */
static const uint8_t *
tuple_find(const sof_tplg_priv_t *pr, uint32_t token, uint32_t nth,
    uint32_t *typ)
{
	uint32_t off = 0, asz, t, n, i, esz, e;

	while (fits(off, TUPLE_ARR_HDR, pr->len)) {
		asz = rd32(pr->p + off);
		t = rd32(pr->p + off + 4);
		n = rd32(pr->p + off + 8);
		if (asz < TUPLE_ARR_HDR || !fits(off, asz, pr->len))
			return (NULL);
		esz = (t == TUPLE_UUID) ? 20 :
		    (t == TUPLE_STRING) ? 4 + SOF_TPLG_NAME : 8;
		e = off + TUPLE_ARR_HDR;
		for (i = 0; i < n && fits(e, esz, off + asz); i++, e += esz) {
			if (rd32(pr->p + e) != token)
				continue;
			if (nth-- == 0) {
				*typ = t;
				return (pr->p + e + 4);
			}
		}
		off += asz;
	}
	return (NULL);
}

int
sof_tplg_word(const sof_tplg_priv_t *pr, uint32_t token, uint32_t nth,
    uint32_t *v)
{
	uint32_t t;
	const uint8_t *e = tuple_find(pr, token, nth, &t);

	if (e == NULL || t == TUPLE_UUID || t == TUPLE_STRING)
		return (-1);
	*v = rd32(e);
	return (0);
}

int
sof_tplg_str(const sof_tplg_priv_t *pr, uint32_t token, const char **s)
{
	uint32_t t;
	const uint8_t *e = tuple_find(pr, token, 0, &t);

	if (e == NULL || t != TUPLE_STRING || e[SOF_TPLG_NAME - 1] != '\0')
		return (-1);
	*s = (const char *)e;
	return (0);
}

int
sof_tplg_uuid(const sof_tplg_priv_t *pr, uint32_t token, const uint8_t **u)
{
	uint32_t t;
	const uint8_t *e = tuple_find(pr, token, 0, &t);

	if (e == NULL || t != TUPLE_UUID)
		return (-1);
	*u = e;
	return (0);
}

/* The block iterator: one 36-byte header and its payload bounds. */
typedef struct blk {
	uint32_t	type, index, count;
	uint32_t	pay, end;	/* payload [pay, end) in the file */
} blk_t;

/*
 * Read the block at *off and advance *off past it.  Returns 1 with *b
 * filled, 0 at the end of the file, SOF_TPLG_EFORMAT on a bad header.
 */
static int
next_blk(const uint8_t *buf, uint32_t len, uint32_t *off, blk_t *b)
{
	uint32_t o = *off, hsz, psz;

	if (o == len)
		return (0);
	if (!fits(o, TPLG_HDR_LEN, len) || rd32(buf + o) != TPLG_MAGIC ||
	    rd32(buf + o + 4) != TPLG_ABI)
		return (SOF_TPLG_EFORMAT);
	b->type = rd32(buf + o + 12);
	hsz = rd32(buf + o + 16);
	psz = rd32(buf + o + 24);
	b->index = rd32(buf + o + 28);
	b->count = rd32(buf + o + 32);
	if (hsz < TPLG_HDR_LEN || !fits(o, hsz, len) ||
	    !fits(o + hsz, psz, len))
		return (SOF_TPLG_EFORMAT);
	b->pay = o + hsz;
	b->end = o + hsz + psz;
	*off = b->end;
	return (1);
}

/*
 * Read the kcontrols that follow a widget at *off (num of them), into w.
 * Controls beyond SOF_TPLG_MAX_KCTL are refused.
 */
static int
read_kctls(const uint8_t *buf, uint32_t end, uint32_t *off, uint32_t num,
    sof_tplg_widget_t *w)
{
	uint32_t o = *off, i, hsz, csz, psz, nmix = 0, nbytes = 0;
	sof_tplg_kctl_t *k;
	const uint8_t *c;

	if (num > SOF_TPLG_MAX_KCTL)
		return (SOF_TPLG_E2BIG);
	for (i = 0; i < num; i++) {
		if (!fits(o, K_HDR_LEN + 4, end))
			return (SOF_TPLG_EFORMAT);
		c = buf + o;
		hsz = rd32(c);
		if (hsz != K_HDR_LEN)
			return (SOF_TPLG_EFORMAT);
		csz = rd32(c + hsz);
		if (csz < hsz + KM_NCH + 4 || !fits(o, csz, end))
			return (SOF_TPLG_EFORMAT);
		psz = rd32(c + csz - 4);
		if (!fits(o + csz, psz, end))
			return (SOF_TPLG_EFORMAT);
		k = &w->kctl[i];
		cpname(k->name, c + K_NAME);
		k->type = rd32(c + K_TYPE);
		k->data.p = c + csz;
		k->data.len = psz;
		if (k->type == SOF_TPLG_CTL_MIXER) {
			k->index = nmix++;
			k->min = rd32(c + hsz + KM_MIN);
			k->max = rd32(c + hsz + KM_MAX);
			k->nch = rd32(c + hsz + KM_NCH);
		} else if (k->type == SOF_TPLG_CTL_BYTES) {
			k->index = nbytes++;
		}
		if (rd32(c + K_TLV_SIZE) != 0 &&
		    rd32(c + K_TLV_TYPE) == TLV_DB_SCALE) {
			k->has_tlv = 1;
			k->tlv_min = (int32_t)rd32(c + K_TLV_MIN);
			k->tlv_step = (int32_t)rd32(c + K_TLV_STEP);
			k->tlv_mute = rd32(c + K_TLV_MUTE);
		}
		o += csz + psz;
	}
	w->nkctl = num;
	*off = o;
	return (0);
}

/*
 * Visit every widget in widget blocks; with want_index set, keep only the
 * blocks of that index and copy their widgets into tp.  Without it, look
 * for the AIF_OUT widget whose stream name is sname and return its block
 * index in *found.
 */
static int
scan_widgets(const uint8_t *buf, uint32_t len, const char *sname,
    uint32_t *found, sof_tplg_pipe_t *tp)
{
	uint32_t off = 0, o, i, wsz, psz, nk;
	blk_t b;
	int r;
	sof_tplg_widget_t *w, tmp;

	while ((r = next_blk(buf, len, &off, &b)) == 1) {
		if (b.type != TPLG_T_WIDGET)
			continue;
		if (tp != NULL && b.index != tp->pipeline_id)
			continue;
		for (i = 0, o = b.pay; i < b.count; i++) {
			if (!fits(o, W_LEN, b.end))
				return (SOF_TPLG_EFORMAT);
			wsz = rd32(buf + o);
			if (wsz != W_LEN)
				return (SOF_TPLG_EFORMAT);
			psz = rd32(buf + o + W_PRIV);
			nk = rd32(buf + o + W_NKCTL);
			if (!fits(o + wsz, psz, b.end))
				return (SOF_TPLG_EFORMAT);
			if (tp != NULL) {
				if (tp->nwidget == SOF_TPLG_MAX_WIDGETS)
					return (SOF_TPLG_E2BIG);
				w = &tp->w[tp->nwidget++];
			} else {
				w = &tmp;
			}
			cpname(w->name, buf + o + W_NAME);
			cpname(w->sname, buf + o + W_SNAME);
			w->type = rd32(buf + o + 4);
			w->priv.p = buf + o + wsz;
			w->priv.len = psz;
			if (tp == NULL && w->type == SOF_TPLG_W_AIF_OUT &&
			    sof_tplg_streq(w->sname, sname)) {
				*found = b.index;
				return (0);
			}
			o += wsz + psz;
			if ((r = read_kctls(buf, b.end, &o, nk, w)) != 0)
				return (r);
		}
	}
	if (r != 0)
		return (r);
	return (tp != NULL ? 0 : SOF_TPLG_ENOPIPE);
}

static int
widx(const sof_tplg_pipe_t *tp, const uint8_t *name, uint8_t *ix)
{
	char n[SOF_TPLG_NAME];
	uint32_t i;

	cpname(n, name);
	for (i = 0; i < tp->nwidget; i++) {
		if (sof_tplg_streq(tp->w[i].name, n)) {
			*ix = (uint8_t)i;
			return (0);
		}
	}
	return (-1);
}

/* Copy the routes of the pipeline's graph blocks, as w[] indices. */
static int
scan_routes(const uint8_t *buf, uint32_t len, sof_tplg_pipe_t *tp)
{
	uint32_t off = 0, o, i;
	blk_t b;
	int r;
	sof_tplg_route_t *rt;

	while ((r = next_blk(buf, len, &off, &b)) == 1) {
		if (b.type != TPLG_T_GRAPH || b.index != tp->pipeline_id)
			continue;
		for (i = 0, o = b.pay; i < b.count; i++, o += G_LEN) {
			if (!fits(o, G_LEN, b.end))
				return (SOF_TPLG_EFORMAT);
			if (tp->nroute == SOF_TPLG_MAX_ROUTES)
				return (SOF_TPLG_E2BIG);
			rt = &tp->r[tp->nroute++];
			if (widx(tp, buf + o + G_SINK, &rt->sink) != 0 ||
			    widx(tp, buf + o + G_SOURCE, &rt->source) != 0)
				return (SOF_TPLG_ENOPIPE);
		}
	}
	return (r);
}

/*
 * Find the PCM (a capture PCM named pcm) and fill tp's PCM fields.
 * Returns the capture caps name through *capname.
 */
static int
scan_pcm(const uint8_t *buf, uint32_t len, const char *pcm,
    sof_tplg_pipe_t *tp, char *capname)
{
	uint32_t off = 0, o, i, sz, psz;
	const uint8_t *c, *caps;
	char n[SOF_TPLG_NAME];
	blk_t b;
	int r;

	while ((r = next_blk(buf, len, &off, &b)) == 1) {
		if (b.type != TPLG_T_PCM)
			continue;
		for (i = 0, o = b.pay; i < b.count; i++) {
			if (!fits(o, P_LEN, b.end))
				return (SOF_TPLG_EFORMAT);
			c = buf + o;
			sz = rd32(c);
			psz = rd32(c + P_LEN - 4);
			if (sz != P_LEN || !fits(o + sz, psz, b.end))
				return (SOF_TPLG_EFORMAT);
			cpname(n, c + P_NAME);
			if (sof_tplg_streq(n, pcm) && rd32(c + P_CAPTURE)) {
				caps = c + P_CAPS1;
				tp->pcm_id = rd32(c + 92);
				tp->formats = rd32(caps + CAPS_FORMATS);
				tp->formats |= (uint64_t)rd32(caps +
				    CAPS_FORMATS + 4) << 32;
				tp->rate_min = rd32(caps + CAPS_RATE_MIN);
				tp->rate_max = rd32(caps + CAPS_RATE_MAX);
				tp->ch_min = rd32(caps + CAPS_CH_MIN);
				tp->ch_max = rd32(caps + CAPS_CH_MAX);
				cpname(capname, caps + CAPS_NAME);
				return (0);
			}
			o += sz + psz;
		}
	}
	return (r != 0 ? r : SOF_TPLG_ENOPCM);
}

/* Find the DAI link named by the pipeline's DAI widget's stream name. */
static int
scan_link(const uint8_t *buf, uint32_t len, sof_tplg_pipe_t *tp)
{
	uint32_t off = 0, o, i, sz, psz;
	const uint8_t *c;
	char n[SOF_TPLG_NAME];
	blk_t b;
	int r;

	while ((r = next_blk(buf, len, &off, &b)) == 1) {
		if (b.type != TPLG_T_LINK)
			continue;
		for (i = 0, o = b.pay; i < b.count; i++) {
			if (!fits(o, L_LEN, b.end))
				return (SOF_TPLG_EFORMAT);
			c = buf + o;
			sz = rd32(c);
			psz = rd32(c + L_LEN - 4);
			if (sz != L_LEN || !fits(o + sz, psz, b.end))
				return (SOF_TPLG_EFORMAT);
			cpname(n, c + L_NAME);
			if (sof_tplg_streq(n, tp->w[tp->dai].sname)) {
				tp->link_id = rd32(c + L_ID);
				tp->link_fmt = rd32(c + L_NHW) ?
				    rd32(c + L_HW0_FMT) : 0;
				tp->link_priv.p = c + sz;
				tp->link_priv.len = psz;
				return (0);
			}
			o += sz + psz;
		}
	}
	return (r != 0 ? r : SOF_TPLG_ENOPIPE);
}

/* Locate the host, DAI and scheduler widgets; each must exist once. */
static int
find_ends(sof_tplg_pipe_t *tp)
{
	uint32_t i, nh = 0, nd = 0, ns = 0;

	for (i = 0; i < tp->nwidget; i++) {
		switch (tp->w[i].type) {
		case SOF_TPLG_W_AIF_OUT:
			tp->host = i;
			nh++;
			break;
		case SOF_TPLG_W_DAI_OUT:
			tp->dai = i;
			nd++;
			break;
		case SOF_TPLG_W_SCHEDULER:
			tp->sched = i;
			ns++;
			break;
		default:
			break;
		}
	}
	return (nh == 1 && nd == 1 && ns == 1 ? 0 : SOF_TPLG_ENOPIPE);
}

int
sof_tplg_parse(const uint8_t *buf, uint32_t len, const char *pcm,
    sof_tplg_pipe_t *tp)
{
	char capname[SOF_TPLG_NAME];
	uint8_t *z = (uint8_t *)tp;
	uint32_t i;
	int r;

	for (i = 0; i < sizeof (*tp); i++)
		z[i] = 0;

	/* The PCM, then the host widget its capture caps name. */
	if ((r = scan_pcm(buf, len, pcm, tp, capname)) != 0)
		return (r);
	r = scan_widgets(buf, len, capname, &tp->pipeline_id, NULL);
	if (r != 0)
		return (r);

	/* Everything in that pipeline: widgets, routes, then the DAI link. */
	if ((r = scan_widgets(buf, len, NULL, NULL, tp)) != 0)
		return (r);
	if ((r = find_ends(tp)) != 0)
		return (r);
	if ((r = scan_routes(buf, len, tp)) != 0)
		return (r);
	if (tp->nroute == 0)
		return (SOF_TPLG_ENOPIPE);
	return (scan_link(buf, len, tp));
}
