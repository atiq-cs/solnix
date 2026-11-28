/*
 * usbdigi -- a USB HID touchscreen and pen (a Wacom "Pen and multitouch
 * sensor") as two evdev devices, for the X1 Extreme Gen 5 (lixi, 056a:52a3)
 * and laptops like it.
 *
 * Why not hid(4D): hid hands a digitizer's reports to nothing that speaks
 * evdev, so COSMIC's libinput could not use them even when hid attaches.
 * usbdigi is a USB client driver of its own, bound by exact USB id
 * (driver_aliases usb56a,52a3, before hid's usbif,class3 in the node's
 * compatible list), so only the sensors it was written for leave hid.
 *
 *   - At attach it reads the HID and report descriptors (GET_DESCRIPTOR on
 *     the interface, as hid_handle_report_descriptor() does) and finds the
 *     touchscreen and the pen in them with hidptp.c's ptp_parse_digitizer(),
 *     the parser ihid uses for the touchpad. It sets the Device Mode feature
 *     (Digitizer 0x52) to 2, multi-input, as Linux wacom_hid_set_device_mode()
 *     does, and SET_IDLE 0, then polls the interrupt-IN pipe for as long as
 *     it is attached.
 *   - Touchscreen reports become multitouch protocol B on minor "event" of
 *     the USB node (ID_INPUT_TOUCHSCREEN); pen reports become BTN_TOOL_PEN /
 *     BTN_TOOL_RUBBER, BTN_TOUCH, BTN_STYLUS, ABS_X/Y, ABS_PRESSURE and
 *     ABS_TILT on minor "event" of a second node, /pseudo/usbdigi@255 (from
 *     usbdigi.conf), with ID_INPUT_TABLET. Two devinfo nodes, each with one
 *     "event" minor, because libinput classifies a node by its udev
 *     properties, and solnix's libudev reads them per node, and seatd opens
 *     only minors named "event". Both carry LIBINPUT_DEVICE_GROUP, so
 *     libinput pairs them and turns touch off while the pen is in range.
 *   - Each open of an "event" minor clones a client with its own queue, as
 *     tphkey does; reads, poll and the evdev ioctls libevdev uses follow
 *     tphkey and ihid. EVIOCREVOKE makes a client's reads fail with ENODEV.
 *
 * One sensor per system (the pen node is a single pseudo instance). No power
 * management: the sensor stays at full power while attached, and DDI_SUSPEND
 * is refused, so a suspend attempt fails before it reaches the device.
 * usbdigi_ok = 0 ("set usbdigi:usbdigi_ok = 0" in /etc/system) makes attach
 * fail, which leaves the sensor unattached, as it was before this driver.
 */
#include <sys/types.h>
#include <sys/stdbool.h>
#include <sys/sysmacros.h>
#include <sys/systm.h>
#include <sys/kmem.h>
#include <sys/conf.h>
#include <sys/modctl.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/errno.h>
#include <sys/open.h>
#include <sys/cred.h>
#include <sys/uio.h>
#include <sys/poll.h>
#include <sys/ksynch.h>
#include <sys/cmn_err.h>
#include <sys/stream.h>
#include <sys/strsun.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
/* the USBA client interface version usbdigi is written to, as hid.c */
#define	USBDRV_MAJOR_VER	2
#define	USBDRV_MINOR_VER	0
#include <sys/usb/usba.h>
#include <sys/usb/usba/usbai_private.h>
#include <sys/usb/clients/hid/hid.h>
#include "hidptp.h"
#include "evdev/input.h"

#define	UD_MAX_CLIENTS	8
#define	UD_QLEN		1024		/* events per client */
#define	UD_RDESC_MAX	4096
#define	UD_PEN_INST	255		/* usbdigi.conf: the pen node */
#define	UD_CLONE(m)	((m) >> 8)	/* 0 = the node, else client + 1 */
#define	UD_TOUCH	0
#define	UD_PEN		1
#define	UD_GET_REPORT	0x01		/* HID class requests, HID 1.11 7.2 */
#define	UD_SET_REPORT	0x09
#define	UD_SET_IDLE	0x0a
#define	UD_FEATURE	0x0300		/* wValue report type: feature */
#define	UD_MODE_MULTI	2		/* Device Mode: multi-input */

/* libevdev reads 24-byte events: an LP64 struct timeval + 8 bytes */
CTASSERT(sizeof (struct input_event) == 24);

typedef struct ud_client {
	bool			cl_open;
	bool			cl_revoked;
	bool			cl_dropped;	/* send SYN_DROPPED next */
	uint_t			cl_head;	/* next to read */
	uint_t			cl_count;
	struct input_event	*cl_q;		/* UD_QLEN events */
	struct pollhead		cl_ph;
} ud_client_t;

/* one evdev device: the touchscreen or the pen */
typedef struct ud_evdev {
	dev_info_t		*ue_dip;
	ud_client_t		ue_cl[UD_MAX_CLIENTS];
} ud_evdev_t;

/*
 * All state is global: one sensor per system. ud_mutex covers the parser
 * state, the client queues and the attach state; it is a driver mutex with
 * no interrupt cookie, as USBA runs interrupt-pipe callbacks in taskq
 * context (USB_CB_INTR_CONTEXT is never set for a client's pipe).
 */
