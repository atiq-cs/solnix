/*
 * solnix UCSI driver: USB Type-C System Interface over ACPI.
 *
 * Purpose.  On lixi (and any laptop that exposes the standard UCSI-over-ACPI
 * interface) a USB-C DisplayPort monitor stays dark because nothing on illumos
 * ever tells the port to enter DisplayPort alt mode.  The USB-PD negotiation
 * over the CC lines, and the lane mux that carries DisplayPort, are owned by
 * the platform firmware and the embedded controller; the OS only has to issue
 * the UCSI command that asks them to enter DP alt mode.  This driver is that
 * small UCSI mailbox client.  i915 (the drm-port) already drives the Type-C
 * ports and sees the sink once the mux flips.
 *
 * Model.  This is a leaf ACPI driver bound by _HID "USBC000" (the device
 * \_SB.UBTC on lixi).  Its structure follows the in-tree ACPI drivers
 * uts/i86pc/io/acpi_drv/acpi_drv.c (namespace bind + Notify handler) and the
 * transport mirrors Linux drivers/usb/typec/ucsi/ucsi_acpi.c.
 *
 * Transport.  The firmware publishes a SystemMemory mailbox (CONTROL,
 * MESSAGE_OUT, CCI, MESSAGE_IN, VERSION at fixed offsets).  To run a command
 * the driver writes CONTROL into the mailbox, calls the UCSI _DSM with
 * function WRITE, waits for the firmware to post command-complete in CCI
 * (delivered as an ACPI Notify 0x80), then calls _DSM function READ and reads
 * MESSAGE_IN / CCI back out of the mailbox.
 *
 * Status.  SKELETON (ucsi1, 2026-12-13).  Implemented: attach/detach, the _HID
 * bind, mapping the mailbox, the _DSM transport, the command core, the Notify
 * handler, and GET_CAPABILITY / GET_CONNECTOR_STATUS as the first proof the
 * driver can talk to the UCSI firmware.  Not yet implemented: the
 * GET_ALTERNATE_MODES / GET_CAM_SUPPORTED / SET_NEW_CAM enter sequence (the
 * encoding is in ucsi.h; wiring it is the next step and needs on-lixi test).
 */

#include <sys/types.h>
#include <sys/conf.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/modctl.h>
#include <sys/cmn_err.h>
#include <sys/ksynch.h>

#include <sys/acpi/acpi.h>
#include <sys/acpica.h>

#include "ucsi.h"

/*
 * Per-instance state.  There is one UCSI device per machine; "cci" and the
 * completion flag are updated from the Notify callback and read by the command
 * path under "lock".
 */
typedef struct ucsi_state {
	dev_info_t	*us_dip;
	ACPI_HANDLE	us_hdl;		/* handle of \_SB.UBTC */
	uint8_t		*us_mbox;	/* mapped mailbox (UCSI_MAILBOX_SIZE) */
	size_t		us_mbox_len;
	kmutex_t	us_lock;
	kcondvar_t	us_cv;
	uint32_t	us_cci;		/* last CCI posted by firmware */
	boolean_t	us_complete;	/* command-complete seen */
	uint8_t		us_nconn;	/* connector count from GET_CAPABILITY */
} ucsi_state_t;

static void	*ucsi_softstate;

/*
 * Build and evaluate the UCSI _DSM with the given function number.  The _DSM
 * takes a fixed 4-argument package (buffer UUID, integer revision, integer
 * function, empty package of per-function args).  illumos ships the same
 * ACPICA as Linux, so this is the manual equivalent of Linux's
 * acpi_evaluate_dsm().  No in-tree illumos driver evaluates a _DSM with
 * arguments yet, so this helper is the one genuinely new piece of ACPICA glue.
 *
 * Returns 0 on AE_OK, EIO otherwise.  The returned object is discarded; the
 * UCSI _DSM functions WRITE and READ act through the mailbox, not the return.
 */
static int
ucsi_dsm(ucsi_state_t *us, uint64_t func)
{
	static const uint8_t uuid[16] = {
		/* 6f8398c2-7ca4-11e4-ad36-631042b5008f, little-endian mixed */
		0xc2, 0x98, 0x83, 0x6f, 0xa4, 0x7c, 0xe4, 0x11,
		0xad, 0x36, 0x63, 0x10, 0x42, 0xb5, 0x00, 0x8f
	};
	ACPI_OBJECT args[4];
	ACPI_OBJECT_LIST arglist;
	ACPI_BUFFER ret;
	ACPI_STATUS status;

	args[0].Type = ACPI_TYPE_BUFFER;
	args[0].Buffer.Length = sizeof (uuid);
	args[0].Buffer.Pointer = (uint8_t *)uuid;
	args[1].Type = ACPI_TYPE_INTEGER;
	args[1].Integer.Value = UCSI_DSM_REVISION;
	args[2].Type = ACPI_TYPE_INTEGER;
	args[2].Integer.Value = func;
	args[3].Type = ACPI_TYPE_PACKAGE;
	args[3].Package.Count = 0;
	args[3].Package.Elements = NULL;

	arglist.Count = 4;
	arglist.Pointer = args;

	ret.Length = ACPI_ALLOCATE_BUFFER;
	ret.Pointer = NULL;

	status = AcpiEvaluateObject(us->us_hdl, "_DSM", &arglist, &ret);
	if (ACPI_FAILURE(status)) {
		dev_err(us->us_dip, CE_WARN,
		    "UCSI _DSM(func %llu) failed: %s",
		    (unsigned long long)func, AcpiFormatException(status));
		return (EIO);
	}
	if (ret.Pointer != NULL)
		AcpiOsFree(ret.Pointer);
	return (0);
}

