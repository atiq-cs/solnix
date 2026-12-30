/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * audiohd_sof.h -- the Intel cAVS 2.5 (Tiger Lake, Alder Lake) audio DSP
 * inside audiohd: register layout and per-controller state for the Sound
 * Open Firmware (SOF, IPC3) DMIC capture path in audiohd_sof.c.
 *
 * The register offsets and bit names follow Linux's
 * sound/soc/sof/intel/hda.h, used under the BSD-3-Clause option of its
 * dual licence (GPL-2.0-only OR BSD-3-Clause).  Modified for solnix:
 * reduced to what one IPC3 DMIC pipeline on cAVS 2.5 needs.
 */

#ifndef	_AUDIOHD_SOF_H
#define	_AUDIOHD_SOF_H

#include <sys/types.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/audio/audio_driver.h>

/* PCI config space (hda.h PCI_TCSEL/PCI_CGCTL). */
#define	SOF_PCI_PGCTL			0x44
#define	SOF_PCI_PGCTL_ADSPPGD		(1U << 2)
#define	SOF_PCI_CGCTL			0x48
#define	SOF_PCI_CGCTL_ADSPDCGE		(1U << 1)

/* HDA BAR (BAR0) vendor-specific and capability registers. */
#define	SOF_HDA_LLCH			0x14
#define	SOF_HDA_INTCTL			0x20
#define	SOF_HDA_CAP_ID(c)		(((c) >> 16) & 0xfff)
#define	SOF_HDA_CAP_NEXT(c)		((c) & 0xffff)
#define	SOF_HDA_PP_CAP_ID		0x3
#define	SOF_HDA_SPIB_CAP_ID		0x4
#define	SOF_HDA_MAX_CAPS		10
#define	SOF_HDA_VS_EM2			0x1030
#define	SOF_HDA_VS_EM2_L1SEN		(1U << 13)
#define	SOF_HDA_VS_LTRP			0x1048
#define	SOF_HDA_VS_LTRP_GB_MASK		0x3f
#define	SOF_HDA_LTRP_GB_BOOT_US		95
#define	SOF_HDA_DPIB(i)			(0x1084 + 0x20 * (i))

/* Processing pipe capability (offsets from the PP cap in BAR0). */
#define	SOF_PP_PPCTL			0x04
#define	SOF_PP_PPCTL_GPROCEN		(1U << 30)
#define	SOF_PP_PPCTL_PIE		(1U << 31)

/* SPIB capability (offsets from the SPIB cap in BAR0). */
#define	SOF_SPIB_SPBFCCTL		0x04
#define	SOF_SPIB_SPIB(i)		(0x08 + 0x08 * (i))

/* Stream descriptor bits beyond audiohd.h's. */
#define	SOF_SD_CTL_INT_MASK		0x1c	/* DEIE | FEIE | IOCE */
#define	SOF_SD_CTL_TAG_SHIFT		20
#define	SOF_SD_CTL_TAG_MASK		(0xfU << SOF_SD_CTL_TAG_SHIFT)
#define	SOF_SD_STS_MASK			0x1c	/* DESE | FIFOE | BCIS */
#define	SOF_CL_STREAM_FORMAT		0x40	/* hda.h HDA_CL_STREAM_FORMAT */

/* DSP BAR (BAR4). */
#define	SOF_DSP_ADSPCS			0x04
#define	SOF_DSP_ADSPCS_CRST(m)		((m) << 0)
#define	SOF_DSP_ADSPCS_CSTALL(m)	((m) << 8)
#define	SOF_DSP_ADSPCS_SPA(m)		((m) << 16)
#define	SOF_DSP_ADSPCS_CPA(m)		((m) << 24)
#define	SOF_DSP_ADSPIC			0x08
#define	SOF_DSP_ADSPIS			0x0c

/* The cnl-style doorbell (CNL_DSP_IPC_BASE 0xc0). */
#define	SOF_IPC_HIPCTDR			0xc0	/* DSP to host: request */
#define	SOF_IPC_HIPCTDA			0xc4	/* host to DSP: done */
#define	SOF_IPC_HIPCTDD			0xc8
#define	SOF_IPC_HIPCIDR			0xd0	/* host to DSP: request */
#define	SOF_IPC_HIPCIDA			0xd4	/* DSP to host: done */
#define	SOF_IPC_HIPCIDD			0xd8
#define	SOF_IPC_BUSY			(1U << 31)
#define	SOF_IPC_DONE			(1U << 31)
#define	SOF_IPC_MSG_MASK		0x7fffffffU

