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
 * (uts/i86pc/io/acpi_drv, and src/ports/touchpad/ihid.c for the _CRS walk and
 * _DSM-with-args) and the transport mirrors Linux
 * drivers/usb/typec/ucsi/ucsi_acpi.c.
 *
 * Transport.  The firmware publishes a SystemMemory mailbox (VERSION, CCI,
 * CONTROL, MESSAGE_IN, MESSAGE_OUT at fixed offsets), whose physical base the
 * driver reads from _CRS and maps with AcpiOsMapMemory.  To run a command the
 * driver writes CONTROL into the mailbox, calls the UCSI _DSM with function
 * WRITE, waits for the firmware to post command-complete in CCI (delivered as
 * an ACPI Notify 0x80), then calls _DSM function READ and reads MESSAGE_IN /
 * CCI back out of the mailbox, and finally ACKs the command with its own
 * ACK_CC_CI command.
 *
 * Async model.  The Notify(0x80) handler runs on the ACPICA event thread and
 * must not block, so it only reads CCI and signals the command waiter.  The
 * connector-change work (GET_CONNECTOR_STATUS -> GET_ALTERNATE_MODES ->
 * GET_CAM_SUPPORTED -> SET_NEW_CAM enter) runs on a single-thread taskq,
 * because each of those commands itself blocks waiting for its own completion
 * Notify.  One command runs at a time, serialised by us_cmd_lock.
 *
 * DisplayPort alt mode is only driven when the ucsi-dp-alt-mode property is
 * set on the node (the hardware.usbc.dpAltMode toggle lays a driver.conf that
 * sets it); otherwise the driver attaches, reads capability, and installs the
 * Notify handler but issues no SET_NEW_CAM.  That keeps the default-off
 * behaviour the module option promises.
 */

#include <sys/types.h>
#include <sys/conf.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/modctl.h>
#include <sys/cmn_err.h>
#include <sys/ksynch.h>
#include <sys/taskq.h>
#include <sys/disp.h>
#include <sys/sysmacros.h>

#include <sys/acpi/acpi.h>
#include <sys/acpica.h>

#include "ucsi.h"
#include "ucsi_dp.h"

/*
 * Per-instance state.  There is one UCSI device per machine.  "us_cci" and
 * "us_complete" are updated from the Notify callback and read by the command
 * path under us_lock; us_cmd_lock serialises whole commands so only one runs
 * against the single mailbox at a time.
 */
typedef struct ucsi_state {
	dev_info_t	*us_dip;
	ACPI_HANDLE	us_hdl;		/* handle of \_SB.UBTC */
	uint8_t		*us_mbox;	/* mapped mailbox */
	ACPI_PHYSICAL_ADDRESS us_mbox_pa;
	size_t		us_mbox_len;
	boolean_t	us_notify_installed;
	kmutex_t	us_cmd_lock;	/* one command at a time */
	kmutex_t	us_lock;	/* guards us_cci / us_complete / us_cv */
	kcondvar_t	us_cv;
	uint32_t	us_cci;		/* last CCI posted by firmware */
	boolean_t	us_complete;	/* command-complete / ack seen */
	taskq_t		*us_tq;		/* connector-change work */
	uint32_t	us_pending;	/* bitmask of connectors with a change */
	uint8_t		us_nconn;	/* connector count from GET_CAPABILITY */
	boolean_t	us_dp_enabled;	/* ucsi-dp-alt-mode property set */
} ucsi_state_t;

static void	*ucsi_softstate;

/* Command completion must arrive within this long or the command fails. */
#define	UCSI_CMD_TIMEOUT_US	(5 * MICROSEC)

/*
 * Build and evaluate the UCSI _DSM with the given function number.  The _DSM
 * takes a fixed 4-argument package (buffer UUID, integer revision, integer
 * function, empty package of per-function args), the manual equivalent of
 * Linux's acpi_evaluate_dsm().  The model in-tree is ihid.c's _DSM.  The UCSI
 * _DSM functions WRITE and READ act through the mailbox, so the return value
 * is discarded.
 *
 * Returns 0 on AE_OK, EIO otherwise.
 */