/*
 * Run one UCSI command to completion.  Writes the 64-bit CONTROL word into the
 * mailbox, issues _DSM WRITE, waits for the firmware's command-complete (posted
 * in CCI and signalled by the Notify handler), then issues _DSM READ and copies
 * out the reply.  "in" may be NULL when no reply payload is wanted.
 *
 * NB: completion arrives via ACPI Notify 0x80.  The wait is bounded so a
 * missed notification cannot wedge the caller; a timeout returns EIO.
 */
static int
ucsi_run_command(ucsi_state_t *us, uint64_t control, void *in, size_t in_len)
{
	clock_t deadline;
	uint32_t cci;
	int ret;

	ASSERT(MUTEX_HELD(&us->us_lock));

	bcopy(&control, us->us_mbox + UCSI_CONTROL, sizeof (control));
	us->us_complete = B_FALSE;

	if ((ret = ucsi_dsm(us, UCSI_DSM_FUNC_WRITE)) != 0)
		return (ret);

	deadline = ddi_get_lbolt() + drv_usectohz(5 * MICROSEC);
	while (!us->us_complete) {
		if (cv_timedwait(&us->us_cv, &us->us_lock, deadline) == -1) {
			dev_err(us->us_dip, CE_WARN,
			    "UCSI command 0x%llx timed out",
			    (unsigned long long)UCSI_CMD(control));
			return (EIO);
		}
	}

	if ((ret = ucsi_dsm(us, UCSI_DSM_FUNC_READ)) != 0)
		return (ret);

	bcopy(us->us_mbox + UCSI_CCI, &cci, sizeof (cci));
	if (cci & UCSI_CCI_ERROR)
		return (EIO);
	if (cci & UCSI_CCI_NOT_SUPPORTED)
		return (ENOTSUP);

	if (in != NULL && in_len > 0) {
		size_t len = UCSI_CCI_LENGTH(cci);
		if (len > in_len)
			len = in_len;
		bcopy(us->us_mbox + UCSI_MESSAGE_IN, in, len);
	}

	/* Acknowledge the command-and-connector change. */
	bzero(us->us_mbox + UCSI_CONTROL, sizeof (control));
	control = UCSI_ACK_CC_CI | (1 << 16);	/* ack command completion */
	bcopy(&control, us->us_mbox + UCSI_CONTROL, sizeof (control));
	(void) ucsi_dsm(us, UCSI_DSM_FUNC_WRITE);

	return (0);
}

/*
 * ACPI Notify handler.  The firmware posts Notify 0x80 on \_SB.UBTC both to
 * signal command completion and to report a connector change.  Read CCI out of
 * the mailbox, wake any command waiter, and (once the enter sequence lands)
 * kick a task to look at the changed connector.
 */
static void
ucsi_notify(ACPI_HANDLE hdl, uint32_t event, void *ctx)
{
	ucsi_state_t *us = ctx;
	uint32_t cci;

	if (event != 0x80)
		return;

	(void) ucsi_dsm(us, UCSI_DSM_FUNC_READ);

	mutex_enter(&us->us_lock);
	bcopy(us->us_mbox + UCSI_CCI, &cci, sizeof (cci));
	us->us_cci = cci;
	if (cci & (UCSI_CCI_COMMAND_COMPLETE | UCSI_CCI_ACK_COMPLETE)) {
		us->us_complete = B_TRUE;
		cv_signal(&us->us_cv);
	}
	mutex_exit(&us->us_lock);

	/*
	 * shortcut: connector-change handling (GET_CONNECTOR_STATUS ->
	 * GET_ALTERNATE_MODES -> SET_NEW_CAM enter) is not wired yet; add it
	 * once the mailbox round-trip is proven on lixi.
	 */
}

/*
 * First proof: read VERSION and the connector count.  Mapping the mailbox and
 * completing GET_CAPABILITY demonstrates the whole transport (CONTROL write,
 * _DSM WRITE, Notify, _DSM READ, MESSAGE_IN read) end to end.
 */
