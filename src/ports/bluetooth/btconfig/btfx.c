/*
 * misc/btfx: a test-only HCI unit that replays recorded transcripts into
 * netbt (solnix, new code). It is not ubt and never touches hardware: it
 * gives netbt one unit per transcript mkfx.sh makes from
 * fixtures/btconfig-up-inquiry.hcx (compiled in by hcx2c.awk), named btfx0,
 * btfx1, ..., so btconfig(8) and libbluetooth can
 * run end to end through sockbt and netbt on a host with no Bluetooth
 * (bluetooth-phase1-plan.md P8; btconfig/fixture-test.sh drives it).
 *
 * The transcript format is netbt/xport_fixture.c's, and so is the replay:
 * a C record is the next command netbt must send (H4 type byte dropped, as
 * ubt does); an E record is released <ms> after the later of the last C
 * before it and the previous E, once every C before it has been matched.
 * Time is real here, so a transcript keeps its delays short. A command that
 * differs from the next C record stops the replay (no more events), which
 * netbt sees as a controller that went silent.
 *
 * A transcript that starts with Intel Read Version (C 05fc01ff) and its
 * reply gets ubt's bootloader gate in enable: btabi_intel_img_type() (the
 * function ubt runs) must read image type 0x03, or enable fails with ENODEV
 * and netbt sends no HCI_Reset. Every `up` replays from the first record.
 *
 * Load it by path for a test (`modload .../btfx` after misc/netbt): it is
 * not in any kernel tree. modunload refuses while a unit is up.
 *
 * Locks: netbt calls enable/disable/output_cmd with bt_lock held, and they
 * take btfx_lock after it. The worker takes only btfx_lock, and drops it
 * around hci_input_event (which takes hci_devlock), so it never waits for
 * bt_lock. disable waits for an in-flight delivery, so no event reaches a
 * unit after its disable returns.
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>
#include "btabi.h"

struct btfx_rec {
	char		kind;		/* 'C' or 'E' */
	uint16_t	line;		/* in the .hcx, for messages */
	uint16_t	delta;		/* E: ms */
	uint16_t	len;
	const uint8_t	*b;
};

struct btfx_fx {
	const char		*name;
	const struct btfx_rec	*rec;
	int			n;
};

#include "btfx_fx.inc"		/* btfx_fixtures[], from hcx2c.awk */

typedef struct btfx {
	struct kshim_device	dev;		/* netbt's device_t: "btfx<N>" */
	struct hci_unit		*unit;
	const struct btfx_fx	*fx;
	int			enabled;
	int			delivering;	/* the worker is inside hci_input_event */
	int			failed;		/* line of the mismatch, or 0 */
	int			next_c;		/* every C below this index is matched */
	int			next_e;		/* the next E to release */
	hrtime_t		anchor;		/* ms */
	struct bt_stats		stats;
} btfx_t;

static btfx_t *btfx_units;
static int btfx_n;
static int btfx_detaching;	/* set under bt_lock: no enable may start */
static int btfx_stop;
static kmutex_t btfx_lock;
static kcondvar_t btfx_cv;	/* work for the worker; a delivery finished */
static taskq_t *btfx_tq;

#define	BTFX_NOW_MS()	(gethrtime() / (NANOSEC / MILLISEC))

/* The next E that may be released (every C before it matched), or NULL. */
static const struct btfx_rec *
btfx_ready(btfx_t *u)
{
	const struct btfx_fx *fx = u->fx;
	int i;

	while (u->next_e < fx->n && fx->rec[u->next_e].kind != 'E')
		u->next_e++;
	if (u->next_e == fx->n)
		return (NULL);
	for (i = u->next_c; i < u->next_e; i++)
		if (fx->rec[i].kind == 'C')
			return (NULL);
	return (&fx->rec[u->next_e]);
}

/* ---- the hci_if netbt calls, all under bt_lock ---- */
static int
btfx_enable(device_t dev)
{
	btfx_t *u = device_private(dev);
	const struct btfx_rec *r = u->fx->rec;
	static const uint8_t rv[] = { 0x05, 0xfc, 0x01, 0xff };
	int img;

	if (btfx_detaching)
		return (ENXIO);
	mutex_enter(&btfx_lock);
	u->next_c = u->next_e = u->failed = 0;
	u->anchor = BTFX_NOW_MS();
	if (u->fx->n >= 2 && r[0].kind == 'C' && r[0].len == sizeof (rv) &&
	    bcmp(r[0].b, rv, sizeof (rv)) == 0 && r[1].kind == 'E') {
		u->next_c = 1;
		u->next_e = 2;
		img = btabi_intel_img_type(r[1].b, r[1].len);
		if (img != 0x03) {
			mutex_exit(&btfx_lock);
			cmn_err(CE_WARN, "%s: controller not operational "
			    "(image type 0x%02x)", dev->xname, img & 0xff);
			return (img < 0 ? EIO : ENODEV);
		}
	}
	u->enabled = 1;
	mutex_exit(&btfx_lock);
	return (0);
}

