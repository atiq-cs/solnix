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
 * Per-instance state.  There is one UCSI device per machine.  us_cmd_lock
 * serialises whole commands so only one runs against the single mailbox at a
 * time; completion is detected by polling CCI inside that command, so no
 * condition variable or shared completion state is needed.
 */
typedef struct ucsi_state {
	dev_info_t	*us_dip;
	ACPI_HANDLE	us_hdl;		/* handle of \_SB.UBTC */
	uint8_t		*us_mbox;	/* mapped mailbox */
	ACPI_PHYSICAL_ADDRESS us_mbox_pa;
	size_t		us_mbox_len;
	boolean_t	us_notify_installed;
	kmutex_t	us_cmd_lock;	/* one command at a time */
	taskq_t		*us_tq;		/* connector-change work */
	uint8_t		us_nconn;	/* connector count from GET_CAPABILITY */
	boolean_t	us_dp_enabled;	/* ucsi-dp-alt-mode property set */
} ucsi_state_t;

static void	*ucsi_softstate;

/* A command must complete within this long or it fails. */
#define	UCSI_CMD_TIMEOUT_US	(5 * MICROSEC)

/*
 * How long to settle between CCI polls while waiting for completion.  Linux's
 * reset bootstrap waits 20ms between CCI reads; a shorter settle just polls
 * more often (it never shortens the deadline), so match Linux rather than
 * hammer the embedded controller, whose own NTFY path sleeps before it reports.
 */
#define	UCSI_CMD_POLL_US	(20 * MILLISEC)

/*
 * Alt-mode discovery completes asynchronously after a connector first reports
 * connected: the partner's DisplayPort alt mode is often not yet enumerated at
 * the instant of the connect-change notification, so a single scan would see a
 * connected partner with no DP mode and give up.  Linux retries alt-mode
 * discovery for ~30s (ucsi_check_altmodes).  The worker reruns the per-connector
 * GET_CONNECTOR_STATUS -> GET_ALTERNATE_MODES scan up to UCSI_DP_SCAN_TRIES
 * times, UCSI_DP_SCAN_DELAY_US apart, as long as a connector is connected but
 * DP alt mode has not yet been entered.
 */
#define	UCSI_DP_SCAN_TRIES	30
#define	UCSI_DP_SCAN_DELAY_US	(MICROSEC)	/* 1s between tries */

/*
 * Temporary bring-up instrumentation.  ucsi_debug is a module tunable, off by
 * default, set from /etc/system (set ucsi:ucsi_debug=1) or mdb -kw during the
 * supervised plug-test to trace the connector-change -> DP-alt flow: whether
 * the Notify(0x80) arrives, whether the worker runs, what each connector's
 * status reports, and whether SET_NEW_CAM is reached.  It writes nothing when
 * zero, so it is harmless to leave off; remove it once the flow is proven.
 */
int ucsi_debug = 0;
#define	UCSI_DBG(us, ...)	do {					\
	if (ucsi_debug)							\
		dev_err((us)->us_dip, CE_NOTE, "!ucsi: " __VA_ARGS__);	\
	} while (0)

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

	bcopy(&control, us->us_mbox + UCSI_CONTROL, sizeof (control));
	return (ucsi_dsm(us, UCSI_DSM_FUNC_WRITE));
}

/*
 * Wait for the firmware to post command/ack completion and return the CCI.
 *
 * The UCSI ACPI transport makes CCI readable synchronously: _DSM READ runs the
 * firmware's ECRD(), which pulls a fresh CCI (and MESSAGE_IN) from the embedded
 * controller into the mailbox.  So completion is detected by polling: read CCI,
 * check for a completion bit, sleep, repeat until the bit is set or the
 * deadline passes.  Linux's ACPI UCSI bootstrap (ucsi_reset_ppm) polls CCI the
 * same way, precisely because the PPM's asynchronous Notify(0x80) is not
 * reliable during and immediately after a reset; polling is correct for every
 * command and removes the dependency on a Notify arriving for completion.  The
 * Notify handler is left to dispatch unsolicited connector-change work only.
 *
 * "mask" is the set of CCI completion bits any of which ends the wait
 * (COMMAND_COMPLETE for a command, ACK_COMPLETE for an ACK, RESET_COMPLETE for
 * a PPM reset).  Returns 0 and *ccip on completion, EIO on timeout.  Called
 * with us_cmd_lock held.
 *
 * The loop settles before each read, including the first: the PPM clears the
 * previous command's completion bit only once it accepts the new command, so
 * reading too eagerly after _DSM WRITE could see a stale COMMAND_COMPLETE.  The
 * settle also gives the embedded controller time to process (the firmware's own
 * NTFY path sleeps before it reports a change).
 */
