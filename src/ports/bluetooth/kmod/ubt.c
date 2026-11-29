/*
 * ubt: USB Bluetooth HCI transport for NetBSD's netbt on illumos
 * (bluetooth-phase1-plan.md 2.1, 3, 4; solnix, new code). The structure and
 * state machine follow NetBSD sys/dev/usb/ubt.c (Itronix 2006): pipes open
 * only while the unit is up (ubt_enable), commands go out as class requests
 * on the default pipe, events come in on interrupt-IN, ACL on bulk. Every
 * usbd_* call is replaced by USBA's; no NetBSD code is compiled here.
 *
 * Binding: interface 0 of the device only (driver alias
 * "usbif8087,33.config1.0" on lixi), so usb_mid keeps the device and ugen
 * stays for the firmware loader (plan 0.4, 3). ubt holds no pipe while down,
 * so btintelfw works then; while up, its open of if0in1 gets EBUSY.
 *
 * Enable, in order (plan 3, step 3, and 4):
 *   1. Intel Read Version (0xfc05) on the default pipe, then poll the
 *      interrupt-IN endpoint for its Command Complete. Refuse with ENODEV
 *      unless the image type is 0x03 (operational): HCI_Reset on a
 *      controller in its bootloader can wedge it until a power cycle (FreeBSD
 *      ng_ubt_intel.c). The controller sees no HCI_Reset when refused.
 *   2. CLEAR_FEATURE(ENDPOINT_HALT) on 0x81 as a raw request on the default
 *      pipe BEFORE the interrupt pipe opens (never usb_clr_feature: it
 *      dereferences the closed pipe, plan 0.2). usb_pipe_ctrl_xfer_wait is
 *      the public wrapper of the usb_pipe_sync_ctrl_xfer the plan names
 *      (usbai_req.c), which the gate proto does not export a header for. xhci restarts the host's
 *      toggle at DATA0 on every reopen and the device keeps its own, so
 *      without this an odd-length session loses the next one's first event.
 *      ubt.conf "ubt-no-toggle-reset=1" skips it (the T6 negative control).
 *   3. Open 0x81 (interrupt, 64-byte polls; events are reassembled from
 *      their own length byte by ugen_evq.c, bt1's tested code), 0x82 (bulk
 *      in, re-armed per completion) and 0x02 (bulk out).
 * Step 1 opens 0x81 for its reply too, so step 2's clear also comes before
 * that open (ubt_open_evt): the gate's reply would otherwise be the event a
 * stale toggle drops (the previous session's, or btintelfw's over ugen).
 *
 * Power: ubt creates no PM components, so the framework never lowers this
 * node; whether usb_mid can still suspend the device under an up unit is
 * not measured yet (bt1 saw no usb_mid_power calls with ugen open). T4-T6
 * on lixi check it (STATUS.md).
 *
 * Locks: bt_lock (netbt's) is always taken before sc_lock, never after.
 * USBA callbacks run on USBA's per-pipe taskq (plan 2.4) and take only
 * sc_lock and netbt's hci_devlock (hci_input_*), so a callback never waits
 * for bt_lock. hci_enable sleeps holding bt_lock while events arrive this way.
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>
#include "btabi.h"
#include "../iwmbtfw/ugen_evq.h"

#define	UBT_ACL_BUFSIZ	2047	/* NetBSD UBT_BUFSIZ_ACL */
#define	UBT_GATE_MS	2000	/* iwmbtfw IWMBT_HCI_CMD_TIMEOUT */

typedef struct ubt_softc {
	dev_info_t		*sc_dip;
	struct kshim_device	sc_dev;		/* netbt's device_t: "ubt<N>" */
	struct hci_unit		*sc_unit;
	usb_client_dev_data_t	*sc_udev;
	kmutex_t		sc_lock;	/* after bt_lock, never before */
	kcondvar_t		sc_cv;		/* gate event arrived */
	usb_ep_xdescr_t		sc_ep_evt, sc_ep_aclrd, sc_ep_aclwr;
	usb_pipe_handle_t	sc_evt_ph, sc_aclrd_ph, sc_aclwr_ph;
	struct ugen_evq		sc_evq;		/* 64-byte packets -> HCI events */
	int			sc_enabled;
	int			sc_detaching;	/* under bt_lock: enable refuses */
	int			sc_gating;	/* events go to sc_gate_ev, not netbt */
	uint8_t			sc_gate_ev[258];
	int			sc_gate_len;
	int			sc_no_toggle_reset;
	struct bt_stats		sc_stats;
} ubt_softc_t;