/* ROM boot. */
#define	SOF_ROM_IPC_CONTROL		0x01000000U
#define	SOF_ROM_IPC_PURGE_FW		0x00004000U
#define	SOF_SRAM_WINDOW(x)		(0x80000 + (x) * 0x20000)
#define	SOF_SRAM_ROM_STATUS		SOF_SRAM_WINDOW(0)
#define	SOF_SRAM_ROM_ERROR		(SOF_SRAM_WINDOW(0) + 4)
#define	SOF_MBOX_UPLINK			0x81000	/* FW_READY lands here */
#define	SOF_FSR_STATE(x)		((x) & 0xffffff)
#define	SOF_FSR_INIT_DONE		0x1
#define	SOF_FSR_FW_ENTERED		0x5

/* Timeouts, in microseconds (hda.h). */
#define	SOF_POLL_US			500
#define	SOF_RESET_US			50000
#define	SOF_INIT_US			500000
#define	SOF_ROM_INIT_US			300000	/* tgl_chip_info */
#define	SOF_BASEFW_US			3000000
#define	SOF_IPC_US			500000

#define	SOF_CORE0			0x1	/* host-managed cores, TGL+ */
#define	SOF_FW_FILE			"sof-adl.ri"
#define	SOF_TPLG_FILE			"sof-hda-generic-2ch.tplg"
#define	SOF_FIRST_COMP_ID		100

/* One host DMA buffer with its BDL, all DDI DMA. */
typedef struct sof_dma {
	ddi_dma_handle_t	dmah;
	ddi_acc_handle_t	acch;
	caddr_t			kaddr;
	size_t			len;
} sof_dma_t;

typedef struct audiohd_sof {
	struct audiohd_state	*hda;
	dev_info_t		*dip;
	kmutex_t		lock;		/* doorbell, engine */

	caddr_t			dsp_base;	/* BAR4 */
	ddi_acc_handle_t	dsp_h;
	uint_t			pp;		/* PP cap offset in BAR0 */
	uint_t			spib;		/* SPIB cap offset, or 0 */

	/* the HDA streams the DSP borrows: index 0 = the first input SD */
	uint_t			cap_sd;		/* stream index for capture */
	uint_t			cl_sd;		/* stream index, loader */

	uint32_t		hostbox;	/* host to DSP mailbox, BAR4 */
	uint32_t		hostbox_size;
	uint32_t		dspbox;		/* DSP to host mailbox */
	uint32_t		dspbox_size;
	uint16_t		fw_major, fw_minor, fw_micro;
	uint32_t		fw_abi;

	uint8_t			*tplg;		/* the topology file */
	size_t			tplg_len;
	uint32_t		host_comp;	/* host comp id */
	uint32_t		sched_comp;

	/* the capture engine: a second audio device, one input engine */
	audio_dev_t		*adev;
	audio_engine_t		*engine;
	sof_dma_t		buf;		/* the sample ring */
	sof_dma_t		bdl;
	sof_dma_t		pgtbl;		/* the SOF host page table */
	unsigned		nframes;
	uint32_t		bufsize;
	uint32_t		lastpos;
	uint64_t		count;
	boolean_t		running;
	boolean_t		booted;
	boolean_t		touched;	/* gating, PPCTL, core */
} audiohd_sof_t;

struct audiohd_state;

/*
 * The audiohd entry points.  audiohd_sof_attach() returns DDI_SUCCESS
 * only when the DSP booted and the capture device registered; on any
 * failure it has undone everything it did, and audiohd carries on with
 * its plain HDA paths.  It is a no-op unless audiohd.conf sets
 * sof-enable=1.
 */
int audiohd_sof_attach(struct audiohd_state *);
int audiohd_sof_detach(struct audiohd_state *);
void audiohd_sof_quiesce(struct audiohd_state *);

#endif	/* _AUDIOHD_SOF_H */
