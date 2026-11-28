/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * audiohd_sof.c -- the built-in digital microphones of Intel cAVS 2.5
 * laptops (Tiger Lake, Alder Lake), through the audio DSP and Sound Open
 * Firmware, as a second capture-only audio device of audiohd.
 *
 * On these machines the PDM microphones hang off the DSP, not the HDA
 * codec, so plain HDA cannot record from them.  This file, run once from
 * audiohd_attach() when audiohd.conf sets sof-enable=1:
 *
 *  1. finds the DSP: the processing-pipe capability in BAR0 and BAR4;
 *  2. boots sof-adl.ri through the ROM's code loader (an HDA output
 *     stream borrowed for the copy, plus the ICCMAX capture stream);
 *  3. reads FW_READY, and the mailbox windows from the image's extended
 *     manifest or, failing that, from FW_READY's extended data;
 *  4. sends the IPC3 messages of the DMIC pipeline of
 *     sof-hda-generic-2ch.tplg, built by sof_tplg.c and sof_ipc3.c;
 *  5. registers an audio device with one input engine (2 ch, 48 kHz,
 *     S32_LE) on a decoupled HDA input stream the DSP fills.
 *
 * Any failure undoes what was done and leaves audiohd as it was.  The
 * doorbell is polled: audiohd has no interrupt handler, and the DSP's
 * interrupt enables (PPCTL.PIE, ADSPIC) stay off.
 *
 * The register sequences follow Linux's sound/soc/sof/intel/hda-dsp.c,
 * hda-loader.c, hda-stream.c, hda-ctrl.c, cnl.c, and tgl.c (Copyright
 * 2018-2020 Intel Corporation), used under the BSD-3-Clause option of
 * their dual licence; modified for solnix (polled, one pipeline, DDI
 * DMA).  The LatSOF-Audio macOS driver (MIT) showed that a minimal IPC3
 * DMIC driver beside a live HDA driver works, and that the DSP's DMA must
 * see real bus addresses (we use DDI DMA cookies throughout).
 */

#include <sys/types.h>
#include <sys/systm.h>
#include <sys/sysmacros.h>
#include <sys/note.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/cmn_err.h>
#include <sys/kmem.h>
#include <sys/pci.h>
#include <sys/firmload.h>
#include <sys/audio/audio_driver.h>
#include "audiohd.h"
#include "audiohd_sof.h"
#include "sof_tplg.h"
#include "sof_ipc3.h"
#include "sof_abi.h"

#define	SOF_DRV		"audiohd"
#define	SOF_PAGE	4096
#define	SOF_MAX_PAGES	64		/* capture ring and loader limit */
#define	SOF_CAP_FRAMES	4096		/* 85 ms at 48 kHz */
#define	SOF_CAP_PERIODS	4
#define	SOF_CAP_BPF	8		/* 2 ch x 4 bytes */
#define	SOF_CAP_FMT	0x0041		/* HDA SDxFMT: 48 kHz, 32 bit, 2 ch */
#define	SOF_BOOT_TRIES	3		/* hda.h HDA_FW_BOOT_ATTEMPTS */
#define	SOF_INST_OFF	100		/* audio_dev instance = dip's + this */
#define	SOF_PANIC_MAGIC	0x0dead000U	/* SOF_IPC_PANIC_MAGIC (ipc/trace.h) */
#define	SOF_PANIC_MASK	0x0ffff000U

/*
 * Register access: BAR0 through audiohd's mapping and handle (its macros
 * want a local named statep), BAR4 through ours.
 */
static uint32_t
hda_rd32(audiohd_sof_t *s, uint_t r)
{
	audiohd_state_t *statep = s->hda;

	return (AUDIOHD_REG_GET32(r));
}

static void
hda_wr32(audiohd_sof_t *s, uint_t r, uint32_t v)
{
	audiohd_state_t *statep = s->hda;

	AUDIOHD_REG_SET32(r, v);
}

static uint8_t
hda_rd8(audiohd_sof_t *s, uint_t r)
{
	audiohd_state_t *statep = s->hda;

	return (AUDIOHD_REG_GET8(r));
}

static void
hda_wr8(audiohd_sof_t *s, uint_t r, uint8_t v)
{
	audiohd_state_t *statep = s->hda;

	AUDIOHD_REG_SET8(r, v);
}

static void
hda_wr16(audiohd_sof_t *s, uint_t r, uint16_t v)
{
	audiohd_state_t *statep = s->hda;

	AUDIOHD_REG_SET16(r, v);
}

static void
hda_upd32(audiohd_sof_t *s, uint_t r, uint32_t mask, uint32_t v)
{
	hda_wr32(s, r, (hda_rd32(s, r) & ~mask) | (v & mask));
}

static uint32_t
dsp_rd32(audiohd_sof_t *s, uint_t r)
{
	return (ddi_get32(s->dsp_h, (uint32_t *)(void *)(s->dsp_base + r)));
}

static void
dsp_wr32(audiohd_sof_t *s, uint_t r, uint32_t v)
{
	ddi_put32(s->dsp_h, (uint32_t *)(void *)(s->dsp_base + r), v);
}

static void
dsp_upd32(audiohd_sof_t *s, uint_t r, uint32_t mask, uint32_t v)
{
	dsp_wr32(s, r, (dsp_rd32(s, r) & ~mask) | (v & mask));
}

/*
 * Poll a BAR4 (dsp) or BAR0 register until (reg & mask) == want, every
 * SOF_POLL_US, for at most us microseconds.  Returns 0, or ETIMEDOUT
 * with the last value in *last.
 */
static int
sof_poll(audiohd_sof_t *s, boolean_t dsp, uint_t r, uint32_t mask,
    uint32_t want, clock_t us, uint32_t *last)
{
	uint32_t v;
	clock_t waited;

	for (waited = 0; ; waited += SOF_POLL_US) {
		v = dsp ? dsp_rd32(s, r) : hda_rd32(s, r);
		if ((v & mask) == want)
			break;
		if (waited >= us) {
			if (last != NULL)
				*last = v;
			return (ETIMEDOUT);
		}
		drv_usecwait(SOF_POLL_US);
	}
	if (last != NULL)
		*last = v;
	return (0);
}

/* The ROM/firmware status word, for every error message. */
static uint32_t
sof_rom(audiohd_sof_t *s)
{
	return (dsp_rd32(s, SOF_SRAM_ROM_STATUS));
}

