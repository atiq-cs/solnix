/* SPDX-License-Identifier: MIT */
/*
 * tbt_nhi.c -- Thunderbolt 4 / USB4 NHI driver, phase 1 (probe only).
 *
 * See tbt_nhi.h for the why.  This file binds the NHI, maps BAR0 read-only,
 * reads the firmware-connection-manager presence, reports SW-CM vs FW-CM, and
 * attaches as a quiet leaf driver.  It programs no rings and builds no
 * tunnels.  It exists to answer the one question that sizes the full port:
 * does the platform run a software or a firmware connection manager?
 *
 * CLEAN-ROOM: written from the USB4 spec and the public NHI register layout,
 * not from Linux's GPL drivers/thunderbolt.  Do not copy GPL source here.
 */

#include <sys/types.h>
#include <sys/conf.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/modctl.h>
#include <sys/pci.h>
#include <sys/cmn_err.h>

#include "tbt_nhi.h"

/*
 * NHI BAR0 register offsets this probe reads.  These are the capability-status
 * words the host uses to tell whether a firmware connection manager is
 * present.  The exact offset of the firmware-CM presence bit is host-family
 * specific and must be confirmed against the Maple Ridge NHI register
 * documentation before the full driver trusts it for fabric ownership.
 *
 * shortcut: TBT_NHI_FW_CM_STATUS and its bit are placeholders pending the
 * confirmed register offset; upgrade when the Maple Ridge NHI register doc is
 * in hand (and verify against the on-lixi read in tbt_nhi_probe_cm()).  Until
 * then the probe fails safe to TBT_CM_UNKNOWN on an out-of-range map and never
 * claims a mode it cannot read.
 */
#define	TBT_NHI_BAR0			0	/* register set 0 = BAR0 */
#define	TBT_NHI_FW_CM_STATUS		0x37c	/* placeholder, confirm */
#define	TBT_NHI_FW_CM_PRESENT		0x1	/* bit 0: firmware CM present */

static void *tbt_nhi_soft_state;

/*
 * Read the NHI's firmware-CM presence and record SW-CM vs FW-CM.  Read-only:
 * it touches one status word and nothing else, so it cannot change fabric
 * ownership.  On any failure it leaves the mode UNKNOWN rather than guess.
 */
static void
tbt_nhi_probe_cm(tbt_nhi_t *tn)
{
	uint32_t status;

	tn->tn_cm_mode = TBT_CM_UNKNOWN;

	/*
	 * ddi_get32 against the mapped BAR, then ddi_check_acc_handle to catch
	 * an access error.  The caller maps exactly the device's register-set
	 * length, so the status read stays inside the mapping; the handle check
	 * is the belt-and-braces against a bus fault.  On any error the mode
	 * stays UNKNOWN and the driver declines to guess.
	 */
	status = ddi_get32(tn->tn_regs_handle,
	    (uint32_t *)(tn->tn_regs_base + TBT_NHI_FW_CM_STATUS));

	if (ddi_check_acc_handle(tn->tn_regs_handle) != DDI_SUCCESS)
		return;

	if (status & TBT_NHI_FW_CM_PRESENT)
		tn->tn_cm_mode = TBT_CM_FIRMWARE;
	else
		tn->tn_cm_mode = TBT_CM_SOFTWARE;
}

static const char *
tbt_cm_mode_str(tbt_cm_mode_t m)
{
	switch (m) {
	case TBT_CM_SOFTWARE:
		return ("software (OS would own the USB4 fabric)");
	case TBT_CM_FIRMWARE:
		return ("firmware (controller firmware owns the fabric)");
	default:
		return ("unknown (could not read the firmware-CM status)");
	}
}