static void
btfx_disable(device_t dev)
{
	btfx_t *u = device_private(dev);
	int i, was;

	mutex_enter(&btfx_lock);
	was = u->enabled;
	u->enabled = 0;
	while (u->delivering)
		cv_wait(&btfx_cv, &btfx_lock);
	if (was) {
		for (i = 0; i < u->fx->n; i++)
			if ((u->fx->rec[i].kind == 'C' && i >= u->next_c) ||
			    (u->fx->rec[i].kind == 'E' && i >= u->next_e))
				break;
		if (u->failed)
			cmn_err(CE_NOTE, "!%s: replay of %s stopped at line %d",
			    dev->xname, u->fx->name, u->failed);
		else if (i == u->fx->n)
			cmn_err(CE_NOTE, "!%s: replay of %s: all %d records "
			    "consumed", dev->xname, u->fx->name, u->fx->n);
		else
			cmn_err(CE_NOTE, "!%s: replay of %s: line %d not "
			    "consumed", dev->xname, u->fx->name,
			    u->fx->rec[i].line);
	}
	mutex_exit(&btfx_lock);
}

static void
btfx_output_cmd(device_t dev, struct mbuf *m)
{
	btfx_t *u = device_private(dev);
	const struct btfx_fx *fx = u->fx;
	uint8_t buf[HCI_CMD_PKT_SIZE];
	int k, len = m->m_pkthdr.len - 1;

	if (len < 3 || len > (int)sizeof (buf)) {
		m_freem(m);
		return;
	}
	m_copydata(m, 1, len, buf);	/* drop the H4 type byte, as ubt does */
	m_freem(m);
	mutex_enter(&btfx_lock);
	for (k = u->next_c; k < fx->n && fx->rec[k].kind != 'C'; k++)
		;
	if (!u->enabled || u->failed) {
		u->stats.err_tx++;
	} else if (k == fx->n || fx->rec[k].len != len ||
	    bcmp(fx->rec[k].b, buf, len) != 0) {
		u->failed = k < fx->n ? fx->rec[k].line : fx->rec[fx->n - 1].line;
		u->stats.err_tx++;
		cmn_err(CE_WARN, "%s: command %02x%02x does not match %s "
		    "line %d", dev->xname, buf[1], buf[0], fx->name, u->failed);
	} else {
		u->next_c = k + 1;
		if (u->anchor < BTFX_NOW_MS())
			u->anchor = BTFX_NOW_MS();
		u->stats.cmd_tx++;
		u->stats.byte_tx += (uint32_t)len;
		cv_broadcast(&btfx_cv);
	}
	mutex_exit(&btfx_lock);
}

/* No links in phase 1: ACL and SCO packets are counted and dropped. */
static void
btfx_output_data(device_t dev, struct mbuf *m)
{
	btfx_t *u = device_private(dev);

	m_freem(m);
	mutex_enter(&btfx_lock);
	u->stats.err_tx++;
	mutex_exit(&btfx_lock);
}

static void
btfx_stats(device_t dev, struct bt_stats *dest, int flush)
{
	btfx_t *u = device_private(dev);

	mutex_enter(&btfx_lock);
	bcopy(&u->stats, dest, sizeof (*dest));
	if (flush)
		bzero(&u->stats, sizeof (u->stats));
	mutex_exit(&btfx_lock);
}

static const struct hci_if btfx_hci = {
	.enable = btfx_enable,
	.disable = btfx_disable,
	.output_cmd = btfx_output_cmd,
	.output_acl = btfx_output_data,
	.output_sco = btfx_output_data,
	.get_stats = btfx_stats,
	.ipl = IPL_SOFTNET,
};

/*
 * The worker: release each unit's due events, then sleep until the earliest
 * next one is due or a command arrives.
 */