/* Poll the ROM status for a state code (FSR_STATE), us microseconds. */
static int
sof_poll_rom(audiohd_sof_t *s, uint32_t state, clock_t us)
{
	clock_t waited;

	for (waited = 0; waited < us; waited += SOF_POLL_US) {
		if (SOF_FSR_STATE(sof_rom(s)) == state)
			return (0);
		drv_usecwait(SOF_POLL_US);
	}
	return (SOF_FSR_STATE(sof_rom(s)) == state ? 0 : ETIMEDOUT);
}

static uint_t
sd_off(uint_t index)
{
	return (AUDIOHD_REG_SD_BASE + AUDIOHD_REG_SD_LEN * index);
}

/*
 * DDI DMA memory for the DSP: one physically contiguous, page-aligned
 * chunk below 4 GiB.  The SOF page table carries 20-bit page
 * frame numbers in a 32-bit field, so the capture ring and its table
 * must sit below 4 GiB; the loader buffers use the same attributes.
 */
static int
sof_dma_alloc(audiohd_sof_t *s, sof_dma_t *d, size_t len, uint_t dir)
{
	static ddi_device_acc_attr_t acc = {
		DDI_DEVICE_ATTR_V0, DDI_STRUCTURE_LE_ACC, DDI_STRICTORDER_ACC
	};
	ddi_dma_attr_t attr = {
		DMA_ATTR_V0, 0, 0xffffffffULL, 0xffffffffULL, SOF_PAGE, 0xfff,
		1, 0xffffffffULL, 0xffffffffULL, 1, 1, 0
	};
	size_t real;

	d->len = len;
	if (ddi_dma_alloc_handle(s->dip, &attr, DDI_DMA_SLEEP, NULL,
	    &d->dmah) != DDI_SUCCESS)
		return (ENOMEM);
	if (ddi_dma_mem_alloc(d->dmah, len, &acc, DDI_DMA_CONSISTENT,
	    DDI_DMA_SLEEP, NULL, &d->kaddr, &real, &d->acch) != DDI_SUCCESS) {
		ddi_dma_free_handle(&d->dmah);
		return (ENOMEM);
	}
	if (ddi_dma_addr_bind_handle(d->dmah, NULL, d->kaddr, real,
	    dir | DDI_DMA_CONSISTENT, DDI_DMA_SLEEP, NULL, NULL, NULL) !=
	    DDI_DMA_MAPPED) {
		ddi_dma_mem_free(&d->acch);
		ddi_dma_free_handle(&d->dmah);
		return (ENOMEM);
	}
	bzero(d->kaddr, real);
	return (0);
}

static uint64_t
sof_dma_addr(const sof_dma_t *d)
{
	return (ddi_dma_cookie_get(d->dmah, 0)->dmac_laddress);
}

static void
sof_dma_free(sof_dma_t *d)
{
	if (d->dmah == NULL)
		return;
	(void) ddi_dma_unbind_handle(d->dmah);
	ddi_dma_mem_free(&d->acch);
	ddi_dma_free_handle(&d->dmah);
	bzero(d, sizeof (*d));
}

/*
 * Fill bdl with nent entries covering buf's first len bytes.  Every entry
 * but the last is a multiple of 128 bytes, so each one starts aligned.
 */
static void
sof_bdl_fill(sof_dma_t *bdl, const sof_dma_t *buf, uint32_t len,
    uint_t nent, boolean_t ioc)
{
	sd_bdle_t *e = (sd_bdle_t *)(void *)bdl->kaddr;
	uint64_t addr = sof_dma_addr(buf);
	uint32_t chunk = (len / nent) & ~127U;
	uint_t i;

	for (i = 0; i < nent; i++, e++) {
		e->sbde_addr = addr + (uint64_t)i * chunk;
		e->sbde_len = (i == nent - 1) ? len - chunk * (nent - 1) :
		    chunk;
		e->sbde_ioc = ioc ? 1 : 0;
	}
	(void) ddi_dma_sync(bdl->dmah, 0, 0, DDI_DMA_SYNC_FORDEV);
}

/* Reset one stream descriptor (hda-stream.c hda_dsp_stream_reset()). */
static int
sof_sd_reset(audiohd_sof_t *s, uint_t idx)
{
	uint_t r = sd_off(idx);

	hda_wr8(s, r, hda_rd8(s, r) & ~(AUDIOHDR_SD_CTL_SRUN |
	    SOF_SD_CTL_INT_MASK));
	if (sof_poll(s, B_FALSE, r, AUDIOHDR_SD_CTL_SRUN, 0, 150000,
	    NULL) != 0)
		return (ETIMEDOUT);
	hda_wr8(s, r + AUDIOHD_SDREG_OFFSET_STS, SOF_SD_STS_MASK);
	hda_wr8(s, r, hda_rd8(s, r) | AUDIOHDR_SD_CTL_SRST);
	if (sof_poll(s, B_FALSE, r, AUDIOHDR_SD_CTL_SRST,
	    AUDIOHDR_SD_CTL_SRST, 150000, NULL) != 0)
		return (ETIMEDOUT);
	hda_wr8(s, r, hda_rd8(s, r) & ~AUDIOHDR_SD_CTL_SRST);
	drv_usecwait(3);
	if (sof_poll(s, B_FALSE, r, AUDIOHDR_SD_CTL_SRST, 0, 150000,
	    NULL) != 0)
		return (ETIMEDOUT);
	return (0);
}

/*
 * Program a stream descriptor for the DSP: decouple it (PPCTL bit), reset
 * it, and load the BDL, CBL, LVI, format and stream tag
 * (hda_dsp_stream_hw_params()).  It does not start the DMA.
 */
static int
sof_sd_setup(audiohd_sof_t *s, uint_t idx, uint_t tag, const sof_dma_t *bdl,
    uint32_t cbl, uint_t nent, uint16_t fmt)
{
	uint_t r = sd_off(idx);
	uint64_t ba = sof_dma_addr(bdl);

	hda_upd32(s, s->pp + SOF_PP_PPCTL, 1U << idx, 1U << idx);
	if (sof_sd_reset(s, idx) != 0)
		return (ETIMEDOUT);
	hda_upd32(s, r, SOF_SD_CTL_TAG_MASK, tag << SOF_SD_CTL_TAG_SHIFT);
	hda_wr32(s, r + AUDIOHD_SDREG_OFFSET_CBL, cbl);
	hda_wr16(s, r + AUDIOHD_SDREG_OFFSET_FORMAT, fmt);
	hda_wr16(s, r + AUDIOHD_SDREG_OFFSET_LVI, (uint16_t)(nent - 1));
	hda_wr32(s, r + AUDIOHD_SDREG_OFFSET_BDLPL, (uint32_t)ba);
	hda_wr32(s, r + AUDIOHD_SDREG_OFFSET_BDLPU, (uint32_t)(ba >> 32));
	return (0);
}

