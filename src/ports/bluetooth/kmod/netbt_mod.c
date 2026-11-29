/*
 * misc/netbt: NetBSD's netbt HCI core (hci_unit, hci_event, hci_misc,
 * hci_link, hci_ioctl, hci_socket; vendored, unmodified) as an illumos misc
 * module (bluetooth-phase1-plan.md P6; solnix, new code). drv/ubt and
 * socketmod/sockbt depend on it (-N misc/netbt). It holds the stack's global
 * state (bt_lock, hci_unit_list, the raw-socket list), so it can unload only
 * when neither of them is loaded, which modunload enforces through those
 * dependencies.
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>

int kshim_init(void);
int mbuf_k_init(void);
void mbuf_k_fini(void);
void kshim_fini(void);

static struct modlmisc netbt_modlmisc = {
	&mod_miscops, "NetBSD netbt HCI core"
};

static struct modlinkage netbt_modlinkage = {
	MODREV_1, { &netbt_modlmisc, NULL }
};

int
_init(void)
{
	int e;

	if ((e = mbuf_k_init()) != 0)
		return (e);
	if ((e = kshim_init()) != 0) {
		mbuf_k_fini();
		return (e);
	}
	hci_init();	/* the kauth listener: the unprivileged HCI command list */
	if ((e = mod_install(&netbt_modlinkage)) != 0) {
		kshim_fini();
		mbuf_k_fini();
	}
	return (e);
}

int
_fini(void)
{
	int e;

	if (!SIMPLEQ_EMPTY(&hci_unit_list))
		return (EBUSY);
	if ((e = mod_remove(&netbt_modlinkage)) == 0) {
		kshim_fini();
		mbuf_k_fini();
	}
	return (e);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&netbt_modlinkage, mi));
}