static void
btfx_worker(void *arg)
{
	const struct btfx_rec *r;
	hrtime_t now, wait;
	struct mbuf *m;
	btfx_t *u;
	int i, sent;

	mutex_enter(&btfx_lock);
	while (!btfx_stop) {
		now = BTFX_NOW_MS();
		wait = -1;
		sent = 0;
		for (i = 0; i < btfx_n && !sent; i++) {
			u = &btfx_units[i];
			if (!u->enabled || u->failed || (r = btfx_ready(u)) == NULL)
				continue;
			if (u->anchor + r->delta > now) {
				if (wait < 0 || u->anchor + r->delta - now < wait)
					wait = u->anchor + r->delta - now;
				continue;
			}
			u->next_e++;
			u->anchor = now;
			u->delivering = 1;
			mutex_exit(&btfx_lock);
			m = m_frombuf(HCI_EVENT_PKT, r->b, r->len);
			sent = (m != NULL && hci_input_event(u->unit, m));
			mutex_enter(&btfx_lock);
			if (sent) {
				u->stats.evt_rx++;
				u->stats.byte_rx += r->len;
			} else {
				u->stats.err_rx++;
			}
			u->delivering = 0;
			cv_broadcast(&btfx_cv);
			sent = 1;	/* rescan from the first unit */
		}
		if (sent)
			continue;
		if (wait < 0)
			cv_wait(&btfx_cv, &btfx_lock);
		else
			(void) cv_reltimedwait(&btfx_cv, &btfx_lock,
			    drv_usectohz(wait * MILLISEC), TR_CLOCK_TICK);
	}
	mutex_exit(&btfx_lock);
}

static struct modlmisc btfx_modlmisc = {
	&mod_miscops, "netbt test unit: transcript replay (btfx)"
};

static struct modlinkage btfx_modlinkage = {
	MODREV_1, { &btfx_modlmisc, NULL }
};

static void
btfx_teardown(void)
{
	int i;

	for (i = 0; i < btfx_n; i++)
		if (btfx_units[i].unit != NULL)
			hci_detach_pcb(btfx_units[i].unit);
	mutex_enter(&btfx_lock);
	btfx_stop = 1;
	cv_broadcast(&btfx_cv);
	mutex_exit(&btfx_lock);
	taskq_destroy(btfx_tq);		/* waits for the worker */
	kmem_free(btfx_units, sizeof (btfx_t) * btfx_n);
	cv_destroy(&btfx_cv);
	mutex_destroy(&btfx_lock);
}

int
_init(void)
{
	btfx_t *u;
	int e, i;

	btfx_n = sizeof (btfx_fixtures) / sizeof (btfx_fixtures[0]);
	mutex_init(&btfx_lock, NULL, MUTEX_DRIVER, NULL);
	cv_init(&btfx_cv, NULL, CV_DRIVER, NULL);
	btfx_units = kmem_zalloc(sizeof (btfx_t) * btfx_n, KM_SLEEP);
	btfx_stop = btfx_detaching = 0;
	btfx_tq = taskq_create("btfx", 1, minclsyspri, 1, 1, 0);
	(void) taskq_dispatch(btfx_tq, btfx_worker, NULL, TQ_SLEEP);
	for (i = 0; i < btfx_n; i++) {
		u = &btfx_units[i];
		u->fx = &btfx_fixtures[i];
		(void) snprintf(u->dev.xname, sizeof (u->dev.xname), "btfx%d", i);
		u->dev.priv = u;
		u->unit = hci_attach_pcb(&btfx_hci, &u->dev, 0);
	}
	if ((e = mod_install(&btfx_modlinkage)) != 0)
		btfx_teardown();
	return (e);
}

int
_fini(void)
{
	int e, i;

	/* A unit that is up (or coming up) stays: `btconfig btfxN down` first. */
	mutex_enter(bt_lock);
	for (i = 0; i < btfx_n; i++) {
		if (btfx_units[i].unit->hci_flags & (BTF_UP | BTF_RUNNING)) {
			mutex_exit(bt_lock);
			return (EBUSY);
		}
	}
	btfx_detaching = 1;
	mutex_exit(bt_lock);
	if ((e = mod_remove(&btfx_modlinkage)) != 0) {
		btfx_detaching = 0;
		return (e);
	}
	kshim_softint_barrier();	/* as ubt_detach: no hci_intr left on a unit */
	btfx_teardown();
	return (0);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&btfx_modlinkage, mi));
}