/* Stop a stream, clear its BDL and couple it back (hda_data_stream_cleanup). */
static void
sof_sd_release(audiohd_sof_t *s, uint_t idx)
{
	uint_t r = sd_off(idx);

	hda_wr8(s, r, hda_rd8(s, r) & ~(AUDIOHDR_SD_CTL_SRUN |
	    SOF_SD_CTL_INT_MASK));
	(void) sof_poll(s, B_FALSE, r, AUDIOHDR_SD_CTL_SRUN, 0, 150000, NULL);
	hda_wr8(s, r + AUDIOHD_SDREG_OFFSET_STS, SOF_SD_STS_MASK);
	hda_wr32(s, r + AUDIOHD_SDREG_OFFSET_BDLPL, 0);
	hda_wr32(s, r + AUDIOHD_SDREG_OFFSET_BDLPU, 0);
	hda_wr32(s, r, 0);
	hda_upd32(s, s->pp + SOF_PP_PPCTL, 1U << idx, 0);
}

static void
sof_sd_run(audiohd_sof_t *s, uint_t idx)
{
	uint_t r = sd_off(idx);

	hda_wr8(s, r, hda_rd8(s, r) | AUDIOHDR_SD_CTL_SRUN);
}

/* SPIB: the loader stream's software position = the image size. */
static void
sof_spib(audiohd_sof_t *s, uint_t idx, boolean_t on, uint32_t size)
{
	if (s->spib == 0)
		return;
	if (!on)
		hda_wr32(s, s->spib + SOF_SPIB_SPIB(idx), 0);
	hda_upd32(s, s->spib + SOF_SPIB_SPBFCCTL, 1U << idx,
	    on ? 1U << idx : 0);
	if (on)
		hda_wr32(s, s->spib + SOF_SPIB_SPIB(idx), size);
}

/*
 * Core 0 power and run (hda-dsp.c).  cAVS 2.5 hosts manage core 0 only;
 * the firmware powers the others.
 */
static int
sof_core_power_up(audiohd_sof_t *s)
{
	uint32_t cpa = SOF_DSP_ADSPCS_CPA(SOF_CORE0);

	dsp_upd32(s, SOF_DSP_ADSPCS, SOF_DSP_ADSPCS_SPA(SOF_CORE0),
	    SOF_DSP_ADSPCS_SPA(SOF_CORE0));
	return (sof_poll(s, B_TRUE, SOF_DSP_ADSPCS, cpa, cpa, SOF_RESET_US,
	    NULL));
}

static int
sof_core_run(audiohd_sof_t *s)
{
	uint32_t m = SOF_DSP_ADSPCS_CRST(SOF_CORE0);

	dsp_upd32(s, SOF_DSP_ADSPCS, m, 0);
	if (sof_poll(s, B_TRUE, SOF_DSP_ADSPCS, m, 0, SOF_RESET_US,
	    NULL) != 0)
		return (ETIMEDOUT);
	dsp_upd32(s, SOF_DSP_ADSPCS, SOF_DSP_ADSPCS_CSTALL(SOF_CORE0), 0);
	return (0);
}

/* Stall, reset and power down core 0 (hda_dsp_core_reset_power_down). */
static void
sof_core_off(audiohd_sof_t *s)
{
	uint32_t m = SOF_DSP_ADSPCS_CRST(SOF_CORE0);

	dsp_upd32(s, SOF_DSP_ADSPCS, SOF_DSP_ADSPCS_CSTALL(SOF_CORE0),
	    SOF_DSP_ADSPCS_CSTALL(SOF_CORE0));
	dsp_upd32(s, SOF_DSP_ADSPCS, m, m);
	(void) sof_poll(s, B_TRUE, SOF_DSP_ADSPCS, m, m, SOF_RESET_US, NULL);
	dsp_upd32(s, SOF_DSP_ADSPCS, SOF_DSP_ADSPCS_SPA(SOF_CORE0), 0);
	(void) sof_poll(s, B_TRUE, SOF_DSP_ADSPCS,
	    SOF_DSP_ADSPCS_CPA(SOF_CORE0), 0, SOF_RESET_US, NULL);
}

/*
 * DSP clock and power gating: off for the boot, on again once the
 * firmware runs (hda_dsp_ctrl_clock_power_gating()).
 */
static void
sof_gating(audiohd_sof_t *s, boolean_t enable)
{
	ddi_acc_handle_t pci = s->hda->hda_pci_handle;
	uint32_t cg, pg;

	cg = pci_config_get32(pci, SOF_PCI_CGCTL);
	cg &= ~SOF_PCI_CGCTL_ADSPDCGE;
	if (enable)
		cg |= SOF_PCI_CGCTL_ADSPDCGE;
	pci_config_put32(pci, SOF_PCI_CGCTL, cg);
	hda_upd32(s, SOF_HDA_VS_EM2, SOF_HDA_VS_EM2_L1SEN,
	    enable ? SOF_HDA_VS_EM2_L1SEN : 0);
	pg = pci_config_get32(pci, SOF_PCI_PGCTL);
	pg &= ~SOF_PCI_PGCTL_ADSPPGD;
	if (!enable)
		pg |= SOF_PCI_PGCTL_ADSPPGD;
	pci_config_put32(pci, SOF_PCI_PGCTL, pg);
}

/*
 * One ROM handshake (cl_dsp_init()): power core 0, tell the ROM which
 * stream carries the image (PURGE_FW, tag - 1), run the core, and wait for
 * the ROM's ack and INIT_DONE.  On failure core 0 is off again.
 */
static int
sof_rom_init(audiohd_sof_t *s, uint_t tag)
{
	uint32_t v;

	if (sof_core_power_up(s) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: core 0 power-up timed out "
		    "(ADSPCS 0x%x)", dsp_rd32(s, SOF_DSP_ADSPCS));
		return (EIO);
	}
	dsp_wr32(s, SOF_IPC_HIPCIDR, SOF_IPC_BUSY | SOF_ROM_IPC_CONTROL |
	    SOF_ROM_IPC_PURGE_FW | ((tag - 1) << 9));
	if (sof_core_run(s) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: core 0 run timed out "
		    "(ADSPCS 0x%x)", dsp_rd32(s, SOF_DSP_ADSPCS));
		goto fail;
	}
	if (sof_poll(s, B_TRUE, SOF_IPC_HIPCIDA, SOF_IPC_DONE, SOF_IPC_DONE,
	    SOF_INIT_US, &v) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: no ROM ack (HIPCIDA 0x%x, "
		    "rom 0x%x)", v, sof_rom(s));
		goto fail;
	}
	dsp_upd32(s, SOF_IPC_HIPCIDA, SOF_IPC_DONE, SOF_IPC_DONE);
	if (sof_poll_rom(s, SOF_FSR_INIT_DONE, SOF_ROM_INIT_US) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: ROM not INIT_DONE (rom 0x%x, "
		    "error 0x%x)", sof_rom(s), dsp_rd32(s, SOF_SRAM_ROM_ERROR));
		goto fail;
	}
	return (0);
