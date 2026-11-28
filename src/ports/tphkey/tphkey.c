/*
 * tphkey -- ThinkPad HKEY hotkeys as an evdev keyboard, for the X1 Extreme
 * Gen 5 (lixi) and ThinkPads like it.
 *
 * On these ThinkPads the mic-mute, brightness, display, airplane, F9-F12 and
 * Fn+PrtSc keys never reach the PS/2 keyboard. The EC raises an ACPI query,
 * the firmware's _Qxx method queues an event code in the HKEY device
 * (\_SB.PC00.LPCB.EC.HKEY, LEN0268) with MHKQ, and notifies HKEY with 0x80.
 * The OS drains the queue with MHKP. Linux's thinkpad_acpi turns those codes
 * into keys on an input device. This driver does the same on illumos:
 *
 *   - At attach it opens the firmware's key mask. MHKQ drops a 0x10xx event
 *     unless its bit is set in DHKN, which powers on as 0x0808. HKEY.MHKM(n, 1)
 *     sets bit n-1, as thinkpad_acpi's hotkey_mask_set() does. It does NOT
 *     call MHKC: tzmon (patch 0002) already sets DHKC on every ThinkPad, and
 *     that changes how the firmware reports thermal alarms, which is tzmon's
 *     business.
 *   - It drains MHKP from an ACPICA *global* device-notify handler.
 *     AcpiEvNotifyDispatch runs the global handler before any per-device
 *     handler, so tphkey empties the queue before tzmon's HKEY handler runs,
 *     whichever attached first. tzmon then finds the queue empty, so the
 *     thermal alarm warnings it used to log are logged here, word for word.
 *   - It is an evdev device: the minor "event" (node type ddi_input:evdev,
 *     /dev/input/event<N> by devlink.tab) speaks the evdev read/ioctl
 *     protocol libevdev needs, like ihid's touchpad node. cosmic-comp's
 *     libinput path backend adds every /dev/input/event* through seatd, and
 *     solnix's libudev reports this node as ID_INPUT_KEY (the udev-properties
 *     devinfo property), so libinput treats it as a keyboard. XF86 keysyms
 *     follow from the evdev codes through xkb, as on Linux.
 *   - The F4 LED follows the mic-mute key (HKEY.MMTS: 2 on, 0 off, the values
 *     thinkpad_acpi uses). It starts off at attach.
 *   - Text attribute nodes, the sysfs files thinkpad_acpi adds, for the
 *     keyboard light (HKEY.MLCG/MLCS) and the battery's charge thresholds
 *     (HKEY.BCTG/BCCS, BCSG/BCSS): tphkey_attr.h has the names, the text
 *     format and the HKEY argument layout. Each node is made only when the
 *     firmware reports the feature, as thinkpad_acpi registers them.
 *
 * Clients: each open of "event" clones a minor of its own, like ihid, so
 * libinput and an evcat-style debugging reader can share the device. Opens
 * need privilege (seatd is root). EVIOCREVOKE (seatd, on a VT switch) marks a
 * client revoked: its reads return ENODEV.
 *
 * The key table is tphkey_map.c, which tphkey_map_test.c checks on any host.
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
#include <sys/sdt.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/acpi/acpi.h>
#include <sys/acpica.h>
/* acpica.h has its own BUS_PCI/BUS_ISA (unused here); evdev/input.h wins */
#undef	BUS_PCI
#undef	BUS_ISA
#include "../touchpad/evdev/input.h"
#include "tphkey_map.h"
#include "tphkey_attr.h"

#define	TPHKEY_MAX_CLIENTS	8
#define	TPHKEY_QLEN		256	/* events per client */
#define	TPHKEY_MAX_DRAIN	16	/* MHKP calls per notify, as tzmon */
#define	TPHKEY_NOTIFY		0x80	/* HKEY: an event is queued */
#define	TPHKEY_EV_MICMUTE	0x101b
#define	TPHKEY_CLONE(m)		((m) >> 8)	/* 0 = the node, else client + 1 */

/* libevdev reads 24-byte events: an LP64 struct timeval + 8 bytes */
CTASSERT(sizeof (struct input_event) == 24);

typedef struct tphkey_client {
	bool			cl_open;
	bool			cl_revoked;
	bool			cl_dropped;	/* send SYN_DROPPED next */
	uint_t			cl_head;	/* next to read */
	uint_t			cl_count;
	struct input_event	cl_q[TPHKEY_QLEN];
	struct pollhead		cl_ph;
} tphkey_client_t;

