/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * sof_tplg.h -- find one capture pipeline in an ALSA SoC topology file
 * (.tplg, ABI 5, as SOF ships them) and expose its widgets, routes, DAI
 * link and kcontrols to the IPC3 message builder (sof_ipc3.c).
 *
 * Plain C with no kernel or libc calls, so the same file builds into the
 * audiohd DSP path and into its userland test (sof_tplg_test.c).  The
 * parser keeps pointers into the caller's buffer: the buffer must outlive
 * the sof_tplg_pipe_t.  Every length in the file is checked against the
 * buffer before it is used, so a truncated or hostile file is refused, not
 * read past.
 *
 * The container layout comes from the public topology ABI (the byte
 * offsets below were derived from the shipped sof-hda-generic-2ch.tplg);
 * no Linux header is used.
 */
#ifndef	_SOF_TPLG_H
#define	_SOF_TPLG_H

#include <stdint.h>

#ifndef	NULL
#define	NULL	((void *)0)
#endif

#define	SOF_TPLG_NAME		44	/* SNDRV_CTL_ELEM_ID_NAME_MAXLEN */
#define	SOF_TPLG_MAX_WIDGETS	16	/* widgets in one pipeline */
#define	SOF_TPLG_MAX_ROUTES	16
#define	SOF_TPLG_MAX_KCTL	4	/* kcontrols on one widget */

/* DAPM widget types we act on (topology ABI widget ids) */
#define	SOF_TPLG_W_MIXER	3
#define	SOF_TPLG_W_PGA		4
#define	SOF_TPLG_W_AIF_IN	11
#define	SOF_TPLG_W_AIF_OUT	12
#define	SOF_TPLG_W_DAI_IN	13
#define	SOF_TPLG_W_DAI_OUT	14
#define	SOF_TPLG_W_BUFFER	16
#define	SOF_TPLG_W_SCHEDULER	17
#define	SOF_TPLG_W_EFFECT	18

/* kcontrol types */
#define	SOF_TPLG_CTL_MIXER	1
#define	SOF_TPLG_CTL_BYTES	2

/* Error returns (negative); 0 = success. */
#define	SOF_TPLG_EFORMAT	(-1)	/* bad magic, ABI, or a length overrun */
#define	SOF_TPLG_ENOPCM		(-2)	/* no capture PCM of that name */
#define	SOF_TPLG_ENOPIPE	(-3)	/* PCM found, its pipeline incomplete */
#define	SOF_TPLG_E2BIG		(-4)	/* more widgets/routes than we hold */

/* A run of vendor tuple arrays (a widget's or link's private data). */
typedef struct sof_tplg_priv {
	const uint8_t	*p;
	uint32_t	len;
} sof_tplg_priv_t;

typedef struct sof_tplg_kctl {
	char		name[SOF_TPLG_NAME];
	uint32_t	type;		/* SOF_TPLG_CTL_* */
	uint32_t	index;		/* per widget, per type, from 0 */
	uint32_t	min, max;	/* mixer steps */
	uint32_t	nch;		/* mixer channels */
	int32_t		tlv_min;	/* dB scale, dB x 100 */
	int32_t		tlv_step;	/* dB x 100 per step */
	uint32_t	tlv_mute;	/* step 0 is mute */
	uint8_t		has_tlv;
	sof_tplg_priv_t	data;		/* bytes control: SOF ABI header + blob */
} sof_tplg_kctl_t;

typedef struct sof_tplg_widget {
	char		name[SOF_TPLG_NAME];
	char		sname[SOF_TPLG_NAME];
	uint32_t	type;		/* SOF_TPLG_W_* */
	sof_tplg_priv_t	priv;
	uint32_t	nkctl;
	sof_tplg_kctl_t	kctl[SOF_TPLG_MAX_KCTL];
} sof_tplg_widget_t;

/* A graph edge: indices into sof_tplg_pipe_t.w[]; data flows source -> sink. */
typedef struct sof_tplg_route {
	uint8_t		source;
	uint8_t		sink;
} sof_tplg_route_t;

typedef struct sof_tplg_pipe {
	uint32_t	pcm_id;
	uint32_t	pipeline_id;	/* the widget block's index */
	uint32_t	rate_min, rate_max;	/* the PCM's capture caps */
	uint32_t	ch_min, ch_max;
	uint64_t	formats;	/* SNDRV_PCM_FMTBIT_* mask */
	uint32_t	host;		/* w[] index of the AIF widget */
	uint32_t	dai;		/* w[] index of the DAI widget */
	uint32_t	sched;		/* w[] index of the scheduler widget */
	uint32_t	nwidget;
	sof_tplg_widget_t w[SOF_TPLG_MAX_WIDGETS];
	uint32_t	nroute;
	sof_tplg_route_t r[SOF_TPLG_MAX_ROUTES];
	uint32_t	link_id;
	uint32_t	link_fmt;	/* hw_config[0].fmt */
	sof_tplg_priv_t	link_priv;	/* the DAI link's tuples */
} sof_tplg_pipe_t;

/*
 * Find the capture PCM named pcm (e.g., "DMIC") and its pipeline.  Fills
 * *tp and returns 0, or a SOF_TPLG_E* value.
 */
int sof_tplg_parse(const uint8_t *buf, uint32_t len, const char *pcm,
    sof_tplg_pipe_t *tp);

/*
 * Tuple lookups in a private-data run.  nth selects the nth occurrence of
 * token (from 0), for tokens that repeat (one set per PDM controller).
 * Each returns 0 when found, -1 when absent.
 */
int sof_tplg_word(const sof_tplg_priv_t *pr, uint32_t token, uint32_t nth,
    uint32_t *v);
int sof_tplg_str(const sof_tplg_priv_t *pr, uint32_t token,
    const char **s);
int sof_tplg_uuid(const sof_tplg_priv_t *pr, uint32_t token,
    const uint8_t **u);

/* Bounded string compare, as strncmp(a, b, SOF_TPLG_NAME) == 0. */
int sof_tplg_streq(const char *a, const char *b);

#endif	/* _SOF_TPLG_H */