static int
ucsi_wait_cci(ucsi_state_t *us, uint32_t mask, uint32_t *ccip)
{
	clock_t deadline;
	uint32_t cci = 0;
	int rc;

	ASSERT(MUTEX_HELD(&us->us_cmd_lock));

	deadline = ddi_get_lbolt() + drv_usectohz(UCSI_CMD_TIMEOUT_US);
	for (;;) {
		delay(drv_usectohz(UCSI_CMD_POLL_US));

		if ((rc = ucsi_dsm(us, UCSI_DSM_FUNC_READ)) != 0)
			return (rc);
		bcopy(us->us_mbox + UCSI_CCI, &cci, sizeof (cci));

		/*
		 * A set BUSY indicator means the rest of CCI is not yet
		 * meaningful; keep polling.  Otherwise any requested
		 * completion bit ends the wait.
		 */
		if (!(cci & UCSI_CCI_BUSY) && (cci & mask) != 0) {
			*ccip = cci;
			return (0);
		}

		if (ddi_get_lbolt() >= deadline) {
			dev_err(us->us_dip, CE_WARN,
			    "UCSI command timed out (want mask 0x%x, "
			    "last CCI 0x%x)", mask, cci);
			return (EIO);
		}
	}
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
	return (ucsi_wait_cci(us, UCSI_CCI_ACK_COMPLETE, &cci));
}

/*
 * Run one UCSI command to completion and copy out its reply.  Writes CONTROL,
 * issues _DSM WRITE, waits for CCI command-complete, reads MESSAGE_IN (when a
 * reply is wanted), then ACKs.  "conn_ack" asks the ACK to also clear a pending
 * connector change (used by the connector-change path's final command).  "in"
 * may be NULL when no reply payload is wanted.
 *
 * Mirrors Linux ucsi_run_command for everything the DP-alt path needs: an
 * ERROR or NOT_SUPPORTED CCI maps to EIO / ENOTSUP and suppresses conn_ack.  A
 * transient BUSY indicator is absorbed by ucsi_wait_cci's poll loop (it keeps
 * polling while BUSY is set), so by the time the wait returns COMMAND_COMPLETE
 * the PPM is no longer busy.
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
	if ((rc = ucsi_wait_cci(us, UCSI_CCI_COMMAND_COMPLETE, &cci)) != 0)
		return (rc);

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
 * the ACPICA event thread, so it must not block and must not read the shared
 * mailbox (a command may be polling CCI on the taskq under us_cmd_lock): it
 * only records that a connector change may be pending and dispatches the
 * worker, which does the blocking UCSI reads under the command lock.  Command
 * and ACK completion are detected by the command path's own CCI poll, not here.
 */
static void ucsi_connector_change(void *arg);
static int ucsi_enter_dp(ucsi_state_t *us, uint8_t con);

static void
ucsi_notify(ACPI_HANDLE hdl, uint32_t event, void *ctx)
{
	ucsi_state_t *us = ctx;

	if (event != 0x80)
		return;

	UCSI_DBG(us, "Notify(0x80) received (dp_enabled=%d)",
	    us->us_dp_enabled);

	/*
	 * The firmware posts Notify 0x80 for command/ack completion and for an
	 * unsolicited connector change.  Completion is handled by the command
	 * path's poll, so the only work here is the connector change, and only
	 * when DP alt mode is enabled.  Reading which connector changed needs a
	 * mailbox read that would race the command path, so the worker instead
	 * scans every connector; GET_CONNECTOR_STATUS filters to the one with a
	 * DP-alt partner.
	 */
	if (us->us_dp_enabled) {
		(void) taskq_dispatch(us->us_tq, ucsi_connector_change, us,
		    TQ_NOSLEEP);
	}
}