static dev_info_t	*tphkey_dip;
static ACPI_HANDLE	tphkey_hkey;
static bool		tphkey_global;	/* the global handler is ours */
static bool		tphkey_micled;	/* F4 LED state */
static kmutex_t		tphkey_mutex;
static kcondvar_t	tphkey_cv;
static tphkey_client_t	tphkey_cl[TPHKEY_MAX_CLIENTS];
static kmutex_t		tphkey_attr_mutex;	/* orders the HKEY attr calls */

/*
 * The attribute nodes (tphkey_attr.h), in minor order: the minor name,
 * the node type devlink.tab links by (pkgs/illumos/default.nix,
 * mkTphkeyDriversDb), and the HKEY methods that read and write it.
 */
static const struct tphkey_attr {
	const char	*a_name;
	const char	*a_type;
	char		*a_get;
	char		*a_set;		/* NULL: read-only */
} tphkey_attrs[] = {
	[TPHKEY_A_KBD] = { "brightness", "ddi_tphkey:kbd_backlight",
	    "MLCG", "MLCS" },
	[TPHKEY_A_KBD_MAX] = { "max_brightness", "ddi_tphkey:kbd_backlight",
	    "MLCG", NULL },
	[TPHKEY_A_START] = { "charge_control_start_threshold",
	    "ddi_tphkey:battery", "BCTG", "BCCS" },
	[TPHKEY_A_STOP] = { "charge_control_end_threshold",
	    "ddi_tphkey:battery", "BCSG", "BCSS" },
};

/*
 * Queue one key press and release, each followed by SYN_REPORT, to every
 * open client. The hotkeys have no release of their own, so the release
 * follows the press at once, as thinkpad_acpi's sparse_keymap autorelease
 * does. A full client loses the event and gets SYN_DROPPED, after which
 * libevdev resyncs with the EVIOCG* ioctls.
 */
static void
tphkey_send_key(int key)
{
	static const int vals[4][3] = {
		{ EV_KEY, 0, 1 }, { EV_SYN, SYN_REPORT, 0 },
		{ EV_KEY, 0, 0 }, { EV_SYN, SYN_REPORT, 0 } };
	hrtime_t now = gethrtime();
	int c, i;

	mutex_enter(&tphkey_mutex);
	for (c = 0; c < TPHKEY_MAX_CLIENTS; c++) {
		tphkey_client_t *cl = &tphkey_cl[c];

		if (!cl->cl_open || cl->cl_revoked)
			continue;
		if (cl->cl_count + 4 + (cl->cl_dropped ? 1 : 0) > TPHKEY_QLEN) {
			cl->cl_dropped = true;
			continue;
		}
		for (i = cl->cl_dropped ? -1 : 0; i < 4; i++) {
			struct input_event *ie = &cl->cl_q[(cl->cl_head +
			    cl->cl_count++) % TPHKEY_QLEN];

			ie->time.tv_sec = now / NANOSEC;
			ie->time.tv_usec = (now % NANOSEC) / 1000;
			ie->type = i < 0 ? EV_SYN : vals[i][0];
			ie->code = i < 0 ? SYN_DROPPED :
			    (vals[i][0] == EV_KEY ? key : vals[i][1]);
			ie->value = i < 0 ? 0 : vals[i][2];
		}
		cl->cl_dropped = false;
	}
	cv_broadcast(&tphkey_cv);
	mutex_exit(&tphkey_mutex);
	for (c = 0; c < TPHKEY_MAX_CLIENTS; c++)
		pollwakeup(&tphkey_cl[c].cl_ph, POLLIN | POLLRDNORM);
}

/* Call HKEY.<method>(a, b) with integer arguments; the result is ignored. */
static ACPI_STATUS
tphkey_call2(char *method, int argc, int a, int b)
{
	ACPI_OBJECT arg[2];
	ACPI_OBJECT_LIST args;

	arg[0].Type = arg[1].Type = ACPI_TYPE_INTEGER;
	arg[0].Integer.Value = a;
	arg[1].Integer.Value = b;
	args.Count = argc;
	args.Pointer = arg;
	return (AcpiEvaluateObject(tphkey_hkey, method, &args, NULL));
}