fail:
	sof_core_off(s);
	return (EIO);
}

/* The firmware copy (hda_cl_copy_fw()): run the loader DMA to FW_ENTERED. */
static int
sof_copy_fw(audiohd_sof_t *s, uint32_t size)
{
	sof_spib(s, s->cl_sd, B_TRUE, size);
	sof_sd_run(s, s->cl_sd);
	if (sof_poll_rom(s, SOF_FSR_FW_ENTERED, SOF_BASEFW_US) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: firmware not entered (rom "
		    "0x%x, error 0x%x, DPIB %u of %u)", sof_rom(s),
		    dsp_rd32(s, SOF_SRAM_ROM_ERROR),
		    hda_rd32(s, SOF_HDA_DPIB(s->cl_sd)), size);
		sof_core_off(s);
		return (EIO);
	}
	return (0);
}

/*
 * Read the firmware, take the mailbox windows from SOF's extended manifest
 * (the "XMan" header, ipc3-loader.c sof_ipc3_fw_parse_ext_man()), strip
 * the manifest (ipc3_fw_ext_man_size()), and boot the rest.  The ICCMAX
 * capture stream is set up first and released after, as tgl.c's
 * hda_dsp_cl_boot_firmware_iccmax() does, with the LTR guard band at
 * 95 us during the boot.
 */
static int
sof_boot(audiohd_sof_t *s)
{
	sof_dma_t fw = { 0 }, fwbdl = { 0 }, ic = { 0 }, icbdl = { 0 };
	sof_ipc3_box_t up, down;
	firmware_handle_t fh;
	uint8_t *img = NULL, gb;
	size_t len = 0;
	uint32_t skip = 0, size, magic, full;
	uint_t ic_sd = s->cap_sd + 1, try;
	int rv = EIO;

	if (firmware_open(SOF_DRV, SOF_FW_FILE, &fh) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: no firmware/%s/%s", SOF_DRV,
		    SOF_FW_FILE);
		return (ENOENT);
	}
	len = (size_t)firmware_get_size(fh);
	if (len < 64 || len > SOF_MAX_PAGES * SOF_PAGE * 4) {
		(void) firmware_close(fh);
		dev_err(s->dip, CE_WARN, "!sof: %s: bad size %lu", SOF_FW_FILE,
		    (ulong_t)len);
		return (EINVAL);
	}
	img = kmem_alloc(len, KM_SLEEP);
	if (firmware_read(fh, 0, img, len) != 0) {
		(void) firmware_close(fh);
		dev_err(s->dip, CE_WARN, "!sof: %s: read failed", SOF_FW_FILE);
		goto out;
	}
	(void) firmware_close(fh);
	/* SOF 2.x cAVS firmware puts the windows only here, not in FW_READY. */
	switch (sof_ipc3_ext_man_windows(img, (uint32_t)len, &up, &down)) {
	case 0:
		s->dspbox = SOF_SRAM_WINDOW(up.id) + up.off;
		s->dspbox_size = up.size;
		s->hostbox = SOF_SRAM_WINDOW(down.id) + down.off;
		s->hostbox_size = down.size;
		break;
	case SOF_IPC3_ENOENT:
		break;
	default:
		dev_err(s->dip, CE_WARN, "!sof: %s: bad extended manifest",
		    SOF_FW_FILE);
		goto out;
	}
	bcopy(img, &magic, sizeof (magic));
	bcopy(img + 4, &full, sizeof (full));
	if (magic == SOF_IPC3_XMAN_MAGIC) {
		if (full >= len) {
			dev_err(s->dip, CE_WARN, "!sof: %s: bad manifest size",
			    SOF_FW_FILE);
			goto out;
		}
		skip = full;
	}
	size = (uint32_t)(len - skip);

	if (sof_dma_alloc(s, &fw, size, DDI_DMA_WRITE) != 0 ||
	    sof_dma_alloc(s, &fwbdl, SOF_PAGE, DDI_DMA_WRITE) != 0 ||
	    sof_dma_alloc(s, &ic, SOF_PAGE, DDI_DMA_READ) != 0 ||
	    sof_dma_alloc(s, &icbdl, SOF_PAGE, DDI_DMA_WRITE) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: no DMA memory for the loader");
		goto out;
	}
	bcopy(img + skip, fw.kaddr, size);
	(void) ddi_dma_sync(fw.dmah, 0, 0, DDI_DMA_SYNC_FORDEV);
	sof_bdl_fill(&fwbdl, &fw, size, 2, B_FALSE);
	sof_bdl_fill(&icbdl, &ic, SOF_PAGE, 2, B_FALSE);

	gb = hda_rd8(s, SOF_HDA_VS_LTRP) & SOF_HDA_VS_LTRP_GB_MASK;
	if (sof_sd_setup(s, ic_sd, ic_sd + 1, &icbdl, SOF_PAGE, 2,
	    SOF_CL_STREAM_FORMAT) != 0 ||
	    sof_sd_setup(s, s->cl_sd, s->cl_sd + 1 - s->hda->hda_input_streams,
	    &fwbdl, size, 2, SOF_CL_STREAM_FORMAT) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: loader stream reset timed out");
		goto release;
	}
	hda_wr8(s, SOF_HDA_VS_LTRP, (hda_rd8(s, SOF_HDA_VS_LTRP) &
	    ~SOF_HDA_VS_LTRP_GB_MASK) | SOF_HDA_LTRP_GB_BOOT_US);
	sof_sd_run(s, ic_sd);

	for (try = 1; try <= SOF_BOOT_TRIES; try++) {
		if (sof_rom_init(s, s->cl_sd + 1 -
		    (uint_t)s->hda->hda_input_streams) == 0)
			break;
		dev_err(s->dip, CE_NOTE, "!sof: ROM init attempt %u of %u "
		    "failed", try, SOF_BOOT_TRIES);
	}
	if (try <= SOF_BOOT_TRIES && sof_copy_fw(s, size) == 0)
		rv = 0;
release:
	sof_spib(s, s->cl_sd, B_FALSE, 0);
	sof_sd_release(s, s->cl_sd);
	sof_sd_release(s, ic_sd);
	hda_wr8(s, SOF_HDA_VS_LTRP, (hda_rd8(s, SOF_HDA_VS_LTRP) &
	    ~SOF_HDA_VS_LTRP_GB_MASK) | gb);