static kmutex_t		ud_mutex;
static kcondvar_t	ud_cv;
static ud_evdev_t	ud_ev[2];
static dev_info_t	*ud_usb_dip;		/* the attached USB node */
static usb_client_dev_data_t *ud_dev_data;
static usb_pipe_handle_t ud_intr_ph;
static usb_ep_xdescr_t	ud_ep;
static usb_pipe_policy_t ud_policy;
static uint_t		ud_ifno;
static bool		ud_online;		/* polling and not detaching */
static ptp_desc_t	ud_pd;
static ptp_pen_desc_t	ud_pen;
static ptp_state_t	ud_ps;
static ptp_pen_state_t	ud_pens;
static uint16_t		ud_pid;
static ptp_ev_t		ud_evbuf[PTP_MAX_EVENTS];
int			usbdigi_ok = 1;

static const char *ud_names[2] = {
	"Wacom Pen and multitouch sensor Finger",
	"Wacom Pen and multitouch sensor Pen"
};

/*
 * Queue n events, one timestamp, to every open client of one device. A full
 * client loses them and gets SYN_DROPPED once it has room (libevdev then
 * resyncs with the EVIOCG* ioctls). Called with ud_mutex held; the caller
 * wakes the pollers after dropping it.
 */
static void
ud_queue(ud_evdev_t *ue, const ptp_ev_t *ev, int n)
{
	hrtime_t now = gethrtime();
	int c, i;

	for (c = 0; c < UD_MAX_CLIENTS; c++) {
		ud_client_t *cl = &ue->ue_cl[c];

		if (!cl->cl_open || cl->cl_revoked)
			continue;
		if (cl->cl_count + n + (cl->cl_dropped ? 1 : 0) > UD_QLEN) {
			cl->cl_dropped = true;
			continue;
		}
		for (i = cl->cl_dropped ? -1 : 0; i < n; i++) {
			struct input_event *ie = &cl->cl_q[(cl->cl_head +
			    cl->cl_count++) % UD_QLEN];

			ie->time.tv_sec = now / NANOSEC;
			ie->time.tv_usec = (now % NANOSEC) / 1000;
			ie->type = i < 0 ? EV_SYN : ev[i].type;
			ie->code = i < 0 ? SYN_DROPPED : ev[i].code;
			ie->value = i < 0 ? 0 : ev[i].value;
		}
		cl->cl_dropped = false;
	}
}

static void
ud_wake(ud_evdev_t *ue)
{
	int c;

	for (c = 0; c < UD_MAX_CLIENTS; c++)
		pollwakeup(&ue->ue_cl[c].cl_ph, POLLIN | POLLRDNORM);
}

/* one interrupt-IN report: the touchscreen's, the pen's, or neither */
static void
ud_report(const uint8_t *r, uint32_t len)
{
	int n, which = -1;

	mutex_enter(&ud_mutex);
	if (ud_pd.rid != 0 && (n = ptp_input(&ud_pd, &ud_ps, r, len,
	    ud_evbuf, PTP_MAX_EVENTS)) >= 0) {
		which = UD_TOUCH;
	} else if (ud_pen.rid != 0 && (n = ptp_pen_input(&ud_pen, &ud_pens,
	    r, len, ud_evbuf, PTP_MAX_PEN_EVENTS)) >= 0) {
		which = UD_PEN;
	}
	if (which >= 0 && n > 0)
		ud_queue(&ud_ev[which], ud_evbuf, n);
	mutex_exit(&ud_mutex);
	if (which >= 0 && n > 0) {
		cv_broadcast(&ud_cv);
		ud_wake(&ud_ev[which]);
	}
}

/* polling stopped (a disconnect, an error): nothing stays down */
static void
ud_release(void)
{
	int n;

	mutex_enter(&ud_mutex);
	if ((n = ptp_release_all(&ud_ps, ud_evbuf, PTP_MAX_EVENTS)) > 0)
		ud_queue(&ud_ev[UD_TOUCH], ud_evbuf, n);
	if ((n = ptp_pen_release(&ud_pens, ud_evbuf, PTP_MAX_PEN_EVENTS)) > 0)
		ud_queue(&ud_ev[UD_PEN], ud_evbuf, n);
	mutex_exit(&ud_mutex);
	cv_broadcast(&ud_cv);
	ud_wake(&ud_ev[UD_TOUCH]);
	ud_wake(&ud_ev[UD_PEN]);
}

static void
ud_intr_cb(usb_pipe_handle_t ph, usb_intr_req_t *req)
{
	mblk_t *mp = req->intr_data;

	_NOTE(ARGUNUSED(ph));
	if (mp != NULL && MBLKL(mp) > 0)
		ud_report(mp->b_rptr, MBLKL(mp));
	usb_free_intr_req(req);
}

static int ud_start_polling(void);

static void
ud_intr_exc_cb(usb_pipe_handle_t ph, usb_intr_req_t *req)
{
	usb_cr_t cr = req->intr_completion_reason;

	_NOTE(ARGUNUSED(ph));
	usb_free_intr_req(req);
	ud_release();
	/* a reset or a lack of resources ends polling: start it again */
	if ((cr == USB_CR_PIPE_RESET || cr == USB_CR_NO_RESOURCES) &&
	    ud_online)
		(void) ud_start_polling();
}