/*
 * Call HKEY.<method>(arg) and return its integer result in *ret. Every
 * attribute method takes one argument (MLCG and the battery gets ignore
 * it or take the battery number), as thinkpad_acpi calls them.
 */
static int
tphkey_call1(char *method, uint32_t arg, uint32_t *ret)
{
	ACPI_OBJECT in, out;
	ACPI_OBJECT_LIST args = { 1, &in };
	ACPI_BUFFER rb = { sizeof (out), &out };

	in.Type = ACPI_TYPE_INTEGER;
	in.Integer.Value = arg;
	if (ACPI_FAILURE(AcpiEvaluateObjectTyped(tphkey_hkey, method, &args,
	    &rb, ACPI_TYPE_INTEGER)))
		return (EIO);
	*ret = (uint32_t)out.Integer.Value;
	return (0);
}

/* The current value of attribute a (tphkey_attr.h's decode). */
static int
tphkey_attr_get(uint32_t a, uint32_t *val)
{
	uint32_t ret;
	int e;

	if (a == TPHKEY_A_KBD_MAX) {
		*val = TPHKEY_KBD_MAX;
		return (0);
	}
	if ((e = tphkey_call1(tphkey_attrs[a].a_get,
	    a == TPHKEY_A_KBD ? 0 : TPHKEY_BAT_PRIMARY, &ret)) != 0)
		return (e);
	return (a == TPHKEY_A_KBD ? tphkey_kbd_decode(ret, val) :
	    tphkey_bat_decode(a, ret, val));
}

/*
 * Set attribute a to val. A threshold is checked against the other one's
 * current value, so the pair can never cross, and the attr mutex keeps two
 * writers from passing that check together.
 */
static int
tphkey_attr_set(uint32_t a, uint32_t val)
{
	uint32_t other = 0, arg, ret;
	int e;

	mutex_enter(&tphkey_attr_mutex);
	if (a == TPHKEY_A_KBD) {
		e = tphkey_kbd_encode(val, &arg);
	} else if ((e = tphkey_attr_get(a == TPHKEY_A_START ? TPHKEY_A_STOP :
	    TPHKEY_A_START, &other)) == 0) {
		e = tphkey_bat_encode(a, val, other, &arg);
	}
	if (e == 0 && (e = tphkey_call1(tphkey_attrs[a].a_set, arg,
	    &ret)) == 0 && (ret & TPHKEY_ACPI_ERR) != 0)
		e = EIO;
	mutex_exit(&tphkey_attr_mutex);
	return (e);
}

static void
tphkey_set_micled(bool on)
{
	if (ACPI_SUCCESS(tphkey_call2("MMTS", 1, on ? 2 : 0, 0)))
		tphkey_micled = on;
}

/*
 * The thermal alarms tzmon's HKEY handler logs (patch 0002), logged here
 * the same way because this driver empties the queue first. Returns true
 * when ev is one of them.
 */
static bool
tphkey_thermal(int ev)
{
	char *what;

	switch (ev) {
	case 0x6011:
		what = "battery is too hot";
		break;
	case 0x6012:
		what = "battery is critically hot";
		break;
	case 0x6021:
		what = "a sensor is too hot";
		break;
	case 0x6022:
		what = "a sensor is critically hot";
		break;
	default:
		return (false);
	}
	cmn_err(CE_WARN, "tzmon: ThinkPad thermal alarm: %s", what);
	return (true);
}

/*
 * ACPI notify handler: on HKEY's 0x80, drain MHKP. Keys go to the clients,
 * thermal alarms to the log, and everything else to the tphkey-event probe,
 * which carries the raw code and the key it mapped to (0 for none).
 */
/*ARGSUSED*/
static void
tphkey_notify(ACPI_HANDLE obj, UINT32 val, void *ctx)
{
	int i, ev, key;

	if (obj != tphkey_hkey || val != TPHKEY_NOTIFY)
		return;
	for (i = 0; i < TPHKEY_MAX_DRAIN; i++) {
		if (acpica_eval_int(obj, "MHKP", &ev) != AE_OK || ev == 0)
			break;
		key = tphkey_key(ev);
		DTRACE_PROBE2(tphkey__event, int, ev, int, key);
		if (tphkey_thermal(ev) || key == 0)
			continue;
		if (ev == TPHKEY_EV_MICMUTE)
			tphkey_set_micled(!tphkey_micled);
		tphkey_send_key(key);
	}
}