out:
	sof_dma_free(&icbdl);
	sof_dma_free(&ic);
	sof_dma_free(&fwbdl);
	sof_dma_free(&fw);
	kmem_free(img, len);
	return (rv);
}

/*
 * The cnl-style doorbell, polled (cnl.c cnl_ipc_send_msg(),
 * cnl_ipc_irq_thread(), cnl_ipc_host_done(), cnl_ipc_dsp_done()).
 */

/* Copy len bytes to or from BAR4 SRAM, 32 bits at a time. */
static void
sof_mbox_write(audiohd_sof_t *s, uint32_t off, const void *buf, uint32_t len)
{
	const uint8_t *b = buf;
	uint32_t i, w;

	for (i = 0; i < len; i += 4) {
		w = 0;
		bcopy(b + i, &w, MIN(4, len - i));
		dsp_wr32(s, off + i, w);
	}
}

static void
sof_mbox_read(audiohd_sof_t *s, uint32_t off, void *buf, uint32_t len)
{
	uint8_t *b = buf;
	uint32_t i, w;

	for (i = 0; i < len; i += 4) {
		w = dsp_rd32(s, off + i);
		bcopy(&w, b + i, MIN(4, len - i));
	}
}

/*
 * Answer a message the DSP started (HIPCTDR.BUSY): we take none of them
 * (position, trace and log notifications), so log a panic and ack.
 */
static void
sof_ipc_drain(audiohd_sof_t *s)
{
	uint32_t tdr = dsp_rd32(s, SOF_IPC_HIPCTDR);

	if ((tdr & SOF_IPC_BUSY) == 0)
		return;
	if ((tdr & SOF_PANIC_MASK) == SOF_PANIC_MAGIC)
		dev_err(s->dip, CE_WARN, "!sof: DSP panic 0x%x (HIPCTDD 0x%x)",
		    tdr, dsp_rd32(s, SOF_IPC_HIPCTDD));
	dsp_upd32(s, SOF_IPC_HIPCTDR, SOF_IPC_BUSY, SOF_IPC_BUSY);
	dsp_upd32(s, SOF_IPC_HIPCTDA, SOF_IPC_DONE, SOF_IPC_DONE);
}

/*
 * Send one IPC3 message and wait for its reply.  Returns 0 when the reply
 * says 0; EIO with *err set when the DSP answered an error; ETIMEDOUT.
 * NB: called with s->lock held, and never from interrupt context.
 */
static int
sof_ipc(audiohd_sof_t *s, const uint8_t *msg, uint32_t len, int32_t *err)
{
	uint8_t reply[SOF_IPC3_MSG_MAX];
	uint32_t v, hdr[2];

	*err = 0;
	if (len > s->hostbox_size || len > SOF_IPC3_MSG_MAX)
		return (EINVAL);
	sof_ipc_drain(s);
	if (dsp_rd32(s, SOF_IPC_HIPCIDR) & SOF_IPC_BUSY)
		return (EBUSY);
	sof_mbox_write(s, s->hostbox, msg, len);
	dsp_wr32(s, SOF_IPC_HIPCIDR, SOF_IPC_BUSY);
	if (sof_poll(s, B_TRUE, SOF_IPC_HIPCIDA, SOF_IPC_DONE, SOF_IPC_DONE,
	    SOF_IPC_US, &v) != 0) {
		bcopy(msg, hdr, sizeof (hdr));
		dev_err(s->dip, CE_WARN, "!sof: IPC 0x%x: no reply (HIPCIDR "
		    "0x%x, rom 0x%x)", hdr[1], dsp_rd32(s, SOF_IPC_HIPCIDR),
		    sof_rom(s));
		return (ETIMEDOUT);
	}
	sof_mbox_read(s, s->hostbox, reply, sizeof (struct sof_ipc_reply));
	dsp_upd32(s, SOF_IPC_HIPCIDA, SOF_IPC_DONE, SOF_IPC_DONE);
	if (sof_ipc3_reply_error(reply, sizeof (reply), err) != 0)
		return (EIO);
	return (*err == 0 ? 0 : EIO);
}

/*
 * Wait for FW_READY in the uplink mailbox (ipc3.c ipc3_fw_ready()) and
 * check the ABI.  The mailboxes are the extended manifest's (sof_boot());
 * windows in FW_READY's extended data stand in for them when the image
 * had none, and are only reported when they differ, as Linux does
 * (ipc3.c sof_ipc3_get_ext_windows(), whose error ipc3_fw_ready() drops).
 */
static int
sof_fw_ready(audiohd_sof_t *s)
{
	uint8_t *buf;
	sof_ipc3_ready_t rd;
	sof_ipc3_box_t up, down;
	uint32_t v, dspbox, hostbox;
	int rv = EINVAL;

	if (sof_poll(s, B_TRUE, SOF_IPC_HIPCTDR, SOF_IPC_BUSY, SOF_IPC_BUSY,
	    SOF_BASEFW_US, &v) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: no FW_READY (HIPCTDR 0x%x, rom "
		    "0x%x)", v, sof_rom(s));
		return (ETIMEDOUT);
	}
	buf = kmem_zalloc(SOF_PAGE, KM_SLEEP);
	sof_mbox_read(s, SOF_MBOX_UPLINK, buf, SOF_PAGE);
	dsp_upd32(s, SOF_IPC_HIPCTDR, SOF_IPC_BUSY, SOF_IPC_BUSY);
	dsp_upd32(s, SOF_IPC_HIPCTDA, SOF_IPC_DONE, SOF_IPC_DONE);
	bzero(&rd, sizeof (rd));
	if (sof_ipc3_fw_ready(buf, SOF_PAGE, &rd) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: bad FW_READY (cmd 0x%x, abi "
		    "0x%x; want ABI %u.x)", ((uint32_t *)(void *)buf)[1],
		    rd.abi, SOF_ABI_MAJOR);
		goto out;
	}
	if (sof_ipc3_ext_windows(buf + sizeof (struct sof_ipc_fw_ready),
	    SOF_PAGE - sizeof (struct sof_ipc_fw_ready), &up, &down) == 0) {
		dspbox = SOF_SRAM_WINDOW(up.id) + up.off;
		hostbox = SOF_SRAM_WINDOW(down.id) + down.off;
		if (s->hostbox_size == 0) {
			s->dspbox = dspbox;
			s->dspbox_size = up.size;
			s->hostbox = hostbox;
			s->hostbox_size = down.size;
		} else if (dspbox != s->dspbox || up.size != s->dspbox_size ||
		    hostbox != s->hostbox || down.size != s->hostbox_size) {
			dev_err(s->dip, CE_WARN, "!sof: FW_READY mailbox "
			    "windows differ from the extended manifest's; "
			    "using the manifest's");
		}
	} else if (s->hostbox_size == 0) {
		dev_err(s->dip, CE_WARN, "!sof: no mailbox windows in the "
		    "extended manifest or FW_READY");
		goto out;
	}
	s->fw_major = rd.major;
	s->fw_minor = rd.minor;
	s->fw_micro = rd.micro;
	s->fw_abi = rd.abi;
	rv = 0;
out:
	kmem_free(buf, SOF_PAGE);
	return (rv);
}