static void *ubt_state;

/* ---- one HCI event from 64-byte interrupt packets ---- */
static void
ubt_evt_packet(ubt_softc_t *sc, const uint8_t *p, size_t n)
{
	uint8_t ev[258];
	size_t full;
	int r;
	struct mbuf *m;

	mutex_enter(&sc->sc_lock);
	ugen_evq_push(&sc->sc_evq, p, n);
	while ((r = ugen_evq_pop(&sc->sc_evq, ev, sizeof (ev), &full)) != 0) {
		if (r < 0) {
			sc->sc_stats.err_rx++;
			continue;
		}
		if (sc->sc_gating) {
			if (r <= (int)sizeof (sc->sc_gate_ev) &&
			    btabi_intel_img_type(ev, (size_t)r) >= 0) {
				bcopy(ev, sc->sc_gate_ev, r);
				sc->sc_gate_len = r;
				cv_broadcast(&sc->sc_cv);
			}
			continue;
		}
		sc->sc_stats.evt_rx++;
		sc->sc_stats.byte_rx += (uint32_t)r;
		mutex_exit(&sc->sc_lock);
		/* as NetBSD ubt_recv_event: hci_event() drops a bad length */
		if ((m = m_frombuf(HCI_EVENT_PKT, ev, r)) == NULL ||
		    !hci_input_event(sc->sc_unit, m))
			sc->sc_stats.err_rx++;
		mutex_enter(&sc->sc_lock);
	}
	mutex_exit(&sc->sc_lock);
}

static void
ubt_evt_cb(usb_pipe_handle_t ph, usb_intr_req_t *req)
{
	ubt_softc_t *sc = (ubt_softc_t *)req->intr_client_private;
	mblk_t *mp = req->intr_data;

	(void) ph;
	if (mp != NULL && MBLKL(mp) > 0)
		ubt_evt_packet(sc, mp->b_rptr, MBLKL(mp));
	usb_free_intr_req(req);
}

static void
ubt_evt_exc_cb(usb_pipe_handle_t ph, usb_intr_req_t *req)
{
	ubt_softc_t *sc = (ubt_softc_t *)req->intr_client_private;

	(void) ph;
	if (req->intr_completion_reason != USB_CR_STOPPED_POLLING &&
	    req->intr_completion_reason != USB_CR_FLUSHED)
		sc->sc_stats.err_rx++;
	usb_free_intr_req(req);
}

static int
ubt_evt_start(ubt_softc_t *sc)
{
	usb_intr_req_t *req;

	req = usb_alloc_intr_req(sc->sc_dip, 0, USB_FLAGS_SLEEP);
	req->intr_attributes = USB_ATTRS_SHORT_XFER_OK | USB_ATTRS_AUTOCLEARING;
	req->intr_len = sc->sc_ep_evt.uex_ep.wMaxPacketSize;
	req->intr_client_private = (usb_opaque_t)sc;
	req->intr_cb = ubt_evt_cb;
	req->intr_exc_cb = ubt_evt_exc_cb;
	if (usb_pipe_intr_xfer(sc->sc_evt_ph, req, USB_FLAGS_SLEEP) !=
	    USB_SUCCESS) {
		usb_free_intr_req(req);
		return (EIO);
	}
	return (0);
}

static int
ubt_open(ubt_softc_t *sc, usb_ep_xdescr_t *ep, usb_pipe_handle_t *ph)
{
	usb_pipe_policy_t pol;

	bzero(&pol, sizeof (pol));
	pol.pp_max_async_reqs = 1;
	return (usb_pipe_xopen(sc->sc_dip, ep, &pol, USB_FLAGS_SLEEP, ph) ==
	    USB_SUCCESS ? 0 : EBUSY);
}

static void ubt_toggle_reset(ubt_softc_t *);

/* Every open of the event endpoint: the toggle reset first (plan 4), then the open. */
static int
ubt_open_evt(ubt_softc_t *sc)
{
	ubt_toggle_reset(sc);
	return (ubt_open(sc, &sc->sc_ep_evt, &sc->sc_evt_ph));
}