/* AcpiGetDevices callback: the first HKEY device found */
/*ARGSUSED*/
static ACPI_STATUS
tphkey_find_cb(ACPI_HANDLE obj, UINT32 nest, void *ctx, void **rv)
{
	*(ACPI_HANDLE *)ctx = obj;
	return (AE_CTRL_TERMINATE);
}

/*
 * Find HKEY, open the key mask, and install the notify handler (global if
 * that slot is free, else on HKEY itself, where tzmon may then drain first:
 * logged, as the keys then depend on attach order).
 */
static int
tphkey_hkey_init(void)
{
	static char *hids[] = { "LEN0268", "LEN0068", "IBM0068", NULL };
	unsigned mask = tphkey_mask();
	int i;

	for (i = 0; hids[i] != NULL && tphkey_hkey == NULL; i++)
		(void) AcpiGetDevices(hids[i], tphkey_find_cb, &tphkey_hkey,
		    NULL);
	if (tphkey_hkey == NULL)
		return (ENODEV);
	for (i = 0; i < 32; i++) {
		if ((mask & (1U << i)) != 0 &&
		    ACPI_FAILURE(tphkey_call2("MHKM", 2, i + 1, 1)))
			cmn_err(CE_NOTE, "!tphkey: MHKM(%d, 1) failed", i + 1);
	}
	if (ACPI_SUCCESS(AcpiInstallNotifyHandler(ACPI_ROOT_OBJECT,
	    ACPI_DEVICE_NOTIFY, tphkey_notify, NULL))) {
		tphkey_global = true;
	} else if (ACPI_SUCCESS(AcpiInstallNotifyHandler(tphkey_hkey,
	    ACPI_DEVICE_NOTIFY, tphkey_notify, NULL))) {
		cmn_err(CE_WARN, "tphkey: the global ACPI notify slot is taken; "
		    "hotkeys may be lost to tzmon");
	} else {
		tphkey_hkey = NULL;
		return (EIO);
	}
	tphkey_set_micled(false);
	return (0);
}

static void
tphkey_hkey_fini(void)
{
	if (tphkey_hkey == NULL)
		return;
	(void) AcpiRemoveNotifyHandler(tphkey_global ? ACPI_ROOT_OBJECT :
	    tphkey_hkey, ACPI_DEVICE_NOTIFY, tphkey_notify);
	tphkey_set_micled(false);
	tphkey_global = false;
	tphkey_hkey = NULL;
}

/*
 * Make the attribute nodes the firmware supports: a node whose get
 * method is missing or reports no support is left out (logged), as
 * thinkpad_acpi registers only what kbdlight_init() and
 * tpacpi_battery_probe() find. A failure here costs that node only.
 */
static void
tphkey_attr_init(dev_info_t *dip)
{
	uint32_t a, v;
	int e;

	for (a = TPHKEY_A_KBD; TPHKEY_A_IS(a); a++) {
		if ((e = tphkey_attr_get(a == TPHKEY_A_KBD_MAX ? TPHKEY_A_KBD :
		    a, &v)) != 0) {
			cmn_err(CE_NOTE, "!tphkey: no %s (%s: %d)",
			    tphkey_attrs[a].a_name, tphkey_attrs[a].a_get, e);
			continue;
		}
		if (ddi_create_minor_node(dip, (char *)tphkey_attrs[a].a_name,
		    S_IFCHR, a, (char *)tphkey_attrs[a].a_type, 0) !=
		    DDI_SUCCESS)
			cmn_err(CE_WARN, "tphkey: cannot make the %s node",
			    tphkey_attrs[a].a_name);
	}
}

static int
tphkey_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	static char *props[] = { "ID_INPUT=1", "ID_INPUT_KEY=1" };
	int e;

	if (cmd != DDI_ATTACH)
		return (cmd == DDI_RESUME ? DDI_SUCCESS : DDI_FAILURE);
	if (ddi_get_instance(dip) != 0 || tphkey_dip != NULL)
		return (DDI_FAILURE);
	if ((e = tphkey_hkey_init()) != 0) {
		/* not a ThinkPad (ENODEV) is normal; say so only in the log */
		cmn_err(e == ENODEV ? CE_NOTE : CE_WARN,
		    "!tphkey: no ThinkPad HKEY interface (%d)", e);
		return (DDI_FAILURE);
	}
	/* /dev/input/event<N> (devlink.tab: ddi_input:evdev) */
	if (ddi_create_minor_node(dip, "event", S_IFCHR, 0,
	    "ddi_input:evdev", 0) != DDI_SUCCESS) {
		tphkey_hkey_fini();
		return (DDI_FAILURE);
	}
	tphkey_attr_init(dip);
	/* what the solnix libudev reports for the node */
	(void) ddi_prop_update_string_array(DDI_DEV_T_NONE, dip,
	    "udev-properties", props, 2);
	tphkey_dip = dip;
	ddi_report_dev(dip);
	cmn_err(CE_NOTE, "!tphkey: ThinkPad hotkeys on %s, mask 0x%08x%s",
	    ddi_get_name_addr(dip) == NULL ? "pseudo" : ddi_get_name_addr(dip),
	    tphkey_mask(), tphkey_global ? "" : " (per-device notify)");
	return (DDI_SUCCESS);
}