static int
ud_start_polling(void)
{
	usb_intr_req_t *req;
	int r;

	req = usb_alloc_intr_req(ud_usb_dip, 0, USB_FLAGS_SLEEP);
	req->intr_attributes = USB_ATTRS_SHORT_XFER_OK | USB_ATTRS_AUTOCLEARING;
	req->intr_len = ud_pd.inmax;
	req->intr_cb = ud_intr_cb;
	req->intr_exc_cb = ud_intr_exc_cb;
	if ((r = usb_pipe_intr_xfer(ud_intr_ph, req, USB_FLAGS_SLEEP)) !=
	    USB_SUCCESS)
		usb_free_intr_req(req);
	return (r);
}

/* a class request on the interface; data in or out of buf (len bytes) */
static int
ud_ctrl(uint8_t type, uint8_t req, uint16_t value, uint8_t *buf,
    uint16_t len)
{
	usb_ctrl_setup_t s = { type | USB_DEV_REQ_RCPT_IF, req, value,
	    (uint16_t)ud_ifno, len, 0 };
	usb_cr_t cr;
	usb_cb_flags_t cf;
	mblk_t *mp = NULL;
	int r;

	if (len > 0 && !(type & USB_DEV_REQ_DEV_TO_HOST)) {
		if ((mp = allocb(len, BPRI_HI)) == NULL)
			return (USB_NO_RESOURCES);
		bcopy(buf, mp->b_wptr, len);
		mp->b_wptr += len;
	}
	r = usb_pipe_ctrl_xfer_wait(ud_dev_data->dev_default_ph, &s, &mp, &cr,
	    &cf, 0);
	if (r == USB_SUCCESS && (type & USB_DEV_REQ_DEV_TO_HOST) && len > 0) {
		if (mp == NULL || MBLKL(mp) < len)
			r = USB_FAILURE;
		else
			bcopy(mp->b_rptr, buf, len);
	}
	freemsg(mp);
	return (r);
}

/*
 * The report descriptor's length from the HID descriptor (a class
 * descriptor after the interface or the endpoint, as hid_parse_hid_descr()
 * looks for it), then the descriptor itself.
 */
static uint8_t *
ud_get_rdesc(usb_alt_if_data_t *alt, usb_ep_data_t *ep, uint16_t *lenp)
{
	usb_hid_descr_t hd;
	usb_cvs_data_t *cvs = NULL;
	usb_ctrl_setup_t s = { USB_DEV_REQ_DEV_TO_HOST | USB_DEV_REQ_RCPT_IF,
	    USB_REQ_GET_DESCR, USB_CLASS_DESCR_TYPE_REPORT,
	    (uint16_t)ud_ifno, 0, 0 };
	usb_cr_t cr;
	usb_cb_flags_t cf;
	mblk_t *mp = NULL;
	uint8_t *d;
	uint_t i;

	for (i = 0; i < alt->altif_n_cvs && cvs == NULL; i++)
		if (alt->altif_cvs[i].cvs_buf != NULL &&
		    alt->altif_cvs[i].cvs_buf[1] == USB_DESCR_TYPE_HID)
			cvs = &alt->altif_cvs[i];
	for (i = 0; i < ep->ep_n_cvs && cvs == NULL; i++)
		if (ep->ep_cvs[i].cvs_buf != NULL &&
		    ep->ep_cvs[i].cvs_buf[1] == USB_DESCR_TYPE_HID)
			cvs = &ep->ep_cvs[i];
	if (cvs == NULL || usb_parse_data("ccscccs", cvs->cvs_buf,
	    cvs->cvs_buf_len, &hd, sizeof (hd)) != USB_HID_DESCR_SIZE ||
	    hd.wReportDescriptorLength == 0 ||
	    hd.wReportDescriptorLength > UD_RDESC_MAX)
		return (NULL);
	s.wLength = hd.wReportDescriptorLength;
	if (usb_pipe_ctrl_xfer_wait(ud_dev_data->dev_default_ph, &s, &mp, &cr,
	    &cf, 0) != USB_SUCCESS || mp == NULL ||
	    MBLKL(mp) < hd.wReportDescriptorLength) {
		freemsg(mp);
		return (NULL);
	}
	d = kmem_alloc(hd.wReportDescriptorLength, KM_SLEEP);
	bcopy(mp->b_rptr, d, hd.wReportDescriptorLength);
	freemsg(mp);
	*lenp = hd.wReportDescriptorLength;
	return (d);
}

/* Device Mode (feature 0x0D/0x52) = multi-input, so both report kinds flow */
static void
ud_set_mode(void)
{
	uint8_t b[16];
	uint16_t n = 1 + ud_pd.mode_len;

	if (ud_pd.mode_rid == 0 || ud_pd.mode.size == 0 || n > sizeof (b))
		return;
	bzero(b, sizeof (b));
	b[0] = ud_pd.mode_rid;
	(void) ud_ctrl(USB_DEV_REQ_DEV_TO_HOST | USB_DEV_REQ_TYPE_CLASS,
	    UD_GET_REPORT, UD_FEATURE | ud_pd.mode_rid, b, n);
	b[0] = ud_pd.mode_rid;
	ptp_put(b + 1, ud_pd.mode_len, ud_pd.mode, UD_MODE_MULTI);
	if (ud_ctrl(USB_DEV_REQ_HOST_TO_DEV | USB_DEV_REQ_TYPE_CLASS,
	    UD_SET_REPORT, UD_FEATURE | ud_pd.mode_rid, b, n) != USB_SUCCESS)
		cmn_err(CE_NOTE, "!usbdigi: Device Mode not set");
}