/*
 * The connector-change worker: on a connector-change Notify, scan every
 * connector and, if a DisplayPort alt-mode partner is present, enter DP alt
 * mode.  Runs on the taskq so its blocking UCSI commands never run on the ACPI
 * event thread.  Scanning all connectors (rather than keying off the Notify's
 * CCI connector field) avoids a mailbox read in the event handler that would
 * race the command path; GET_CONNECTOR_STATUS filters to the connected one.
 *
 * A partner's DisplayPort alt mode is discovered asynchronously, so it is
 * often not yet enumerated at the first connect-change notification.  The
 * worker therefore retries the scan while a connector is connected but DP alt
 * mode has not yet been entered (ucsi_enter_dp returns EAGAIN), up to
 * UCSI_DP_SCAN_TRIES times, UCSI_DP_SCAN_DELAY_US apart.  It stops early once
 * no connector still wants a retry (DP entered, or nothing connected).
 */
static void
ucsi_connector_change(void *arg)
{
	ucsi_state_t *us = arg;
	uint8_t con;
	int try;

	UCSI_DBG(us, "connector-change worker running (%u connector(s))",
	    us->us_nconn);

	mutex_enter(&us->us_cmd_lock);
	for (try = 0; try < UCSI_DP_SCAN_TRIES; try++) {
		boolean_t retry = B_FALSE;

		for (con = 1; con <= us->us_nconn; con++) {
			if (ucsi_enter_dp(us, con) == EAGAIN)
				retry = B_TRUE;
		}
		if (!retry)
			break;

		UCSI_DBG(us, "DP alt mode not ready yet; retry %d of %d",
		    try + 1, UCSI_DP_SCAN_TRIES);
		delay(drv_usectohz(UCSI_DP_SCAN_DELAY_US));
	}
	mutex_exit(&us->us_cmd_lock);
}

/*
 * For one connector: if a DisplayPort alt-mode partner is present, run the
 * GET_CONNECTOR_STATUS -> GET_ALTERNATE_MODES -> SET_NEW_CAM enter sequence.
 * Called with us_cmd_lock held.
 *
 * Returns 0 when DisplayPort alt mode is entered (or already was); EAGAIN when
 * a partner is connected but its DisplayPort alt mode is not yet discovered
 * (the caller should retry after a delay); ENODEV when nothing on this
 * connector wants DP (no partner, or an alt-mode partner that is not
 * DisplayPort), so the caller need not retry it; or a command errno on a
 * transport failure.
 */
static int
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
		return (rc);
	}

	ucsi_parse_con_status(status, &cs);
	UCSI_DBG(us, "con %u: connected=%d alt_mode=%d",
	    con, cs.cs_connected, cs.cs_alt_mode);

	if (!cs.cs_connected) {
		/* Nothing plugged on this connector. */
		return (ENODEV);
	}
	if (!cs.cs_alt_mode) {
		/*
		 * A partner is connected but has not yet advertised any alt
		 * mode; alt-mode discovery runs asynchronously, so ask the
		 * caller to retry rather than give up.
		 */
		return (EAGAIN);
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
		return (rc);
	}

	cam = ucsi_find_dp_altmode(modes, sizeof (modes) / 6, &dp_vdo);
	if (cam < 0) {
		/*
		 * The partner advertises alt modes but DisplayPort is not
		 * among them yet.  On a fresh plug the DP mode can appear a
		 * moment after the first modes, so retry.
		 */
		UCSI_DBG(us, "con %u: no DP alt mode in list yet", con);
		return (EAGAIN);
	}

	pins = ucsi_dp_pin_assignment(dp_vdo);
	UCSI_DBG(us, "con %u: DP alt mode cam %d vdo 0x%x pins 0x%x",
	    con, cam, dp_vdo, pins);

	rc = ucsi_run_command(us,
	    UCSI_CMD_SET_NEW_CAM(con, 1, (uint8_t)cam, pins),
	    NULL, 0, B_FALSE);
	if (rc != 0) {
		dev_err(us->us_dip, CE_WARN,
		    "UCSI: SET_NEW_CAM enter(con %u cam %d pins 0x%x) "
		    "failed: %d", con, cam, pins, rc);
		return (rc);
	}

	dev_err(us->us_dip, CE_NOTE,
	    "!UCSI: entered DisplayPort alt mode on connector %u "
	    "(cam %d, pins 0x%x)", con, cam, pins);
	return (0);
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
 * Reset the PPM and wait (by polling CCI) for RESET_COMPLETE.  PPM_RESET is a
 * special command: it is not acknowledged with ACK_CC_CI and its completion is
 * reported as UCSI_CCI_RESET_COMPLETE, not COMMAND_COMPLETE.  Linux's
 * ucsi_reset_ppm polls CCI for exactly this bit.  Called with us_cmd_lock held.
 */