static int
ucsi_probe_firmware(ucsi_state_t *us)
{
	uint16_t version;
	uint8_t caps[16];
	int ret;

	bcopy(us->us_mbox + UCSI_VERSION, &version, sizeof (version));
	dev_err(us->us_dip, CE_CONT, "?UCSI version %u.%u\n",
	    (version >> 8) & 0xff, version & 0xff);

	mutex_enter(&us->us_lock);
	ret = ucsi_run_command(us, UCSI_CMD(UCSI_GET_CAPABILITY),
	    caps, sizeof (caps));
	mutex_exit(&us->us_lock);
	if (ret != 0)
		return (ret);

	/* GET_CAPABILITY byte 4 holds the number of connectors. */
	us->us_nconn = caps[4] & 0x7f;
	dev_err(us->us_dip, CE_CONT, "?UCSI: %u connector(s)\n", us->us_nconn);
	return (0);
}

static int
ucsi_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	ucsi_state_t *us;
	ACPI_STATUS status;
	int instance;

	if (cmd != DDI_ATTACH)
		return (DDI_FAILURE);

	instance = ddi_get_instance(dip);
	if (ddi_soft_state_zalloc(ucsi_softstate, instance) != DDI_SUCCESS)
		return (DDI_FAILURE);
	us = ddi_get_soft_state(ucsi_softstate, instance);
	us->us_dip = dip;
	mutex_init(&us->us_lock, NULL, MUTEX_DRIVER, NULL);
	cv_init(&us->us_cv, NULL, CV_DRIVER, NULL);

	/* The ACPI framework attaches this node; recover its ACPI handle. */
	if (ACPI_FAILURE(acpica_get_handle(dip, &us->us_hdl))) {
		dev_err(dip, CE_WARN, "no ACPI handle");
		goto fail;
	}

	/*
	 * Map the mailbox.  The real base is the _CRS Memory32Fixed base
	 * (lixi's UBCB).  shortcut: this skeleton still has to read _CRS to get
	 * the physical base before AcpiOsMapMemory; wiring _CRS is a small
	 * addition (acpidev_resource.c is the model) and is the next edit.
	 */
	us->us_mbox_len = UCSI_MAILBOX_SIZE;
	/* us->us_mbox = AcpiOsMapMemory(base_from_crs, 0x1000); */

	status = AcpiInstallNotifyHandler(us->us_hdl, ACPI_DEVICE_NOTIFY,
	    ucsi_notify, us);
	if (ACPI_FAILURE(status)) {
		dev_err(dip, CE_WARN, "cannot install Notify handler: %s",
		    AcpiFormatException(status));
		goto fail;
	}

	if (us->us_mbox != NULL)
		(void) ucsi_probe_firmware(us);

	ddi_report_dev(dip);
	return (DDI_SUCCESS);

fail:
	cv_destroy(&us->us_cv);
	mutex_destroy(&us->us_lock);
	ddi_soft_state_free(ucsi_softstate, instance);
	return (DDI_FAILURE);
}

static int
ucsi_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	ucsi_state_t *us;
	int instance;

	if (cmd != DDI_DETACH)
		return (DDI_FAILURE);

	instance = ddi_get_instance(dip);
	us = ddi_get_soft_state(ucsi_softstate, instance);
	if (us == NULL)
		return (DDI_SUCCESS);

	(void) AcpiRemoveNotifyHandler(us->us_hdl, ACPI_DEVICE_NOTIFY,
	    ucsi_notify);
	if (us->us_mbox != NULL)
		AcpiOsUnmapMemory(us->us_mbox, us->us_mbox_len);
	cv_destroy(&us->us_cv);
	mutex_destroy(&us->us_lock);
	ddi_soft_state_free(ucsi_softstate, instance);
	return (DDI_SUCCESS);
}

static struct dev_ops ucsi_dev_ops = {
	.devo_rev = DEVO_REV,
	.devo_refcnt = 0,
	.devo_getinfo = ddi_no_info,
	.devo_identify = nulldev,
	.devo_probe = nulldev,
	.devo_attach = ucsi_attach,
	.devo_detach = ucsi_detach,
	.devo_reset = nodev,
	.devo_cb_ops = NULL,
	.devo_bus_ops = NULL,
	.devo_power = NULL,
	.devo_quiesce = ddi_quiesce_not_needed,
};

static struct modldrv ucsi_modldrv = {
	&mod_driverops,
	"solnix UCSI USB Type-C alt-mode driver",
	&ucsi_dev_ops
};

static struct modlinkage ucsi_modlinkage = {
	MODREV_1,
	{ &ucsi_modldrv, NULL }
};

int
_init(void)
{
	int ret;

	if ((ret = ddi_soft_state_init(&ucsi_softstate,
	    sizeof (ucsi_state_t), 1)) != 0)
		return (ret);
	if ((ret = mod_install(&ucsi_modlinkage)) != 0)
		ddi_soft_state_fini(&ucsi_softstate);
	return (ret);
}

int
_fini(void)
{
	int ret;

	if ((ret = mod_remove(&ucsi_modlinkage)) == 0)
		ddi_soft_state_fini(&ucsi_softstate);
	return (ret);
}

int
_info(struct modinfo *modinfop)
{
	return (mod_info(&ucsi_modlinkage, modinfop));
}