/* the pieces of a USB attach, undone in reverse by ud_usb_teardown() */
static void
ud_usb_teardown(dev_info_t *dip)
{
	if (ud_intr_ph != NULL) {
		usb_pipe_close(dip, ud_intr_ph, USB_FLAGS_SLEEP, NULL, NULL);
		ud_intr_ph = NULL;
	}
	if (ud_dev_data != NULL) {
		usb_client_detach(dip, ud_dev_data);
		ud_dev_data = NULL;
	}
}

static int
ud_disconnect(dev_info_t *dip)
{
	_NOTE(ARGUNUSED(dip));
	ud_online = false;
	ud_release();
	return (USB_SUCCESS);
}

static int
ud_reconnect(dev_info_t *dip)
{
	if (usb_check_same_device(dip, NULL, USB_LOG_L2, -1,
	    USB_CHK_ALL, NULL) != USB_SUCCESS)
		return (USB_SUCCESS);	/* a different device: stay offline */
	ud_set_mode();
	ud_online = true;
	(void) ud_start_polling();
	return (USB_SUCCESS);
}

static usb_event_t ud_events = { ud_disconnect, ud_reconnect, NULL, NULL };

/* find the sensor's interrupt-IN endpoint, descriptors and fields */
static int
ud_usb_setup(dev_info_t *dip)
{
	usb_alt_if_data_t *alt;
	usb_ep_data_t *ep;
	uint8_t *rd;
	uint16_t rl = 0;
	int e;

	if (usb_client_attach(dip, USBDRV_VERSION, 0) != USB_SUCCESS ||
	    usb_get_dev_data(dip, &ud_dev_data, USB_PARSE_LVL_IF, 0) !=
	    USB_SUCCESS)
		return (ENXIO);
	ud_ifno = ud_dev_data->dev_curr_if;
	ud_pid = ud_dev_data->dev_descr->idProduct;
	alt = &ud_dev_data->dev_curr_cfg->cfg_if[ud_ifno].if_alt[0];
	if ((ep = usb_lookup_ep_data(dip, ud_dev_data, ud_ifno, 0, 0,
	    USB_EP_ATTR_INTR, USB_EP_DIR_IN)) == NULL ||
	    usb_ep_xdescr_fill(USB_EP_XDESCR_CURRENT_VERSION, dip, ep,
	    &ud_ep) != USB_SUCCESS)
		return (ENODEV);
	if ((rd = ud_get_rdesc(alt, ep, &rl)) == NULL)
		return (EIO);
	e = ptp_parse_digitizer(rd, rl, &ud_pd, &ud_pen) != 0 ? ENOTSUP : 0;
	kmem_free(rd, rl);
	if (e != 0 || ud_pd.inmax == 0 || ud_pd.inmax > 1024)
		return (e != 0 ? e : ENOTSUP);
	ptp_state_init(&ud_ps, PTP_MAX_SLOTS);
	ud_ps.direct = 1;
	bzero(&ud_pens, sizeof (ud_pens));
	(void) ud_ctrl(USB_DEV_REQ_HOST_TO_DEV | USB_DEV_REQ_TYPE_CLASS,
	    UD_SET_IDLE, 0, NULL, 0);
	ud_set_mode();
	ud_policy.pp_max_async_reqs = 1;
	if (usb_pipe_xopen(dip, &ud_ep, &ud_policy, USB_FLAGS_SLEEP,
	    &ud_intr_ph) != USB_SUCCESS)
		return (EIO);
	return (0);
}

/* the node's "event" minor and the udev properties libinput reads */
static int
ud_make_node(dev_info_t *dip, int which)
{
	static char *touch[] = { "ID_INPUT=1", "ID_INPUT_TOUCHSCREEN=1",
	    "LIBINPUT_DEVICE_GROUP=3/56a/0" };
	static char *pen[] = { "ID_INPUT=1", "ID_INPUT_TABLET=1",
	    "LIBINPUT_DEVICE_GROUP=3/56a/0" };
	char grp[40];
	char **p = which == UD_TOUCH ? touch : pen;
	char *props[3];

	(void) snprintf(grp, sizeof (grp), "LIBINPUT_DEVICE_GROUP=3/56a/%x",
	    ud_pid);
	props[0] = p[0];
	props[1] = p[1];
	props[2] = grp;
	if (ddi_create_minor_node(dip, "event", S_IFCHR,
	    ddi_get_instance(dip) & 0xff, "ddi_input:evdev", 0) !=
	    DDI_SUCCESS)
		return (DDI_FAILURE);
	(void) ddi_prop_update_string_array(DDI_DEV_T_NONE, dip,
	    "udev-properties", props, 3);
	ud_ev[which].ue_dip = dip;
	return (DDI_SUCCESS);
}

/*
 * The pen node attaches first (forceattach from usbdigi.conf) or later; it
 * only names a minor. The USB node does the work. Either order works:
 * the pen's events queue only for open clients, and a pen open fails with
 * ENXIO until the sensor is attached.
 */