static int
tphkey_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	int c;

	if (cmd != DDI_DETACH)
		return (cmd == DDI_SUSPEND ? DDI_SUCCESS : DDI_FAILURE);
	mutex_enter(&tphkey_mutex);
	for (c = 0; c < TPHKEY_MAX_CLIENTS; c++) {
		if (tphkey_cl[c].cl_open) {
			mutex_exit(&tphkey_mutex);
			return (DDI_FAILURE);
		}
	}
	mutex_exit(&tphkey_mutex);
	tphkey_hkey_fini();
	ddi_remove_minor_node(dip, NULL);
	ddi_prop_remove_all(dip);
	tphkey_dip = NULL;
	return (DDI_SUCCESS);
}

/*ARGSUSED*/
static int
tphkey_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **res)
{
	switch (cmd) {
	case DDI_INFO_DEVT2DEVINFO:
		*res = tphkey_dip;
		return (tphkey_dip == NULL ? DDI_FAILURE : DDI_SUCCESS);
	case DDI_INFO_DEVT2INSTANCE:
		*res = (void *)0;
		return (DDI_SUCCESS);
	default:
		return (DDI_FAILURE);
	}
}

/* The client of a clone minor, or NULL for the node's own minor. */
static tphkey_client_t *
tphkey_client(dev_t dev)
{
	minor_t c = TPHKEY_CLONE(getminor(dev));

	if (c == 0 || c > TPHKEY_MAX_CLIENTS)
		return (NULL);
	return (&tphkey_cl[c - 1]);
}

/*
 * Each open of the node gets a clone minor of its own (client c has minor
 * (c + 1) << 8), so every reader has its own queue.
 */
/*ARGSUSED*/
static int
tphkey_open(dev_t *devp, int flag, int otyp, cred_t *cr)
{
	int c;

	if (otyp != OTYP_CHR)
		return (ENXIO);
	/* an attribute: no clone; the node's mode decides who opens it */
	if (TPHKEY_A_IS(getminor(*devp)))
		return ((flag & FWRITE) != 0 &&
		    tphkey_attrs[getminor(*devp)].a_set == NULL ? EACCES : 0);
	if (getminor(*devp) != 0)
		return (ENXIO);
	if (drv_priv(cr) != 0)
		return (EPERM);
	mutex_enter(&tphkey_mutex);
	for (c = 0; c < TPHKEY_MAX_CLIENTS && tphkey_cl[c].cl_open; c++)
		;
	if (c == TPHKEY_MAX_CLIENTS) {
		mutex_exit(&tphkey_mutex);
		return (EBUSY);
	}
	tphkey_cl[c].cl_open = true;
	tphkey_cl[c].cl_revoked = false;
	tphkey_cl[c].cl_dropped = false;
	tphkey_cl[c].cl_head = tphkey_cl[c].cl_count = 0;
	mutex_exit(&tphkey_mutex);
	*devp = makedevice(getmajor(*devp), (minor_t)(c + 1) << 8);
	return (0);
}

/*ARGSUSED*/
static int
tphkey_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	tphkey_client_t *cl = tphkey_client(dev);

	if (cl == NULL)
		return (0);
	mutex_enter(&tphkey_mutex);
	cl->cl_open = false;
	cl->cl_count = 0;
	cv_broadcast(&tphkey_cv);
	mutex_exit(&tphkey_mutex);
	pollhead_clean(&cl->cl_ph);
	return (0);
}

/*
 * read(9E) of an attribute: "<value>\n" from the file offset, then EOF,
 * as a sysfs file reads.
 */