/*
 * Read the topology, build the DMIC pipeline's IPC3 messages, and send
 * them in order.  The firmware rejects a pipeline it cannot build; the
 * first error stops us and names the message.
 */
static int
sof_pipeline(audiohd_sof_t *s)
{
	firmware_handle_t fh;
	sof_tplg_pipe_t *tp = NULL;
	sof_ipc3_seq_t *seq = NULL;
	uint8_t *t = NULL;
	size_t len = 0;
	uint32_t i, cmd;
	int32_t err;
	int r, rv = EIO;

	if (firmware_open(SOF_DRV, SOF_TPLG_FILE, &fh) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: no firmware/%s/%s", SOF_DRV,
		    SOF_TPLG_FILE);
		return (ENOENT);
	}
	len = (size_t)firmware_get_size(fh);
	if (len == 0 || len > 1024 * 1024) {
		(void) firmware_close(fh);
		return (EINVAL);
	}
	t = kmem_alloc(len, KM_SLEEP);
	r = firmware_read(fh, 0, t, len);
	(void) firmware_close(fh);
	if (r != 0)
		goto out;

	tp = kmem_zalloc(sizeof (*tp), KM_SLEEP);
	seq = kmem_zalloc(sizeof (*seq), KM_SLEEP);
	if ((r = sof_tplg_parse(t, (uint32_t)len, "DMIC", tp)) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: %s: no DMIC pipeline (%d)",
		    SOF_TPLG_FILE, r);
		goto out;
	}
	if ((r = sof_ipc3_pipeline(tp, SOF_FIRST_COMP_ID, seq)) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: %s: IPC3 build failed (%d)",
		    SOF_TPLG_FILE, r);
		goto out;
	}
	for (i = 0; i < seq->n; i++) {
		if (sof_ipc(s, seq->msg[i], seq->len[i], &err) != 0) {
			bcopy(seq->msg[i] + 4, &cmd, sizeof (cmd));
			dev_err(s->dip, CE_WARN, "!sof: pipeline message %u of "
			    "%u (cmd 0x%x) failed: error %d", i + 1, seq->n,
			    cmd, err);
			goto out;
		}
	}
	s->host_comp = seq->host_id;
	s->sched_comp = seq->sched_id;
	dev_err(s->dip, CE_NOTE, "!sof: DMIC pipeline %u up: %u messages, host "
	    "comp %u", tp->pipeline_id, seq->n, s->host_comp);
	rv = 0;
out:
	if (seq != NULL)
		kmem_free(seq, sizeof (*seq));
	if (tp != NULL)
		kmem_free(tp, sizeof (*tp));
	kmem_free(t, len);
	return (rv);
}

static int
sof_cmd(audiohd_sof_t *s, uint32_t cmd)
{
	uint8_t m[SOF_IPC3_MSG_MAX];
	int32_t err;
	int n;

	n = sof_ipc3_comp_cmd(cmd, s->host_comp, m, sizeof (m));
	if (n < 0)
		return (EINVAL);
	if (sof_ipc(s, m, (uint32_t)n, &err) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: stream cmd 0x%x: error %d", cmd,
		    err);
		return (EIO);
	}
	return (0);
}

/*
 * The capture engine.  The ring is SOF_CAP_FRAMES of 2 x S32_LE in
 * SOF_CAP_PERIODS BDL entries on input stream cap_sd, tag cap_sd + 1.
 * start: program the stream, PCM_PARAMS with the page table, start the
 * host DMA, then TRIG_START (IPC3's order, pcm.c sof_pcm_trigger()).
 * stop: TRIG_STOP, stop the DMA, PCM_FREE.  The position is the stream's
 * DPIB, which the DSP side of the DMA advances.
 */
static int
sof_eng_open(void *arg, int flag, uint_t *nframes, caddr_t *bufp)
{
	audiohd_sof_t *s = arg;

	_NOTE(ARGUNUSED(flag));
	mutex_enter(&s->lock);
	s->count = 0;
	s->lastpos = 0;
	*nframes = s->nframes;
	*bufp = s->buf.kaddr;
	mutex_exit(&s->lock);
	return (0);
}

static void
sof_eng_close(void *arg)
{
	_NOTE(ARGUNUSED(arg));
}

static int
sof_eng_start(void *arg)
{
	audiohd_sof_t *s = arg;
	uint8_t m[SOF_IPC3_MSG_MAX];
	sof_ipc3_pcm_t p;
	int32_t err = 0;
	int n, rv = EIO;

	mutex_enter(&s->lock);
	if (sof_sd_setup(s, s->cap_sd, s->cap_sd + 1, &s->bdl, s->bufsize,
	    SOF_CAP_PERIODS, SOF_CAP_FMT) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: capture stream reset timed "
		    "out");
		goto out;
	}
	bzero(&p, sizeof (p));
	p.comp_id = s->host_comp;
	p.stream_tag = s->cap_sd + 1;
	p.page_table = (uint32_t)sof_dma_addr(&s->pgtbl);
	p.pages = s->bufsize / SOF_PAGE;
	p.bytes = s->bufsize;
	p.period_bytes = s->bufsize / SOF_CAP_PERIODS;
	p.rate = 48000;
	p.channels = 2;
	p.sample_bits = 32;
	if ((n = sof_ipc3_pcm_params(&p, m, sizeof (m))) < 0 ||
	    sof_ipc(s, m, (uint32_t)n, &err) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: PCM_PARAMS failed: error %d",
		    err);
		sof_sd_release(s, s->cap_sd);
		goto out;
	}
	s->lastpos = 0;
	sof_sd_run(s, s->cap_sd);
	if (sof_cmd(s, SOF_IPC_GLB_STREAM_MSG | SOF_IPC_STREAM_TRIG_START) !=
	    0) {
		sof_sd_release(s, s->cap_sd);
		(void) sof_cmd(s, SOF_IPC_GLB_STREAM_MSG |
		    SOF_IPC_STREAM_PCM_FREE);
		goto out;
	}
	s->running = B_TRUE;
	rv = 0;
out:
	mutex_exit(&s->lock);
	return (rv);
}