static int
ud_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	int e;

	if (cmd != DDI_ATTACH)
		return (DDI_FAILURE);	/* DDI_RESUME: never suspended */
	if (!usbdigi_ok)
		return (DDI_FAILURE);
	if (ddi_get_instance(dip) == UD_PEN_INST) {
		if (ud_ev[UD_PEN].ue_dip != NULL)
			return (DDI_FAILURE);
		return (ud_make_node(dip, UD_PEN));
	}
	mutex_enter(&ud_mutex);
	if (ud_usb_dip != NULL) {
		mutex_exit(&ud_mutex);
		cmn_err(CE_NOTE, "!usbdigi: one sensor only; %s%d ignored",
		    ddi_driver_name(dip), ddi_get_instance(dip));
		return (DDI_FAILURE);
	}
	ud_usb_dip = dip;
	mutex_exit(&ud_mutex);
	if ((e = ud_usb_setup(dip)) != 0 ||
	    ud_make_node(dip, UD_TOUCH) != DDI_SUCCESS ||
	    usb_register_event_cbs(dip, &ud_events, 0) != USB_SUCCESS) {
		cmn_err(CE_WARN, "usbdigi: attach failed (%d)", e);
		ddi_remove_minor_node(dip, NULL);
		ddi_prop_remove_all(dip);
		ud_ev[UD_TOUCH].ue_dip = NULL;
		ud_usb_teardown(dip);
		ud_usb_dip = NULL;
		return (DDI_FAILURE);
	}
	ud_online = true;
	if (ud_start_polling() != USB_SUCCESS)
		cmn_err(CE_WARN, "usbdigi: interrupt polling failed");
	ddi_report_dev(dip);
	cmn_err(CE_NOTE, "!usbdigi: 56a:%x touchscreen report %u (%d fingers, "
	    "x 0..%d y 0..%d), pen report %u (x 0..%d y 0..%d, pressure "
	    "0..%d), transfers of %u bytes", ud_pid, ud_pd.rid, ud_pd.nfingers,
	    ud_pd.xmax, ud_pd.ymax, ud_pen.rid, ud_pen.xmax, ud_pen.ymax,
	    ud_pen.pmax, ud_pd.inmax);
	return (DDI_SUCCESS);
}

static bool
ud_busy(int which)
{
	int c;

	for (c = 0; c < UD_MAX_CLIENTS; c++)
		if (ud_ev[which].ue_cl[c].cl_open)
			return (true);
	return (false);
}

static int
ud_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	int which = ddi_get_instance(dip) == UD_PEN_INST ? UD_PEN : UD_TOUCH;

	if (cmd != DDI_DETACH)
		return (DDI_FAILURE);	/* DDI_SUSPEND: refused */
	mutex_enter(&ud_mutex);
	if (ud_busy(which)) {
		mutex_exit(&ud_mutex);
		return (DDI_FAILURE);
	}
	ud_ev[which].ue_dip = NULL;
	mutex_exit(&ud_mutex);
	if (which == UD_TOUCH) {
		ud_online = false;
		usb_unregister_event_cbs(dip, &ud_events);
		ud_usb_teardown(dip);	/* closing the pipe stops polling */
		ud_usb_dip = NULL;
	}
	ddi_remove_minor_node(dip, NULL);
	ddi_prop_remove_all(dip);
	return (DDI_SUCCESS);
}

static int
ud_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **res)
{
	minor_t m = getminor((dev_t)arg) & 0xff;
	dev_info_t *d = m == UD_PEN_INST ? ud_ev[UD_PEN].ue_dip :
	    ud_ev[UD_TOUCH].ue_dip;

	_NOTE(ARGUNUSED(dip));
	switch (cmd) {
	case DDI_INFO_DEVT2DEVINFO:
		*res = d;
		return (d == NULL ? DDI_FAILURE : DDI_SUCCESS);
	case DDI_INFO_DEVT2INSTANCE:
		*res = (void *)(uintptr_t)(m == UD_PEN_INST ? UD_PEN_INST :
		    (d == NULL ? 0 : ddi_get_instance(d)));
		return (DDI_SUCCESS);
	default:
		return (DDI_FAILURE);
	}
}

/*
 * A minor is (client + 1) << 8 | node, where node is the low byte of the
 * instance: UD_PEN_INST for the pen, anything else for the touchscreen.
 */
static ud_evdev_t *
ud_dev(dev_t dev)
{
	return (&ud_ev[(getminor(dev) & 0xff) == UD_PEN_INST ? UD_PEN :
	    UD_TOUCH]);
}

static ud_client_t *
ud_client(dev_t dev)
{
	minor_t c = UD_CLONE(getminor(dev));

	if (c == 0 || c > UD_MAX_CLIENTS)
		return (NULL);
	return (&ud_dev(dev)->ue_cl[c - 1]);
}