static void
ubt_close_evt(ubt_softc_t *sc)
{
	if (sc->sc_evt_ph != NULL) {
		usb_pipe_stop_intr_polling(sc->sc_evt_ph, USB_FLAGS_SLEEP);
		usb_pipe_close(sc->sc_dip, sc->sc_evt_ph, USB_FLAGS_SLEEP,
		    NULL, NULL);
		sc->sc_evt_ph = NULL;
	}
	mutex_enter(&sc->sc_lock);
	ugen_evq_init(&sc->sc_evq);
	mutex_exit(&sc->sc_lock);
}

/* A command (opcode, length, params) as a class request, as NetBSD ubt_xmit_cmd. */
static int
ubt_ctrl_cmd(ubt_softc_t *sc, const uint8_t *buf, size_t len)
{
	usb_ctrl_setup_t s = { USB_DEV_REQ_HOST_TO_DEV | USB_DEV_REQ_TYPE_CLASS,
	    0, 0, 0, (uint16_t)len, 0 };
	usb_cr_t cr;
	usb_cb_flags_t cf;
	mblk_t *mp;
	int r;

	if ((mp = allocb(len, BPRI_HI)) == NULL)
		return (ENOMEM);
	bcopy(buf, mp->b_wptr, len);
	mp->b_wptr += len;
	r = usb_pipe_ctrl_xfer_wait(sc->sc_udev->dev_default_ph, &s, &mp,
	    &cr, &cf, 0);
	freemsg(mp);
	return (r == USB_SUCCESS ? 0 : EIO);
}

/* Step 1 of enable: the Intel bootloader gate. Called with no pipe open, bt_lock held. */
static int
ubt_gate(ubt_softc_t *sc, int *img)
{
	static const uint8_t cmd[] = { 0x05, 0xfc, 0x01, 0xff };
	clock_t end;
	int err;

	*img = -1;
	mutex_enter(&sc->sc_lock);
	sc->sc_gating = 1;
	sc->sc_gate_len = 0;
	mutex_exit(&sc->sc_lock);
	if ((err = ubt_open_evt(sc)) != 0 ||
	    (err = ubt_evt_start(sc)) != 0 ||
	    (err = ubt_ctrl_cmd(sc, cmd, sizeof (cmd))) != 0)
		goto out;
	end = ddi_get_lbolt() + drv_usectohz(UBT_GATE_MS * 1000);
	mutex_enter(&sc->sc_lock);
	while (sc->sc_gate_len == 0) {
		if (cv_timedwait(&sc->sc_cv, &sc->sc_lock, end) == -1)
			break;
	}
	if (sc->sc_gate_len > 0)
		*img = btabi_intel_img_type(sc->sc_gate_ev, sc->sc_gate_len);
	mutex_exit(&sc->sc_lock);
	err = *img < 0 ? EIO : *img == 0x03 ? 0 : ENODEV;
out:
	ubt_close_evt(sc);
	mutex_enter(&sc->sc_lock);
	sc->sc_gating = 0;
	mutex_exit(&sc->sc_lock);
	return (err);
}

static void
ubt_toggle_reset(ubt_softc_t *sc)
{
	usb_ctrl_setup_t s = { USB_DEV_REQ_HOST_TO_DEV | USB_DEV_REQ_RCPT_EP,
	    USB_REQ_CLEAR_FEATURE, USB_EP_HALT,
	    sc->sc_ep_evt.uex_ep.bEndpointAddress, 0, 0 };
	usb_cr_t cr;
	usb_cb_flags_t cf;
	mblk_t *mp = NULL;

	if (sc->sc_no_toggle_reset) {
		cmn_err(CE_NOTE, "!%s: toggle reset skipped (ubt-no-toggle-reset)",
		    sc->sc_dev.xname);
		return;
	}
	if (usb_pipe_ctrl_xfer_wait(sc->sc_udev->dev_default_ph, &s, &mp, &cr,
	    &cf, 0) != USB_SUCCESS)
		cmn_err(CE_NOTE, "!%s: CLEAR_FEATURE(HALT) on 0x%02x failed "
		    "(cr %d); going on", sc->sc_dev.xname,
		    sc->sc_ep_evt.uex_ep.bEndpointAddress, cr);
	freemsg(mp);
}