static void
sof_eng_stop(void *arg)
{
	audiohd_sof_t *s = arg;

	mutex_enter(&s->lock);
	if (s->running) {
		(void) sof_cmd(s, SOF_IPC_GLB_STREAM_MSG |
		    SOF_IPC_STREAM_TRIG_STOP);
		sof_sd_release(s, s->cap_sd);
		(void) sof_cmd(s, SOF_IPC_GLB_STREAM_MSG |
		    SOF_IPC_STREAM_PCM_FREE);
		s->running = B_FALSE;
	}
	mutex_exit(&s->lock);
}

static uint64_t
sof_eng_count(void *arg)
{
	audiohd_sof_t *s = arg;
	uint32_t pos;
	uint64_t v;

	mutex_enter(&s->lock);
	if (s->running) {
		pos = hda_rd32(s, SOF_HDA_DPIB(s->cap_sd));
		if (pos < s->bufsize) {
			pos /= SOF_CAP_BPF;
			if (pos >= s->lastpos)
				s->count += pos - s->lastpos;
			else
				s->count += pos + s->nframes - s->lastpos;
			s->lastpos = pos;
		}
	}
	v = s->count;
	mutex_exit(&s->lock);
	return (v);
}

static int
sof_eng_format(void *arg)
{
	_NOTE(ARGUNUSED(arg));
	return (AUDIO_FORMAT_S32_LE);
}

static int
sof_eng_channels(void *arg)
{
	_NOTE(ARGUNUSED(arg));
	return (2);
}

static int
sof_eng_rate(void *arg)
{
	_NOTE(ARGUNUSED(arg));
	return (48000);
}

static void
sof_eng_sync(void *arg, uint_t nframes)
{
	audiohd_sof_t *s = arg;

	_NOTE(ARGUNUSED(nframes));
	(void) ddi_dma_sync(s->buf.dmah, 0, 0, DDI_DMA_SYNC_FORKERNEL);
}

static audio_engine_ops_t sof_engine_ops = {
	AUDIO_ENGINE_VERSION,
	sof_eng_open,
	sof_eng_close,
	sof_eng_start,
	sof_eng_stop,
	sof_eng_count,
	sof_eng_format,
	sof_eng_channels,
	sof_eng_rate,
	sof_eng_sync,
	NULL,
	NULL,
	NULL
};

/*
 * Find the processing-pipe and SPIB capabilities on the HDA BAR's
 * capability list (hda-ctrl.c hda_dsp_ctrl_get_caps()).  Returns 0 when
 * the PP capability exists: the controller has a DSP.
 */
static int
sof_find_caps(audiohd_sof_t *s)
{
	uint32_t off, cap;
	uint_t n;

	off = SOF_HDA_CAP_NEXT(hda_rd32(s, SOF_HDA_LLCH));
	for (n = 0; off != 0 && n <= SOF_HDA_MAX_CAPS; n++) {
		cap = hda_rd32(s, off);
		if (cap == 0xffffffffU)
			break;
		if (SOF_HDA_CAP_ID(cap) == SOF_HDA_PP_CAP_ID)
			s->pp = off;
		else if (SOF_HDA_CAP_ID(cap) == SOF_HDA_SPIB_CAP_ID)
			s->spib = off;
		off = SOF_HDA_CAP_NEXT(cap);
	}
	return (s->pp != 0 ? 0 : ENODEV);
}

/* Map BAR4: the "reg" entry whose register number is PCI_CONF_BASE4. */
static int
sof_map_bar4(audiohd_sof_t *s)
{
	static ddi_device_acc_attr_t acc = {
		DDI_DEVICE_ATTR_V0, DDI_STRUCTURE_LE_ACC, DDI_STRICTORDER_ACC
	};
	pci_regspec_t *regs;
	uint_t nints, i, n;
	int rnum = -1;

	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, s->dip, DDI_PROP_DONTPASS,
	    "reg", (int **)&regs, &nints) != DDI_PROP_SUCCESS)
		return (ENODEV);
	n = nints * sizeof (int) / sizeof (pci_regspec_t);
	for (i = 0; i < n; i++) {
		if (PCI_REG_REG_G(regs[i].pci_phys_hi) == PCI_CONF_BASE4) {
			rnum = (int)i;
			break;
		}
	}
	ddi_prop_free(regs);
	if (rnum < 0)
		return (ENODEV);
	if (ddi_regs_map_setup(s->dip, rnum, &s->dsp_base, 0, 0, &acc,
	    &s->dsp_h) != DDI_SUCCESS)
		return (ENODEV);
	return (0);
}

/* The capture ring, its BDL and the SOF page table. */
static int
sof_alloc_capture(audiohd_sof_t *s)
{
	uint64_t pfn[SOF_MAX_PAGES], base;
	uint_t i, pages;

	s->nframes = SOF_CAP_FRAMES;
	s->bufsize = SOF_CAP_FRAMES * SOF_CAP_BPF;
	pages = s->bufsize / SOF_PAGE;
	if (sof_dma_alloc(s, &s->buf, s->bufsize, DDI_DMA_READ) != 0 ||
	    sof_dma_alloc(s, &s->bdl, SOF_PAGE, DDI_DMA_WRITE) != 0 ||
	    sof_dma_alloc(s, &s->pgtbl, SOF_PAGE, DDI_DMA_WRITE) != 0)
		return (ENOMEM);
	sof_bdl_fill(&s->bdl, &s->buf, s->bufsize, SOF_CAP_PERIODS, B_FALSE);
	base = sof_dma_addr(&s->buf);
	for (i = 0; i < pages; i++)
		pfn[i] = (base >> 12) + i;
	sof_ipc3_page_table(pfn, pages, (uint8_t *)s->pgtbl.kaddr);
	(void) ddi_dma_sync(s->pgtbl.dmah, 0, 0, DDI_DMA_SYNC_FORDEV);
	return (0);
}

/* The second audio device: "DMIC" with one input engine. */
static int
sof_register(audiohd_sof_t *s)
{
	char ver[32];

	s->adev = audio_dev_alloc(s->dip, ddi_get_instance(s->dip) +
	    SOF_INST_OFF);
	if (s->adev == NULL)
		return (ENOMEM);
	audio_dev_set_description(s->adev, "Intel DSP digital microphones");
	(void) snprintf(ver, sizeof (ver), "SOF %u.%u.%u", s->fw_major,
	    s->fw_minor, s->fw_micro);
	audio_dev_set_version(s->adev, ver);
	s->engine = audio_engine_alloc(&sof_engine_ops, ENGINE_INPUT_CAP);
	if (s->engine == NULL)
		return (ENOMEM);
	audio_engine_set_private(s->engine, s);
	audio_dev_add_engine(s->adev, s->engine);
	if (audio_dev_register(s->adev) != DDI_SUCCESS)
		return (EIO);
	return (0);
}