static int
ud_open(dev_t *devp, int flag, int otyp, cred_t *cr)
{
	ud_evdev_t *ue = ud_dev(*devp);
	int c;

	_NOTE(ARGUNUSED(flag));
	if (otyp != OTYP_CHR || UD_CLONE(getminor(*devp)) != 0)
		return (ENXIO);
	if (drv_priv(cr) != 0)
		return (EPERM);
	mutex_enter(&ud_mutex);
	if (ue->ue_dip == NULL || ud_usb_dip == NULL) {
		mutex_exit(&ud_mutex);
		return (ENXIO);
	}
	for (c = 0; c < UD_MAX_CLIENTS && ue->ue_cl[c].cl_open; c++)
		;
	if (c == UD_MAX_CLIENTS) {
		mutex_exit(&ud_mutex);
		return (EBUSY);
	}
	if (ue->ue_cl[c].cl_q == NULL)
		ue->ue_cl[c].cl_q = kmem_zalloc(UD_QLEN *
		    sizeof (struct input_event), KM_SLEEP);
	ue->ue_cl[c].cl_open = true;
	ue->ue_cl[c].cl_revoked = false;
	ue->ue_cl[c].cl_dropped = false;
	ue->ue_cl[c].cl_head = ue->ue_cl[c].cl_count = 0;
	mutex_exit(&ud_mutex);
	*devp = makedevice(getmajor(*devp), ((minor_t)(c + 1) << 8) |
	    (getminor(*devp) & 0xff));
	return (0);
}

static int
ud_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	ud_client_t *cl = ud_client(dev);

	_NOTE(ARGUNUSED(flag, otyp, cr));
	if (cl == NULL)
		return (0);
	mutex_enter(&ud_mutex);
	cl->cl_open = false;
	cl->cl_count = 0;
	cv_broadcast(&ud_cv);
	mutex_exit(&ud_mutex);
	pollhead_clean(&cl->cl_ph);
	return (0);
}

/* whole input_events only; blocks for the first unless non-blocking */
static int
ud_read(dev_t dev, struct uio *uio, cred_t *cr)
{
	ud_client_t *cl = ud_client(dev);
	struct input_event ie;
	int e = 0;

	_NOTE(ARGUNUSED(cr));
	if (cl == NULL)
		return (ENXIO);
	if (uio->uio_resid < sizeof (ie))
		return (EINVAL);
	mutex_enter(&ud_mutex);
	while (cl->cl_count == 0 && !cl->cl_revoked) {
		if (uio->uio_fmode & (FNDELAY | FNONBLOCK)) {
			mutex_exit(&ud_mutex);
			return (EAGAIN);
		}
		if (cv_wait_sig(&ud_cv, &ud_mutex) == 0) {
			mutex_exit(&ud_mutex);
			return (EINTR);
		}
	}
	if (cl->cl_revoked) {
		mutex_exit(&ud_mutex);
		return (ENODEV);
	}
	while (e == 0 && cl->cl_count > 0 && uio->uio_resid >= sizeof (ie)) {
		ie = cl->cl_q[cl->cl_head];
		cl->cl_head = (cl->cl_head + 1) % UD_QLEN;
		cl->cl_count--;
		mutex_exit(&ud_mutex);
		e = uiomove(&ie, sizeof (ie), UIO_READ, uio);
		mutex_enter(&ud_mutex);
	}
	mutex_exit(&ud_mutex);
	return (e);
}

static int
ud_chpoll(dev_t dev, short events, int anyyet, short *reventsp,
    struct pollhead **phpp)
{
	ud_client_t *cl = ud_client(dev);

	if (cl == NULL)
		return (ENXIO);
	mutex_enter(&ud_mutex);
	*reventsp = 0;
	if (cl->cl_revoked)
		*reventsp = POLLERR;
	else if (cl->cl_count > 0)
		*reventsp = events & (POLLIN | POLLRDNORM);
	mutex_exit(&ud_mutex);
	if ((*reventsp == 0 && !anyyet) || (events & POLLET))
		*phpp = &cl->cl_ph;
	return (0);
}

#define	UD_SETBIT(a, b)	((a)[(b) / 8] |= 1 << ((b) % 8))

/* EVIOCGBIT(type): what each device can send */
static void
ud_bits(int which, int type, uint8_t *b, size_t max)
{
	bzero(b, max);
	if (type == 0) {
		UD_SETBIT(b, EV_SYN);
		UD_SETBIT(b, EV_KEY);
		UD_SETBIT(b, EV_ABS);
		if (which == UD_TOUCH && ud_pd.scantime.size)
			UD_SETBIT(b, EV_MSC);
	} else if (type == EV_KEY && which == UD_TOUCH) {
		UD_SETBIT(b, BTN_TOUCH);
	} else if (type == EV_KEY) {
		UD_SETBIT(b, BTN_TOOL_PEN);
		UD_SETBIT(b, BTN_TOOL_RUBBER);
		UD_SETBIT(b, BTN_TOUCH);
		UD_SETBIT(b, BTN_STYLUS);
		if (ud_pen.barrel2.size)
			UD_SETBIT(b, BTN_STYLUS2);
	} else if (type == EV_ABS && which == UD_TOUCH) {
		UD_SETBIT(b, ABS_X);
		UD_SETBIT(b, ABS_Y);
		UD_SETBIT(b, ABS_MT_SLOT);
		UD_SETBIT(b, ABS_MT_POSITION_X);
		UD_SETBIT(b, ABS_MT_POSITION_Y);
		UD_SETBIT(b, ABS_MT_TRACKING_ID);
	} else if (type == EV_ABS) {
		UD_SETBIT(b, ABS_X);
		UD_SETBIT(b, ABS_Y);
		if (ud_pen.pressure.size)
			UD_SETBIT(b, ABS_PRESSURE);
		if (ud_pen.xtilt.size && ud_pen.ytilt.size) {
			UD_SETBIT(b, ABS_TILT_X);
			UD_SETBIT(b, ABS_TILT_Y);
		}
	} else if (type == EV_MSC && which == UD_TOUCH &&
	    ud_pd.scantime.size) {
		UD_SETBIT(b, MSC_TIMESTAMP);
	}
}