static int
tphkey_attr_read(uint32_t a, struct uio *uio)
{
	char buf[TPHKEY_TEXTMAX];
	uint32_t v;
	size_t n;
	offset_t off = uio->uio_loffset;
	int e;

	if ((e = tphkey_attr_get(a, &v)) != 0)
		return (e);
	n = tphkey_format(v, buf);
	if (off < 0)
		return (EINVAL);
	if ((size_t)off >= n)
		return (0);
	return (uiomove(buf + off, MIN(n - (size_t)off, uio->uio_resid),
	    UIO_READ, uio));
}

/*
 * write(9E) of an attribute: the whole value in one write, decimal, as
 * sysfs's kstrtoul parses it. EINVAL for bad text or a value out of
 * range, EIO when the firmware refuses it.
 */
/*ARGSUSED*/
static int
tphkey_write(dev_t dev, struct uio *uio, cred_t *cr)
{
	char buf[TPHKEY_TEXTMAX];
	size_t n = uio->uio_resid;
	uint32_t a = getminor(dev), v;
	int e;

	if (!TPHKEY_A_IS(a) || tphkey_attrs[a].a_set == NULL)
		return (ENXIO);
	if (n == 0 || n >= sizeof (buf))
		return (EINVAL);
	if ((e = uiomove(buf, n, UIO_WRITE, uio)) != 0)
		return (e);
	if ((e = tphkey_parse(buf, n, &v)) != 0)
		return (e);
	return (tphkey_attr_set(a, v));
}

/*
 * Whole input_events only. Blocks for the first event unless the open was
 * non-blocking (libinput's is), as evdev does.
 */
/*ARGSUSED*/
static int
tphkey_read(dev_t dev, struct uio *uio, cred_t *cr)
{
	tphkey_client_t *cl = tphkey_client(dev);
	struct input_event ie;
	int e = 0;

	if (TPHKEY_A_IS(getminor(dev)))
		return (tphkey_attr_read(getminor(dev), uio));
	if (cl == NULL)
		return (ENXIO);
	if (uio->uio_resid < sizeof (ie))
		return (EINVAL);
	mutex_enter(&tphkey_mutex);
	while (cl->cl_count == 0 && !cl->cl_revoked) {
		if (uio->uio_fmode & (FNDELAY | FNONBLOCK)) {
			mutex_exit(&tphkey_mutex);
			return (EAGAIN);
		}
		if (cv_wait_sig(&tphkey_cv, &tphkey_mutex) == 0) {
			mutex_exit(&tphkey_mutex);
			return (EINTR);
		}
	}
	if (cl->cl_revoked) {
		mutex_exit(&tphkey_mutex);
		return (ENODEV);
	}
	while (e == 0 && cl->cl_count > 0 && uio->uio_resid >= sizeof (ie)) {
		ie = cl->cl_q[cl->cl_head];
		cl->cl_head = (cl->cl_head + 1) % TPHKEY_QLEN;
		cl->cl_count--;
		mutex_exit(&tphkey_mutex);
		e = uiomove(&ie, sizeof (ie), UIO_READ, uio);
		mutex_enter(&tphkey_mutex);
	}
	mutex_exit(&tphkey_mutex);
	return (e);
}

/*ARGSUSED*/
static int
tphkey_chpoll(dev_t dev, short events, int anyyet, short *reventsp,
    struct pollhead **phpp)
{
	tphkey_client_t *cl = tphkey_client(dev);

	if (cl == NULL)
		return (ENXIO);
	mutex_enter(&tphkey_mutex);
	*reventsp = 0;
	if (cl->cl_revoked)
		*reventsp = POLLERR;
	else if (cl->cl_count > 0)
		*reventsp = events & (POLLIN | POLLRDNORM);
	mutex_exit(&tphkey_mutex);
	if ((*reventsp == 0 && !anyyet) || (events & POLLET))
		*phpp = &cl->cl_ph;
	return (0);
}

/* EVIOCGBIT(type): the types (EV_SYN, EV_KEY) or the keys of the map. */
static void
tphkey_bits(int type, uint8_t *b, size_t max)
{
	const tphkey_map_t *m;
	unsigned i;

	bzero(b, max);
	if (type == 0) {
		b[0] = (1 << EV_SYN) | (1 << EV_KEY);
	} else if (type == EV_KEY) {
		for (i = 0; (m = tphkey_map_entry(i)) != NULL; i++) {
			if (m->key / 8 < max)
				b[m->key / 8] |= 1 << (m->key % 8);
		}
	}
}