/* ---- ACL in: one bulk request outstanding, re-armed from its callback ---- */
static int ubt_aclrd_start(ubt_softc_t *);

static void
ubt_aclrd_cb(usb_pipe_handle_t ph, usb_bulk_req_t *req)
{
	ubt_softc_t *sc = (ubt_softc_t *)req->bulk_client_private;
	mblk_t *mp = req->bulk_data;
	struct mbuf *m;
	int n = mp != NULL ? (int)MBLKL(mp) : 0;

	(void) ph;
	if (n >= 4) {
		if ((m = m_frombuf(HCI_ACL_DATA_PKT, mp->b_rptr, n)) == NULL ||
		    !hci_input_acl(sc->sc_unit, m))
			sc->sc_stats.err_rx++;
		else
			sc->sc_stats.acl_rx++;
	}
	usb_free_bulk_req(req);
	if (sc->sc_enabled)
		(void) ubt_aclrd_start(sc);
}

static void
ubt_bulk_exc_cb(usb_pipe_handle_t ph, usb_bulk_req_t *req)
{
	(void) ph;
	usb_free_bulk_req(req);
}

static int
ubt_aclrd_start(ubt_softc_t *sc)
{
	usb_bulk_req_t *req;

	if ((req = usb_alloc_bulk_req(sc->sc_dip, UBT_ACL_BUFSIZ, 0)) == NULL)
		return (ENOMEM);
	req->bulk_len = UBT_ACL_BUFSIZ;
	req->bulk_attributes = USB_ATTRS_SHORT_XFER_OK | USB_ATTRS_AUTOCLEARING;
	req->bulk_client_private = (usb_opaque_t)sc;
	req->bulk_cb = ubt_aclrd_cb;
	req->bulk_exc_cb = ubt_bulk_exc_cb;
	if (usb_pipe_bulk_xfer(sc->sc_aclrd_ph, req, 0) != USB_SUCCESS) {
		usb_free_bulk_req(req);
		return (EIO);
	}
	return (0);
}

/* ---- the hci_if netbt calls, all under bt_lock ---- */
static void ubt_disable(device_t);

static int
ubt_enable(device_t dev)
{
	ubt_softc_t *sc = device_private(dev);
	int err, img;

	if (sc->sc_enabled)
		return (0);
	if (sc->sc_detaching)
		return (ENXIO);
	if ((err = ubt_gate(sc, &img)) == ENODEV) {
		cmn_err(CE_WARN, "%s: controller not operational (image type "
		    "0x%02x): load the firmware first (btintelfw -l)",
		    dev->xname, img);
		return (err);
	} else if (err != 0) {
		/* EBUSY: btintelfw (ugen) holds the event endpoint */
		cmn_err(CE_WARN, "%s: Intel Read Version failed (error %d)",
		    dev->xname, err);
		return (err);
	}
	if ((err = ubt_open_evt(sc)) != 0 ||
	    (err = ubt_open(sc, &sc->sc_ep_aclrd, &sc->sc_aclrd_ph)) != 0 ||
	    (err = ubt_open(sc, &sc->sc_ep_aclwr, &sc->sc_aclwr_ph)) != 0)
		goto bad;
	sc->sc_enabled = 1;
	if ((err = ubt_evt_start(sc)) != 0 || (err = ubt_aclrd_start(sc)) != 0)
		goto bad;
	return (0);
bad:
	ubt_disable(dev);
	return (err);
}

static void
ubt_disable(device_t dev)
{
	ubt_softc_t *sc = device_private(dev);

	sc->sc_enabled = 0;
	ubt_close_evt(sc);
	if (sc->sc_aclrd_ph != NULL) {
		usb_pipe_close(sc->sc_dip, sc->sc_aclrd_ph, USB_FLAGS_SLEEP,
		    NULL, NULL);
		sc->sc_aclrd_ph = NULL;
	}
	if (sc->sc_aclwr_ph != NULL) {
		usb_pipe_close(sc->sc_dip, sc->sc_aclwr_ph, USB_FLAGS_SLEEP,
		    NULL, NULL);
		sc->sc_aclwr_ph = NULL;
	}
}