static bool
ud_absinfo(int which, int code, struct input_absinfo *ai)
{
	bzero(ai, sizeof (*ai));
	if (which == UD_PEN) {
		switch (code) {
		case ABS_X:
			ai->minimum = ud_pen.xmin;
			ai->maximum = ud_pen.xmax;
			ai->resolution = ud_pen.xres;
			ai->value = ud_pens.x;
			return (true);
		case ABS_Y:
			ai->minimum = ud_pen.ymin;
			ai->maximum = ud_pen.ymax;
			ai->resolution = ud_pen.yres;
			ai->value = ud_pens.y;
			return (true);
		case ABS_PRESSURE:
			ai->maximum = ud_pen.pmax;
			ai->value = ud_pens.pressure;
			return (ud_pen.pressure.size != 0);
		case ABS_TILT_X:
		case ABS_TILT_Y:
			ai->minimum = ud_pen.tmin;
			ai->maximum = ud_pen.tmax;
			ai->resolution = ud_pen.tres;
			ai->value = code == ABS_TILT_X ? ud_pens.xtilt :
			    ud_pens.ytilt;
			return (ud_pen.xtilt.size != 0);
		}
		return (false);
	}
	switch (code) {
	case ABS_X:
	case ABS_MT_POSITION_X:
		ai->minimum = ud_pd.xmin;
		ai->maximum = ud_pd.xmax;
		ai->resolution = ud_pd.xres;
		ai->value = code == ABS_X ? ud_ps.stx : 0;
		return (true);
	case ABS_Y:
	case ABS_MT_POSITION_Y:
		ai->minimum = ud_pd.ymin;
		ai->maximum = ud_pd.ymax;
		ai->resolution = ud_pd.yres;
		ai->value = code == ABS_Y ? ud_ps.sty : 0;
		return (true);
	case ABS_MT_SLOT:
		ai->maximum = ud_ps.nslots - 1;
		ai->value = ud_ps.slot;
		return (true);
	case ABS_MT_TRACKING_ID:
		ai->minimum = -1;
		ai->maximum = 0xffff;
		return (true);
	}
	return (false);
}

/* EVIOCGKEY: the keys down now */
static void
ud_keys(int which, uint8_t *b, size_t max)
{
	bzero(b, max);
	if (which == UD_TOUCH) {
		if (ud_ps.ntouch > 0)
			UD_SETBIT(b, BTN_TOUCH);
		return;
	}
	if (ud_pens.tool != 0)
		UD_SETBIT(b, ud_pens.tool);
	if (ud_pens.touch)
		UD_SETBIT(b, BTN_TOUCH);
	if (ud_pens.stylus)
		UD_SETBIT(b, BTN_STYLUS);
	if (ud_pens.stylus2)
		UD_SETBIT(b, BTN_STYLUS2);
}

/* EVIOCGMTSLOTS: the code in, the slot values out (touchscreen only) */
static int
ud_mtslots(intptr_t arg, size_t ulen, int mode)
{
	int32_t v[1 + PTP_MAX_SLOTS];
	uint32_t code;
	int s, ns;

	if (ulen < sizeof (code) ||
	    ddi_copyin((void *)arg, &code, sizeof (code), mode) != 0)
		return (EFAULT);
	ns = MIN((ulen - sizeof (code)) / sizeof (int32_t), PTP_MAX_SLOTS);
	bzero(v, sizeof (v));
	v[0] = (int32_t)code;
	mutex_enter(&ud_mutex);
	for (s = 0; s < ns; s++) {
		if (s >= ud_ps.nslots)
			v[1 + s] = code == ABS_MT_TRACKING_ID ? -1 : 0;
		else if (code == ABS_MT_TRACKING_ID)
			v[1 + s] = ud_ps.s[s].tid;
		else if (code == ABS_MT_POSITION_X)
			v[1 + s] = ud_ps.s[s].x;
		else if (code == ABS_MT_POSITION_Y)
			v[1 + s] = ud_ps.s[s].y;
	}
	mutex_exit(&ud_mutex);
	return (ddi_copyout(v, (void *)arg, sizeof (code) + ns *
	    sizeof (int32_t), mode) ? EFAULT : 0);
}

/*
 * The evdev ioctls libevdev uses, decoded as tphkey and ihid do: group
 * 'E', number in the low byte, the buffer length in bits 16-28 for the
 * variable ones.
 */