static int
ucsi_reset_ppm(ucsi_state_t *us)
{
	uint32_t cci;
	int rc;

	ASSERT(MUTEX_HELD(&us->us_cmd_lock));

	if ((rc = ucsi_write_control(us, UCSI_PPM_RESET)) != 0)
		return (rc);
	return (ucsi_wait_cci(us, UCSI_CCI_RESET_COMPLETE, &cci));
}

/*
 * First proof: reset the PPM, enable the notifications the DP-alt path needs,
 * then read VERSION and the connector count.  The reset and the notification
 * enable are the UCSI init handshake (UCSI spec 4.1): without them the PPM is
 * in an undefined state and will not report command completion or a connector
 * change, so every later command would wait forever.  Completing GET_CAPABILITY
 * demonstrates the whole transport (reset, CONTROL write, _DSM WRITE, CCI poll,
 * _DSM READ, MESSAGE_IN read, ACK) end to end.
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

	mutex_enter(&us->us_cmd_lock);

	if ((rc = ucsi_reset_ppm(us)) != 0) {
		mutex_exit(&us->us_cmd_lock);
		dev_err(us->us_dip, CE_WARN, "UCSI: PPM reset failed: %d", rc);
		return (rc);
	}

	/*
	 * Arm the PPM to report command completion and connector change.  The
	 * connector-change notification is what tells the driver a DP-alt
	 * partner was plugged in, so enable it even when DP alt mode drive is
	 * off; the Notify handler simply does nothing in that case.
	 */
	rc = ucsi_run_command(us, UCSI_SET_NOTIFICATION_ENABLE |
	    UCSI_ENABLE_NTFY_CMD_COMPLETE | UCSI_ENABLE_NTFY_ERROR |
	    UCSI_ENABLE_NTFY_CONNECTOR_CHANGE, NULL, 0, B_FALSE);
	if (rc != 0) {
		mutex_exit(&us->us_cmd_lock);
		dev_err(us->us_dip, CE_WARN,
		    "UCSI: SET_NOTIFICATION_ENABLE failed: %d", rc);
		return (rc);
	}

	bzero(caps, sizeof (caps));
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

	/*
	 * The connector-change Notify only reports a partner that attaches
	 * after the handler is installed.  A monitor plugged in before boot is
	 * already connected by the time the driver attaches, so no
	 * connect-change Notify arrives for it and the worker would never run.
	 * Scan the connectors once at attach, the way Linux ucsi_init scans
	 * every port at registration, so an already-connected DisplayPort
	 * partner enters alt mode without waiting for a replug.  The scan runs
	 * only when the firmware probe round-tripped (otherwise the mailbox
	 * state is unknown) and DP alt mode is enabled; the worker is the same
	 * one the Notify path dispatches and is idempotent on an already-entered
	 * or non-DP connector.
	 */
	if (ucsi_probe_firmware(us) == 0 && us->us_dp_enabled) {
		(void) taskq_dispatch(us->us_tq, ucsi_connector_change, us,
		    TQ_NOSLEEP);
	}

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