static void
ubt_output_cmd(device_t dev, struct mbuf *m)
{
	ubt_softc_t *sc = device_private(dev);
	uint8_t buf[HCI_CMD_PKT_SIZE];
	int len = m->m_pkthdr.len - 1;

	if (len < 3 || len > (int)sizeof (buf)) {
		m_freem(m);
		sc->sc_stats.err_tx++;
		return;
	}
	m_copydata(m, 1, len, buf);	/* drop the H4 type byte, as NetBSD ubt does */
	m_freem(m);
	if (!sc->sc_enabled || ubt_ctrl_cmd(sc, buf, (size_t)len) != 0) {
		sc->sc_stats.err_tx++;
		return;
	}
	sc->sc_stats.cmd_tx++;
	sc->sc_stats.byte_tx += (uint32_t)len;
}

static void
ubt_output_acl(device_t dev, struct mbuf *m)
{
	ubt_softc_t *sc = device_private(dev);
	usb_bulk_req_t *req;
	int len = m->m_pkthdr.len - 1;

	if (!sc->sc_enabled || len <= 0 ||
	    (req = usb_alloc_bulk_req(sc->sc_dip, len, 0)) == NULL) {
		m_freem(m);
		sc->sc_stats.err_tx++;
		return;
	}
	m_copydata(m, 1, len, req->bulk_data->b_wptr);
	req->bulk_data->b_wptr += len;
	m_freem(m);
	req->bulk_len = len;
	req->bulk_attributes = USB_ATTRS_AUTOCLEARING;
	req->bulk_client_private = (usb_opaque_t)sc;
	req->bulk_cb = ubt_bulk_exc_cb;
	req->bulk_exc_cb = ubt_bulk_exc_cb;
	if (usb_pipe_bulk_xfer(sc->sc_aclwr_ph, req, 0) != USB_SUCCESS) {
		usb_free_bulk_req(req);
		sc->sc_stats.err_tx++;
		return;
	}
	sc->sc_stats.acl_tx++;
	sc->sc_stats.byte_tx += (uint32_t)len;
}

/* STUB: SCO is isochronous on interface 1 (plan phase 7). */
static void
ubt_output_sco(device_t dev, struct mbuf *m)
{
	ubt_softc_t *sc = device_private(dev);

	m_freem(m);
	sc->sc_stats.err_tx++;
}

static void
ubt_stats(device_t dev, struct bt_stats *dest, int flush)
{
	ubt_softc_t *sc = device_private(dev);

	mutex_enter(&sc->sc_lock);
	bcopy(&sc->sc_stats, dest, sizeof (*dest));
	if (flush)
		bzero(&sc->sc_stats, sizeof (sc->sc_stats));
	mutex_exit(&sc->sc_lock);
}

static const struct hci_if ubt_hci = {
	.enable = ubt_enable,
	.disable = ubt_disable,
	.output_cmd = ubt_output_cmd,
	.output_acl = ubt_output_acl,
	.output_sco = ubt_output_sco,
	.get_stats = ubt_stats,
	.ipl = IPL_SOFTNET,
};

/* ---- attach/detach (the hid(4D)/usbdigi shape) ---- */
static int
ubt_find_ep(ubt_softc_t *sc, uint_t type, uint_t dir, usb_ep_xdescr_t *x)
{
	usb_ep_data_t *ep;

	if ((ep = usb_lookup_ep_data(sc->sc_dip, sc->sc_udev,
	    sc->sc_udev->dev_curr_if, 0, 0, type, dir)) == NULL)
		return (ENODEV);
	return (usb_ep_xdescr_fill(USB_EP_XDESCR_CURRENT_VERSION, sc->sc_dip,
	    ep, x) == USB_SUCCESS ? 0 : ENODEV);
}

static void
ubt_teardown(ubt_softc_t *sc)
{
	if (sc->sc_udev != NULL)
		usb_client_detach(sc->sc_dip, sc->sc_udev);
	cv_destroy(&sc->sc_cv);
	mutex_destroy(&sc->sc_lock);
	ddi_soft_state_free(ubt_state, ddi_get_instance(sc->sc_dip));
}