/*
 * The evdev ioctls libevdev uses, decoded as ihid does: group 'E', number
 * in the low byte, the buffer length in bits 16-28 for the variable ones.
 */
/*ARGSUSED*/
static int
tphkey_ioctl(dev_t dev, int cmd, intptr_t arg, int mode, cred_t *cr,
    int *rval)
{
	tphkey_client_t *cl = tphkey_client(dev);
	size_t ulen = ((uint32_t)cmd >> 16) & 0x1fff;
	int nr = cmd & 0xff, ver = EV_VERSION;
	uint8_t buf[KEY_CNT / 8];
	struct input_id id = { BUS_HOST, 0x17aa, 0x5054, 0x4101 };
	static const char name[] = "ThinkPad Extra Buttons";
	static const char phys[] = "thinkpad_acpi/input0";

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
		mutex_enter(&tphkey_mutex);
		cl->cl_revoked = true;
		cv_broadcast(&tphkey_cv);
		mutex_exit(&tphkey_mutex);
		pollwakeup(&cl->cl_ph, POLLERR);
		return (0);
	}
	switch (nr) {
	case 0x06:	/* EVIOCGNAME */
		return (ddi_copyout(name, (void *)arg, MIN(sizeof (name), ulen),
		    mode) ? EFAULT : 0);
	case 0x07:	/* EVIOCGPHYS */
		return (ddi_copyout(phys, (void *)arg, MIN(sizeof (phys), ulen),
		    mode) ? EFAULT : 0);
	case 0x08:	/* EVIOCGUNIQ: none */
		return (ENOENT);
	case 0x09:	/* EVIOCGPROP: none */
	case 0x18:	/* EVIOCGKEY: every key is up between events */
	case 0x19:	/* EVIOCGLED */
	case 0x1a:	/* EVIOCGSND */
	case 0x1b:	/* EVIOCGSW */
		bzero(buf, sizeof (buf));
		return (ddi_copyout(buf, (void *)arg, MIN(sizeof (buf), ulen),
		    mode) ? EFAULT : 0);
	}
	if (nr >= 0x20 && nr < 0x20 + EV_CNT) {	/* EVIOCGBIT(type) */
		tphkey_bits(nr - 0x20, buf, sizeof (buf));
		return (ddi_copyout(buf, (void *)arg, MIN(sizeof (buf), ulen),
		    mode) ? EFAULT : 0);
	}
	return (EINVAL);	/* EVIOCGABS and the rest: not this device */
}

static struct cb_ops tphkey_cb_ops = {
	tphkey_open, tphkey_close, nodev, nodev, nodev,
	tphkey_read, tphkey_write, tphkey_ioctl, nodev, nodev, nodev,
	tphkey_chpoll, ddi_prop_op, NULL, D_NEW | D_MP, CB_REV,
	nodev, nodev
};

static struct dev_ops tphkey_ops = {
	DEVO_REV, 0, tphkey_getinfo, nulldev, nulldev, tphkey_attach,
	tphkey_detach, nodev, &tphkey_cb_ops, NULL, NULL,
	ddi_quiesce_not_needed
};

static struct modldrv tphkey_modldrv = {
	&mod_driverops, "ThinkPad HKEY hotkeys (evdev)", &tphkey_ops
};

static struct modlinkage tphkey_modlinkage = {
	MODREV_1, { &tphkey_modldrv, NULL }
};

int
_init(void)
{
	int e;

	mutex_init(&tphkey_mutex, NULL, MUTEX_DRIVER, NULL);
	mutex_init(&tphkey_attr_mutex, NULL, MUTEX_DRIVER, NULL);
	cv_init(&tphkey_cv, NULL, CV_DRIVER, NULL);
	if ((e = mod_install(&tphkey_modlinkage)) != 0) {
		cv_destroy(&tphkey_cv);
		mutex_destroy(&tphkey_attr_mutex);
		mutex_destroy(&tphkey_mutex);
	}
	return (e);
}

int
_fini(void)
{
	int e;

	if ((e = mod_remove(&tphkey_modlinkage)) == 0) {
		cv_destroy(&tphkey_cv);
		mutex_destroy(&tphkey_attr_mutex);
		mutex_destroy(&tphkey_mutex);
	}
	return (e);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&tphkey_modlinkage, mi));
}