static int
ucsi_dsm(ucsi_state_t *us, uint64_t func)
{
	/* 6f8398c2-7ca4-11e4-ad36-631042b5008f, in _DSM mixed-endian form. */
	static uint8_t uuid[16] = {
		0xc2, 0x98, 0x83, 0x6f, 0xa4, 0x7c, 0xe4, 0x11,
		0xad, 0x36, 0x63, 0x10, 0x42, 0xb5, 0x00, 0x8f
	};
	ACPI_OBJECT args[4];
	ACPI_OBJECT_LIST arglist = { 4, args };
	ACPI_BUFFER ret = { ACPI_ALLOCATE_BUFFER, NULL };
	ACPI_STATUS status;

	bzero(args, sizeof (args));
	args[0].Type = ACPI_TYPE_BUFFER;
	args[0].Buffer.Length = sizeof (uuid);
	args[0].Buffer.Pointer = uuid;
	args[1].Type = ACPI_TYPE_INTEGER;
	args[1].Integer.Value = UCSI_DSM_REVISION;
	args[2].Type = ACPI_TYPE_INTEGER;
	args[2].Integer.Value = func;
	args[3].Type = ACPI_TYPE_PACKAGE;
	args[3].Package.Count = 0;
	args[3].Package.Elements = NULL;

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

/* Load a 64-bit CONTROL word into the mailbox and push it to the firmware. */
static int
ucsi_write_control(ucsi_state_t *us, uint64_t control)
{
	ASSERT(MUTEX_HELD(&us->us_cmd_lock));

	mutex_enter(&us->us_lock);
	us->us_complete = B_FALSE;
	mutex_exit(&us->us_lock);

	bcopy(&control, us->us_mbox + UCSI_CONTROL, sizeof (control));
	return (ucsi_dsm(us, UCSI_DSM_FUNC_WRITE));
}

/*
 * Wait for the firmware to post command/ack completion, then pull CCI out of
 * the mailbox with _DSM READ.  Returns 0 and *ccip on completion, EIO on
 * timeout.  Called with us_cmd_lock held.
 */
static int
ucsi_wait_cci(ucsi_state_t *us, uint32_t *ccip)
{
	clock_t deadline;
	int rc = 0;

	ASSERT(MUTEX_HELD(&us->us_cmd_lock));

	mutex_enter(&us->us_lock);
	deadline = ddi_get_lbolt() + drv_usectohz(UCSI_CMD_TIMEOUT_US);
	while (!us->us_complete) {
		if (cv_timedwait(&us->us_cv, &us->us_lock, deadline) == -1) {
			rc = EIO;
			break;
		}
	}
	mutex_exit(&us->us_lock);
	if (rc != 0) {
		dev_err(us->us_dip, CE_WARN, "UCSI command timed out");
		return (rc);
	}

	if ((rc = ucsi_dsm(us, UCSI_DSM_FUNC_READ)) != 0)
		return (rc);
	bcopy(us->us_mbox + UCSI_CCI, ccip, sizeof (*ccip));
	return (0);
}

/*
 * Acknowledge a completed command (and optionally a connector change) with its
 * own ACK_CC_CI command, which the firmware completes with ACK_COMPLETE.  This
 * is a separate round-trip from the command being acked, exactly as Linux's
 * ucsi_acknowledge() is.  Called with us_cmd_lock held.
 */
static int
ucsi_acknowledge(ucsi_state_t *us, boolean_t conn_ack)
{
	uint64_t ctrl = UCSI_ACK_CC_CI | UCSI_ACK_COMMAND_COMPLETE;
	uint32_t cci;
	int rc;

	if (conn_ack)
		ctrl |= UCSI_ACK_CONNECTOR_CHANGE;

	if ((rc = ucsi_write_control(us, ctrl)) != 0)
		return (rc);
	return (ucsi_wait_cci(us, &cci));
}

/*
 * Run one UCSI command to completion and copy out its reply.  Writes CONTROL,
 * issues _DSM WRITE, waits for CCI command-complete, reads MESSAGE_IN (when a
 * reply is wanted), then ACKs.  "conn_ack" asks the ACK to also clear a pending
 * connector change (used by the connector-change path's final command).  "in"
 * may be NULL when no reply payload is wanted.
 *
 * Mirrors Linux ucsi_run_command: a BUSY CCI cancels and retries once; an
 * ERROR or NOT_SUPPORTED CCI maps to EIO / ENOTSUP and suppresses conn_ack.
 */
static int
ucsi_run_command(ucsi_state_t *us, uint64_t control, void *in, size_t in_len,
    boolean_t conn_ack)
{
	uint32_t cci;
	int rc, err;

	ASSERT(MUTEX_HELD(&us->us_cmd_lock));

	if ((rc = ucsi_write_control(us, control)) != 0)
		return (rc);
	if ((rc = ucsi_wait_cci(us, &cci)) != 0)
		return (rc);

	if (cci & UCSI_CCI_BUSY) {
		/* Cancel the stuck command, then report busy. */
		if (ucsi_write_control(us, UCSI_CANCEL) == 0)
			(void) ucsi_wait_cci(us, &cci);
		return (EBUSY);
	}
	if (!(cci & UCSI_CCI_COMMAND_COMPLETE))
		return (EIO);

	if (cci & UCSI_CCI_NOT_SUPPORTED)
		err = ENOTSUP;
	else if (cci & UCSI_CCI_ERROR)
		err = EIO;
	else
		err = 0;

	if (err == 0 && in != NULL && UCSI_CCI_LENGTH(cci) > 0) {
		size_t len = UCSI_CCI_LENGTH(cci);
		if (len > in_len)
			len = in_len;
		bcopy(us->us_mbox + UCSI_MESSAGE_IN, in, len);
	}

	rc = ucsi_acknowledge(us, (err == 0) ? conn_ack : B_FALSE);
	if (rc != 0)
		return (rc);
	return (err);
}

/*
 * ACPI Notify handler.  The firmware posts Notify 0x80 on \_SB.UBTC both to
 * signal command completion and to report a connector change.  This runs on
 * the ACPICA event thread, so it must not block: read CCI, wake any command
 * waiter on command/ack completion, and dispatch the connector-change work to
 * the taskq when the firmware reports a connector in CCI.
 */
static void ucsi_connector_change(void *arg);
static void ucsi_enter_dp(ucsi_state_t *us, uint8_t con);

static void
ucsi_notify(ACPI_HANDLE hdl, uint32_t event, void *ctx)
{
	ucsi_state_t *us = ctx;
	uint32_t cci;

	if (event != 0x80)
		return;

	if (ucsi_dsm(us, UCSI_DSM_FUNC_READ) != 0)
		return;
	bcopy(us->us_mbox + UCSI_CCI, &cci, sizeof (cci));

	/* A BUSY indicator means the rest of CCI is not yet meaningful. */
	if (cci & UCSI_CCI_BUSY)
		return;

	mutex_enter(&us->us_lock);
	us->us_cci = cci;
	if (cci & (UCSI_CCI_COMMAND_COMPLETE | UCSI_CCI_ACK_COMPLETE)) {
		us->us_complete = B_TRUE;
		cv_signal(&us->us_cv);
	}
	mutex_exit(&us->us_lock);

	/*
	 * A nonzero connector field is an unsolicited connector change.  Record
	 * it in the pending bitmask and dispatch the worker, which runs the
	 * blocking enter sequence off this event thread.  Only when DP alt mode
	 * is enabled; otherwise there is nothing for the work to do.
	 */
	if (us->us_dp_enabled) {
		uint8_t con = UCSI_CCI_CONNECTOR(cci);
		if (con != 0 && con < 32) {
			mutex_enter(&us->us_lock);
			us->us_pending |= (1U << con);
			mutex_exit(&us->us_lock);
			(void) taskq_dispatch(us->us_tq,
			    ucsi_connector_change, us, TQ_NOSLEEP);
		}
	}
}

/*
 * The connector-change worker: for each connector marked pending since the
 * last run, if a DisplayPort alt-mode partner is present, enter DP alt mode.
 * Runs on the taskq so its blocking UCSI commands never run on the ACPI event
 * thread.  Draining the whole pending bitmask makes a coalesced dispatch (two
 * Notifies, one taskq run) handle both connectors.
 */
static void
ucsi_connector_change(void *arg)
{
	ucsi_state_t *us = arg;
	uint32_t pending;
	uint8_t con;

	mutex_enter(&us->us_cmd_lock);

	mutex_enter(&us->us_lock);
	pending = us->us_pending;
	us->us_pending = 0;
	mutex_exit(&us->us_lock);

	for (con = 1; con < 32; con++) {
		if ((pending & (1U << con)) != 0)
			ucsi_enter_dp(us, con);
	}

	mutex_exit(&us->us_cmd_lock);
}

/*
 * For one connector: if a DisplayPort alt-mode partner is present, run the
 * GET_CONNECTOR_STATUS -> GET_ALTERNATE_MODES -> SET_NEW_CAM enter sequence.
 * Called with us_cmd_lock held.
 */
static void
ucsi_enter_dp(ucsi_state_t *us, uint8_t con)
{
	ucsi_con_status_t cs;
	uint8_t status[8];
	uint8_t modes[64];
	uint32_t dp_vdo = 0;
	int cam;
	uint8_t pins;
	int rc;

	ASSERT(MUTEX_HELD(&us->us_cmd_lock));

	bzero(status, sizeof (status));
	rc = ucsi_run_command(us,
	    UCSI_GET_CONNECTOR_STATUS | UCSI_CMD_CONNECTOR_NUMBER(con),
	    status, sizeof (status), B_TRUE);
	if (rc != 0) {
		dev_err(us->us_dip, CE_WARN,
		    "UCSI: GET_CONNECTOR_STATUS(con %u) failed: %d", con, rc);
		return;
	}

	ucsi_parse_con_status(status, &cs);
	if (!cs.cs_connected || !cs.cs_alt_mode) {
		/* No alt-mode partner on this connector; nothing to enter. */
		return;
	}

	bzero(modes, sizeof (modes));
	rc = ucsi_run_command(us,
	    UCSI_GET_ALTERNATE_MODES |
	    UCSI_GET_ALTMODE_RECIPIENT(UCSI_RECIPIENT_SOP) |
	    UCSI_GET_ALTMODE_CONNECTOR_NUMBER(con) |
	    UCSI_GET_ALTMODE_OFFSET(0),
	    modes, sizeof (modes), B_FALSE);
	if (rc != 0) {
		dev_err(us->us_dip, CE_WARN,
		    "UCSI: GET_ALTERNATE_MODES(con %u) failed: %d", con, rc);
		return;
	}

	cam = ucsi_find_dp_altmode(modes, sizeof (modes) / 6, &dp_vdo);
	if (cam < 0) {
		/* Partner has alt modes but not DisplayPort. */
		return;
	}

	pins = ucsi_dp_pin_assignment(dp_vdo);

	rc = ucsi_run_command(us,
	    UCSI_CMD_SET_NEW_CAM(con, 1, (uint8_t)cam, pins),
	    NULL, 0, B_FALSE);
	if (rc != 0) {
		dev_err(us->us_dip, CE_WARN,
		    "UCSI: SET_NEW_CAM enter(con %u cam %d pins 0x%x) "
		    "failed: %d", con, cam, pins, rc);
		return;
	}

	dev_err(us->us_dip, CE_NOTE,
	    "!UCSI: entered DisplayPort alt mode on connector %u "
	    "(cam %d, pins 0x%x)", con, cam, pins);
}

/*
 * _CRS callback: capture the first memory resource's base and length.  lixi
 * publishes the mailbox as a 32-bit fixed-memory descriptor (Memory32Fixed,
 * len 0x1000); also accept the Memory32 and Address32/64 forms other firmware
 * may use.
 */
typedef struct ucsi_crs {
	ACPI_PHYSICAL_ADDRESS cr_base;
	uint32_t	cr_len;
	boolean_t	cr_found;
} ucsi_crs_t;

static ACPI_STATUS
ucsi_crs_cb(ACPI_RESOURCE *res, void *arg)
{
	ucsi_crs_t *cr = arg;

	if (cr->cr_found)
		return (AE_OK);

	switch (res->Type) {
	case ACPI_RESOURCE_TYPE_FIXED_MEMORY32:
		cr->cr_base = res->Data.FixedMemory32.Address;
		cr->cr_len = res->Data.FixedMemory32.AddressLength;
		cr->cr_found = B_TRUE;
		break;
	case ACPI_RESOURCE_TYPE_MEMORY32:
		cr->cr_base = res->Data.Memory32.Minimum;
		cr->cr_len = res->Data.Memory32.AddressLength;
		cr->cr_found = B_TRUE;
		break;
	case ACPI_RESOURCE_TYPE_ADDRESS32:
		cr->cr_base = res->Data.Address32.Address.Minimum;
		cr->cr_len = res->Data.Address32.Address.AddressLength;
		cr->cr_found = B_TRUE;
		break;
	case ACPI_RESOURCE_TYPE_ADDRESS64:
		cr->cr_base = res->Data.Address64.Address.Minimum;
		cr->cr_len = res->Data.Address64.Address.AddressLength;
		cr->cr_found = B_TRUE;
		break;
	default:
		break;
	}
	return (AE_OK);
}

/* Read the mailbox physical base from _CRS and map it. */
static int
ucsi_map_mailbox(ucsi_state_t *us)
{
	ucsi_crs_t cr = { 0, 0, B_FALSE };

	(void) AcpiWalkResources(us->us_hdl, "_CRS", ucsi_crs_cb, &cr);
	if (!cr.cr_found) {
		dev_err(us->us_dip, CE_WARN, "UCSI: _CRS has no memory region");
		return (ENXIO);
	}

	/*
	 * The firmware publishes the whole region (0x1000 on lixi); map at
	 * least the mailbox struct, but never less than the firmware named.
	 */
	us->us_mbox_pa = cr.cr_base;
	us->us_mbox_len = (cr.cr_len >= UCSI_MAILBOX_SIZE) ?
	    cr.cr_len : UCSI_MAILBOX_SIZE;
	us->us_mbox = AcpiOsMapMemory(cr.cr_base, us->us_mbox_len);
	if (us->us_mbox == NULL) {
		dev_err(us->us_dip, CE_WARN,
		    "UCSI: cannot map mailbox at 0x%lx",
		    (unsigned long)cr.cr_base);
		return (ENOMEM);
	}
	return (0);
}

/*
 * First proof: read VERSION and the connector count.  Mapping the mailbox and
 * completing GET_CAPABILITY demonstrates the whole transport (CONTROL write,
 * _DSM WRITE, Notify, _DSM READ, MESSAGE_IN read, ACK) end to end.
 */
static int
ucsi_probe_firmware(ucsi_state_t *us)
{
	uint16_t version;
	uint8_t caps[UCSI_MAX_DATA_LENGTH];
	int rc;

	bcopy(us->us_mbox + UCSI_VERSION, &version, sizeof (version));
	dev_err(us->us_dip, CE_CONT, "?UCSI version %u.%u\n",
	    (version >> 8) & 0xff, version & 0xff);

	bzero(caps, sizeof (caps));
	mutex_enter(&us->us_cmd_lock);
	rc = ucsi_run_command(us, UCSI_GET_CAPABILITY, caps, sizeof (caps),
	    B_FALSE);
	mutex_exit(&us->us_cmd_lock);
	if (rc != 0)
		return (rc);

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
	mutex_init(&us->us_cmd_lock, NULL, MUTEX_DRIVER, NULL);
	mutex_init(&us->us_lock, NULL, MUTEX_DRIVER, NULL);
	cv_init(&us->us_cv, NULL, CV_DRIVER, NULL);

	/*
	 * DP alt mode is driven only when the driver.conf the dpAltMode toggle
	 * lays sets ucsi-dp-alt-mode; default off.
	 */
	us->us_dp_enabled = ddi_prop_get_int(DDI_DEV_T_ANY, dip,
	    DDI_PROP_DONTPASS, "ucsi-dp-alt-mode", 0) != 0;

	/* The ACPI framework attaches this node; recover its ACPI handle. */
	if (ACPI_FAILURE(acpica_get_handle(dip, &us->us_hdl))) {
		dev_err(dip, CE_WARN, "UCSI: no ACPI handle");
		goto fail;
	}

	if (ucsi_map_mailbox(us) != 0)
		goto fail;

	us->us_tq = taskq_create("ucsi_conn", 1, minclsyspri, 1, 4, 0);
	if (us->us_tq == NULL) {
		dev_err(dip, CE_WARN, "UCSI: cannot create taskq");
		goto fail;
	}

	status = AcpiInstallNotifyHandler(us->us_hdl, ACPI_DEVICE_NOTIFY,
	    ucsi_notify, us);
	if (ACPI_FAILURE(status)) {
		dev_err(dip, CE_WARN, "UCSI: cannot install Notify handler: %s",
		    AcpiFormatException(status));
		goto fail;
	}
	us->us_notify_installed = B_TRUE;

	(void) ucsi_probe_firmware(us);

	ddi_report_dev(dip);
	return (DDI_SUCCESS);

fail:
	if (us->us_notify_installed) {
		(void) AcpiRemoveNotifyHandler(us->us_hdl, ACPI_DEVICE_NOTIFY,
		    ucsi_notify);
	}
	if (us->us_tq != NULL)
		taskq_destroy(us->us_tq);
	if (us->us_mbox != NULL)
		AcpiOsUnmapMemory(us->us_mbox, us->us_mbox_len);
	cv_destroy(&us->us_cv);
	mutex_destroy(&us->us_lock);
	mutex_destroy(&us->us_cmd_lock);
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

	if (us->us_notify_installed) {
		(void) AcpiRemoveNotifyHandler(us->us_hdl, ACPI_DEVICE_NOTIFY,
		    ucsi_notify);
	}
	if (us->us_tq != NULL)
		taskq_destroy(us->us_tq);
	if (us->us_mbox != NULL)
		AcpiOsUnmapMemory(us->us_mbox, us->us_mbox_len);
	cv_destroy(&us->us_cv);
	mutex_destroy(&us->us_lock);
	mutex_destroy(&us->us_cmd_lock);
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
	int rc;

	if ((rc = ddi_soft_state_init(&ucsi_softstate,
	    sizeof (ucsi_state_t), 1)) != 0)
		return (rc);
	if ((rc = mod_install(&ucsi_modlinkage)) != 0)
		ddi_soft_state_fini(&ucsi_softstate);
	return (rc);
}

int
_fini(void)
{
	int rc;

	if ((rc = mod_remove(&ucsi_modlinkage)) == 0)
		ddi_soft_state_fini(&ucsi_softstate);
	return (rc);
}

int
_info(struct modinfo *modinfop)
{
	return (mod_info(&ucsi_modlinkage, modinfop));
}