static int
ubt_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	int inst = ddi_get_instance(dip);
	ubt_softc_t *sc;

	if (cmd != DDI_ATTACH)
		return (DDI_FAILURE);	/* no suspend support in phase 1 */
	if (ddi_soft_state_zalloc(ubt_state, inst) != DDI_SUCCESS)
		return (DDI_FAILURE);
	sc = ddi_get_soft_state(ubt_state, inst);
	sc->sc_dip = dip;
	mutex_init(&sc->sc_lock, NULL, MUTEX_DRIVER, NULL);
	cv_init(&sc->sc_cv, NULL, CV_DRIVER, NULL);
	ugen_evq_init(&sc->sc_evq);
	(void) snprintf(sc->sc_dev.xname, sizeof (sc->sc_dev.xname), "ubt%d",
	    inst);
	sc->sc_dev.priv = sc;
	sc->sc_no_toggle_reset = ddi_prop_get_int(DDI_DEV_T_ANY, dip,
	    DDI_PROP_DONTPASS, "ubt-no-toggle-reset", 0);
	if (usb_client_attach(dip, USBDRV_VERSION, 0) != USB_SUCCESS ||
	    usb_get_dev_data(dip, &sc->sc_udev, USB_PARSE_LVL_IF, 0) !=
	    USB_SUCCESS) {
		sc->sc_udev = NULL;
		goto bad;
	}
	/* the event endpoint marks the HCI interface; interface 1 (SCO) has none */
	if (ubt_find_ep(sc, USB_EP_ATTR_INTR, USB_EP_DIR_IN, &sc->sc_ep_evt) != 0 ||
	    ubt_find_ep(sc, USB_EP_ATTR_BULK, USB_EP_DIR_IN, &sc->sc_ep_aclrd) != 0 ||
	    ubt_find_ep(sc, USB_EP_ATTR_BULK, USB_EP_DIR_OUT, &sc->sc_ep_aclwr) != 0) {
		cmn_err(CE_NOTE, "!ubt%d: interface %d is not an HCI interface",
		    inst, sc->sc_udev->dev_curr_if);
		goto bad;
	}
	if ((sc->sc_unit = hci_attach_pcb(&ubt_hci, &sc->sc_dev, 0)) == NULL)
		goto bad;
	/* no minor node holds ubt open, so without this an idle autounload would remove ubt0 */
	(void) ddi_prop_update_int(DDI_DEV_T_NONE, dip, DDI_NO_AUTODETACH, 1);
	ddi_report_dev(dip);
	return (DDI_SUCCESS);
bad:
	ubt_teardown(sc);
	return (DDI_FAILURE);
}

static int
ubt_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	ubt_softc_t *sc = ddi_get_soft_state(ubt_state, ddi_get_instance(dip));

	if (cmd != DDI_DETACH || sc == NULL)
		return (DDI_FAILURE);
	/*
	 * A unit that is up (or coming up: hci_enable sleeps without bt_lock)
	 * stays: `btconfig ubt0 down` first. Otherwise no enable can start
	 * once sc_detaching is set, the barrier lets an hci_intr that was
	 * waiting for bt_lock finish on the still-allocated unit, and then
	 * hci_detach_pcb frees it.
	 */
	mutex_enter(bt_lock);
	if (sc->sc_unit->hci_flags & (BTF_UP | BTF_RUNNING)) {
		mutex_exit(bt_lock);
		return (DDI_FAILURE);
	}
	sc->sc_detaching = 1;
	mutex_exit(bt_lock);
	kshim_softint_barrier();
	hci_detach_pcb(sc->sc_unit);
	ddi_prop_remove_all(dip);
	ubt_teardown(sc);
	return (DDI_SUCCESS);
}

static struct dev_ops ubt_ops = {
	DEVO_REV, 0, ddi_no_info, nulldev, nulldev, ubt_attach, ubt_detach,
	nodev, NULL, NULL, NULL, ddi_quiesce_not_needed
};

static struct modldrv ubt_modldrv = {
	&mod_driverops, "USB Bluetooth HCI (NetBSD netbt ubt)", &ubt_ops
};

static struct modlinkage ubt_modlinkage = {
	MODREV_1, { &ubt_modldrv, NULL }
};

int
_init(void)
{
	int e;

	if ((e = ddi_soft_state_init(&ubt_state, sizeof (ubt_softc_t), 1)) != 0)
		return (e);
	if ((e = mod_install(&ubt_modlinkage)) != 0)
		ddi_soft_state_fini(&ubt_state);
	return (e);
}

int
_fini(void)
{
	int e;

	if ((e = mod_remove(&ubt_modlinkage)) == 0)
		ddi_soft_state_fini(&ubt_state);
	return (e);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&ubt_modlinkage, mi));
}