/* Undo whatever sof_start() did, in reverse.  Safe on a partial start. */
static void
sof_teardown(audiohd_sof_t *s)
{
	if (s->engine != NULL) {
		audio_dev_remove_engine(s->adev, s->engine);
		audio_engine_free(s->engine);
		s->engine = NULL;
	}
	if (s->adev != NULL) {
		audio_dev_free(s->adev);
		s->adev = NULL;
	}
	sof_dma_free(&s->pgtbl);
	sof_dma_free(&s->bdl);
	sof_dma_free(&s->buf);
	if (s->dsp_base != NULL) {
		if (s->touched)
			sof_core_off(s);
		ddi_regs_map_free(&s->dsp_h);
		s->dsp_base = NULL;
	}
	/* Only a controller we touched gets its gating and PPCTL back. */
	if (s->touched) {
		hda_upd32(s, s->pp + SOF_PP_PPCTL, SOF_PP_PPCTL_GPROCEN, 0);
		sof_gating(s, B_TRUE);
		s->touched = B_FALSE;
	}
	s->booted = B_FALSE;
}

/*
 * Boot the DSP and bring up the pipeline.  The streams it borrows are
 * the second and third input descriptors (capture, ICCMAX) and the second
 * output descriptor (loader): audiohd uses the first of each.
 */
static int
sof_start(audiohd_sof_t *s)
{
	audiohd_state_t *hda = s->hda;

	if (sof_find_caps(s) != 0) {
		dev_err(s->dip, CE_NOTE, "!sof: no processing-pipe capability: "
		    "no audio DSP here");
		return (ENODEV);
	}
	if (hda->hda_input_streams < 3 || hda->hda_output_streams < 2) {
		dev_err(s->dip, CE_NOTE, "!sof: %d input / %d output streams: "
		    "too few for the DSP", hda->hda_input_streams,
		    hda->hda_output_streams);
		return (ENODEV);
	}
	s->cap_sd = 1;
	s->cl_sd = (uint_t)hda->hda_input_streams + 1;
	if (sof_map_bar4(s) != 0) {
		dev_err(s->dip, CE_NOTE, "!sof: no BAR4: no audio DSP here");
		return (ENODEV);
	}
	if (dsp_rd32(s, SOF_DSP_ADSPCS) == 0xffffffffU) {
		dev_err(s->dip, CE_NOTE, "!sof: BAR4 reads all ones");
		return (ENODEV);
	}
	s->touched = B_TRUE;
	if (dsp_rd32(s, SOF_DSP_ADSPCS) & SOF_DSP_ADSPCS_CPA(SOF_CORE0))
		sof_core_off(s);
	sof_gating(s, B_FALSE);
	hda_upd32(s, s->pp + SOF_PP_PPCTL, SOF_PP_PPCTL_GPROCEN,
	    SOF_PP_PPCTL_GPROCEN);
	dev_err(s->dip, CE_NOTE, "!sof: DSP found: PP cap 0x%x, SPIB cap 0x%x, "
	    "ADSPCS 0x%x, rom 0x%x", s->pp, s->spib,
	    dsp_rd32(s, SOF_DSP_ADSPCS), sof_rom(s));
	if (sof_boot(s) != 0 || sof_fw_ready(s) != 0)
		return (EIO);
	s->booted = B_TRUE;
	sof_gating(s, B_TRUE);
	dev_err(s->dip, CE_NOTE, "!sof: firmware %u.%u.%u ABI 0x%x up: "
	    "hostbox 0x%x/%u dspbox 0x%x/%u", s->fw_major, s->fw_minor,
	    s->fw_micro, s->fw_abi, s->hostbox, s->hostbox_size, s->dspbox,
	    s->dspbox_size);
	if (sof_pipeline(s) != 0)
		return (EIO);
	if (sof_alloc_capture(s) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: no DMA memory for capture");
		return (ENOMEM);
	}
	if (sof_register(s) != 0) {
		dev_err(s->dip, CE_WARN, "!sof: audio device registration "
		    "failed");
		return (EIO);
	}
	return (0);
}

int
audiohd_sof_attach(audiohd_state_t *hda)
{
	audiohd_sof_t *s;

	if (ddi_prop_get_int(DDI_DEV_T_ANY, hda->hda_dip, DDI_PROP_DONTPASS,
	    "sof-enable", 0) != 1)
		return (DDI_SUCCESS);
	if ((hda->devid >> 16) != 0x8086) {
		dev_err(hda->hda_dip, CE_NOTE, "!sof: sof-enable=1 ignored: "
		    "not an Intel controller");
		return (DDI_SUCCESS);
	}
	s = kmem_zalloc(sizeof (*s), KM_SLEEP);
	s->hda = hda;
	s->dip = hda->hda_dip;
	mutex_init(&s->lock, NULL, MUTEX_DRIVER, NULL);
	/* No engine exists yet, so nothing else can reach s. */
	if (sof_start(s) != 0) {
		sof_teardown(s);
		mutex_destroy(&s->lock);
		kmem_free(s, sizeof (*s));
		dev_err(hda->hda_dip, CE_NOTE, "!sof: DSP path off; plain HDA "
		    "continues");
		return (DDI_FAILURE);
	}
	hda->hda_sof = s;
	dev_err(hda->hda_dip, CE_NOTE, "!sof: DMIC capture ready (audio "
	    "device instance %d)", ddi_get_instance(s->dip) + SOF_INST_OFF);
	return (DDI_SUCCESS);
}

/* Returns DDI_FAILURE while the capture device is open. */
int
audiohd_sof_detach(audiohd_state_t *hda)
{
	audiohd_sof_t *s = hda->hda_sof;

	if (s == NULL)
		return (DDI_SUCCESS);
	if (audio_dev_unregister(s->adev) != DDI_SUCCESS)
		return (DDI_FAILURE);
	sof_teardown(s);
	mutex_destroy(&s->lock);
	kmem_free(s, sizeof (*s));
	hda->hda_sof = NULL;
	return (DDI_SUCCESS);
}

/*
 * quiesce(9E) for fast reboot: stop the DSP's DMA and core.  No locks, no
 * IPC: the system is single-threaded here.
 */
void
audiohd_sof_quiesce(audiohd_state_t *hda)
{
	audiohd_sof_t *s = hda->hda_sof;

	if (s == NULL || s->dsp_base == NULL)
		return;
	hda_wr8(s, sd_off(s->cap_sd), 0);
	sof_core_off(s);
}