static int
ud_ioctl(dev_t dev, int cmd, intptr_t arg, int mode, cred_t *cr, int *rval)
{
	ud_client_t *cl = ud_client(dev);
	int which = ud_dev(dev) == &ud_ev[UD_PEN] ? UD_PEN : UD_TOUCH;
	size_t ulen = ((uint32_t)cmd >> 16) & 0x1fff;
	int nr = cmd & 0xff, ver = EV_VERSION;
	uint8_t buf[KEY_CNT / 8];
	struct input_id id = { BUS_USB, 0x056a, ud_pid, 0 };
	struct input_absinfo ai;
	const char *name = ud_names[which];
	bool ok;

	_NOTE(ARGUNUSED(cr, rval));
	if (cl == NULL)
		return (ENXIO);
	if (((cmd >> 8) & 0xff) != 'E')
		return (ENOTTY);
	switch (cmd) {
	case EVIOCGVERSION:
		return (ddi_copyout(&ver, (void *)arg, sizeof (ver), mode) ?
		    EFAULT : 0);
	case EVIOCGID:
		return (ddi_copyout(&id, (void *)arg, sizeof (id), mode) ?
		    EFAULT : 0);
	case EVIOCGRAB:
	case EVIOCSCLOCKID:
		return (0);
	case EVIOCREVOKE:
		mutex_enter(&ud_mutex);
		cl->cl_revoked = true;
		cv_broadcast(&ud_cv);
		mutex_exit(&ud_mutex);
		pollwakeup(&cl->cl_ph, POLLERR);
		return (0);
	}
	switch (nr) {
	case 0x06:	/* EVIOCGNAME */
		return (ddi_copyout(name, (void *)arg, MIN(strlen(name) + 1,
		    ulen), mode) ? EFAULT : 0);
	case 0x07:	/* EVIOCGPHYS */
	case 0x08:	/* EVIOCGUNIQ: none */
		return (ENOENT);
	case 0x09:	/* EVIOCGPROP: direct (on the screen) */
		bzero(buf, sizeof (buf));
		UD_SETBIT(buf, INPUT_PROP_DIRECT);
		return (ddi_copyout(buf, (void *)arg, MIN(INPUT_PROP_CNT / 8,
		    ulen), mode) ? EFAULT : 0);
	case 0x0a:	/* EVIOCGMTSLOTS */
		return (which == UD_TOUCH ? ud_mtslots(arg, ulen, mode) :
		    EINVAL);
	case 0x18:	/* EVIOCGKEY */
		mutex_enter(&ud_mutex);
		ud_keys(which, buf, sizeof (buf));
		mutex_exit(&ud_mutex);
		return (ddi_copyout(buf, (void *)arg, MIN(sizeof (buf), ulen),
		    mode) ? EFAULT : 0);
	case 0x19:	/* EVIOCGLED */
	case 0x1a:	/* EVIOCGSND */
	case 0x1b:	/* EVIOCGSW */
		bzero(buf, sizeof (buf));
		return (ddi_copyout(buf, (void *)arg, MIN(sizeof (buf), ulen),
		    mode) ? EFAULT : 0);
	}
	if (nr >= 0x20 && nr < 0x20 + EV_CNT) {	/* EVIOCGBIT(type) */
		ud_bits(which, nr - 0x20, buf, sizeof (buf));
		return (ddi_copyout(buf, (void *)arg, MIN(sizeof (buf), ulen),
		    mode) ? EFAULT : 0);
	}
	if (nr >= 0x40 && nr < 0x40 + ABS_CNT &&
	    ulen == sizeof (struct input_absinfo)) {	/* EVIOCGABS */
		mutex_enter(&ud_mutex);
		ok = ud_absinfo(which, nr - 0x40, &ai);
		mutex_exit(&ud_mutex);
		if (!ok)
			return (EINVAL);
		return (ddi_copyout(&ai, (void *)arg, sizeof (ai), mode) ?
		    EFAULT : 0);
	}
	return (EINVAL);	/* EVIOCSABS, EVIOCSFF, keymaps, ... */
}

static struct cb_ops ud_cb_ops = {
	ud_open, ud_close, nodev, nodev, nodev,
	ud_read, nodev, ud_ioctl, nodev, nodev, nodev,
	ud_chpoll, ddi_prop_op, NULL, D_NEW | D_MP, CB_REV,
	nodev, nodev
};

static struct dev_ops ud_ops = {
	DEVO_REV, 0, ud_getinfo, nulldev, nulldev, ud_attach,
	ud_detach, nodev, &ud_cb_ops, NULL, NULL,
	ddi_quiesce_not_needed
};

static struct modldrv ud_modldrv = {
	&mod_driverops, "USB HID touchscreen + pen (evdev)", &ud_ops
};

static struct modlinkage ud_modlinkage = {
	MODREV_1, { &ud_modldrv, NULL }
};

int
_init(void)
{
	int e;

	mutex_init(&ud_mutex, NULL, MUTEX_DRIVER, NULL);
	cv_init(&ud_cv, NULL, CV_DRIVER, NULL);
	if ((e = mod_install(&ud_modlinkage)) != 0) {
		cv_destroy(&ud_cv);
		mutex_destroy(&ud_mutex);
	}
	return (e);
}

int
_fini(void)
{
	int e, w, c;

	if ((e = mod_remove(&ud_modlinkage)) != 0)
		return (e);
	for (w = 0; w < 2; w++)
		for (c = 0; c < UD_MAX_CLIENTS; c++)
			if (ud_ev[w].ue_cl[c].cl_q != NULL)
				kmem_free(ud_ev[w].ue_cl[c].cl_q, UD_QLEN *
				    sizeof (struct input_event));
	cv_destroy(&ud_cv);
	mutex_destroy(&ud_mutex);
	return (0);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&ud_modlinkage, mi));
}