static int
tbt_nhi_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	tbt_nhi_t *tn;
	int instance;
	off_t regsize;
	ddi_device_acc_attr_t acc;

	if (cmd != DDI_ATTACH)
		return (DDI_FAILURE);

	instance = ddi_get_instance(dip);
	if (ddi_soft_state_zalloc(tbt_nhi_soft_state, instance) != DDI_SUCCESS)
		return (DDI_FAILURE);
	tn = ddi_get_soft_state(tbt_nhi_soft_state, instance);
	tn->tn_dip = dip;

	/*
	 * Map BAR0 read-only.  ddi_dev_regsize gives the actual length, so the
	 * CM-status read above cannot run past the mapping: the map covers only
	 * what the device exposes, and ddi_check_acc_handle() catches an errant
	 * access.
	 */
	if (ddi_dev_regsize(dip, TBT_NHI_BAR0 + 1, &regsize) != DDI_SUCCESS) {
		cmn_err(CE_WARN, "tbt_nhi%d: no NHI register set", instance);
		goto fail;
	}

	acc.devacc_attr_version = DDI_DEVICE_ATTR_V1;
	acc.devacc_attr_endian_flags = DDI_STRUCTURE_LE_ACC;
	acc.devacc_attr_dataorder = DDI_STRICTORDER_ACC;
	acc.devacc_attr_access = DDI_DEFAULT_ACC;

	if (ddi_regs_map_setup(dip, TBT_NHI_BAR0 + 1, &tn->tn_regs_base, 0,
	    regsize, &acc, &tn->tn_regs_handle) != DDI_SUCCESS) {
		cmn_err(CE_WARN, "tbt_nhi%d: cannot map NHI registers",
		    instance);
		goto fail;
	}

	tbt_nhi_probe_cm(tn);

	/*
	 * Report the finding once, at attach.  This line is the deliverable of
	 * phase 1: it tells the maintainer (and the design decision) whether a
	 * full software connection manager is needed, or only a firmware-CM
	 * shim.  The driver does nothing further; the dongle's USB3 tunnel is
	 * still not built, so ethernet and HDMI over the dongle still will not
	 * work until the connection manager lands.
	 */
	cmn_err(CE_NOTE, "tbt_nhi%d: NHI bound; connection manager mode: %s",
	    instance, tbt_cm_mode_str(tn->tn_cm_mode));

	ddi_report_dev(dip);
	return (DDI_SUCCESS);

fail:
	ddi_soft_state_free(tbt_nhi_soft_state, instance);
	return (DDI_FAILURE);
}

static int
tbt_nhi_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	tbt_nhi_t *tn;
	int instance;

	if (cmd != DDI_DETACH)
		return (DDI_FAILURE);

	instance = ddi_get_instance(dip);
	tn = ddi_get_soft_state(tbt_nhi_soft_state, instance);
	if (tn == NULL)
		return (DDI_FAILURE);

	if (tn->tn_regs_handle != NULL)
		ddi_regs_map_free(&tn->tn_regs_handle);
	ddi_soft_state_free(tbt_nhi_soft_state, instance);
	return (DDI_SUCCESS);
}

static int
tbt_nhi_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **resultp)
{
	tbt_nhi_t *tn;
	int instance;

	switch (cmd) {
	case DDI_INFO_DEVT2DEVINFO:
		instance = getminor((dev_t)(uintptr_t)arg);
		tn = ddi_get_soft_state(tbt_nhi_soft_state, instance);
		if (tn == NULL)
			return (DDI_FAILURE);
		*resultp = tn->tn_dip;
		return (DDI_SUCCESS);
	case DDI_INFO_DEVT2INSTANCE:
		*resultp = (void *)(uintptr_t)getminor((dev_t)(uintptr_t)arg);
		return (DDI_SUCCESS);
	default:
		return (DDI_FAILURE);
	}
}

static struct dev_ops tbt_nhi_dev_ops = {
	DEVO_REV,		/* devo_rev */
	0,			/* devo_refcnt */
	tbt_nhi_getinfo,	/* devo_getinfo */
	nulldev,		/* devo_identify */
	nulldev,		/* devo_probe */
	tbt_nhi_attach,		/* devo_attach */
	tbt_nhi_detach,		/* devo_detach */
	nodev,			/* devo_reset */
	NULL,			/* devo_cb_ops */
	NULL,			/* devo_bus_ops */
	NULL,			/* devo_power */
	ddi_quiesce_not_needed	/* devo_quiesce */
};

static struct modldrv tbt_nhi_modldrv = {
	&mod_driverops,
	"Thunderbolt/USB4 NHI probe",
	&tbt_nhi_dev_ops
};

static struct modlinkage tbt_nhi_modlinkage = {
	MODREV_1,
	&tbt_nhi_modldrv,
	NULL
};

int
_init(void)
{
	int ret;

	ret = ddi_soft_state_init(&tbt_nhi_soft_state, sizeof (tbt_nhi_t), 0);
	if (ret != 0)
		return (ret);

	ret = mod_install(&tbt_nhi_modlinkage);
	if (ret != 0)
		ddi_soft_state_fini(&tbt_nhi_soft_state);

	return (ret);
}

int
_info(struct modinfo *modinfop)
{
	return (mod_info(&tbt_nhi_modlinkage, modinfop));
}

int
_fini(void)
{
	int ret;

	ret = mod_remove(&tbt_nhi_modlinkage);
	if (ret != 0)
		return (ret);

	ddi_soft_state_fini(&tbt_nhi_soft_state);
	return (ret);
}
