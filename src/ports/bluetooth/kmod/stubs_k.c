/*
 * stubs_k.c: the L2CAP and SCO calls hci_link.c names, for phase 1 (solnix,
 * new code; the kernel flavour of ../netbt/stubs.c). The lists are real and
 * empty, so no channel or SCO listener exists and none of these is reached:
 * an incoming ACL connection finds no listener and is refused (upstream
 * hci_acl_newconn), and nothing makes an outgoing one. The userland stubs
 * abort to prove that; these run on lixi, so each one STUB-warns once and
 * fails safe instead (frees what it was handed, returns ENXIO).
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>
#include <netbt/l2cap.h>
#include <netbt/sco.h>

struct l2cap_channel_list l2cap_active_list = LIST_HEAD_INITIALIZER(l2cap_active_list);
struct l2cap_channel_list l2cap_listen_list = LIST_HEAD_INITIALIZER(l2cap_listen_list);
struct sco_pcb_list sco_pcb = LIST_HEAD_INITIALIZER(sco_pcb);
struct pool l2cap_pdu_pool = { sizeof (struct l2cap_pdu) };

static void
stub(const char *what)
{
	static int warned;

	if (!warned) {
		warned = 1;
		cmn_err(CE_WARN, "netbt: STUB %s reached (L2CAP/SCO are phase 3)",
		    what);
	}
}

void
l2cap_close(struct l2cap_channel *c, int e)
{
	(void) c; (void) e;
	stub("l2cap_close");
}

void
l2cap_recv_frame(struct mbuf *m, struct hci_link *l)
{
	(void) l;
	stub("l2cap_recv_frame");
	m_freem(m);
}

int
l2cap_start(struct l2cap_channel *c)
{
	(void) c;
	stub("l2cap_start");
	return (ENXIO);
}

void
l2cap_request_free(struct l2cap_req *r)
{
	(void) r;
	stub("l2cap_request_free");
}

int
l2cap_send_connect_req(struct l2cap_channel *c)
{
	(void) c;
	stub("l2cap_send_connect_req");
	return (ENXIO);
}

int
l2cap_send_config_req(struct l2cap_channel *c)
{
	(void) c;
	stub("l2cap_send_config_req");
	return (ENXIO);
}

int
l2cap_send_connect_rsp(struct hci_link *l, uint8_t a, uint16_t b, uint16_t c,
    uint16_t d)
{
	(void) l; (void) a; (void) b; (void) c; (void) d;
	stub("l2cap_send_connect_rsp");
	return (ENXIO);
}

void
sco_detach_pcb(struct sco_pcb **p)
{
	stub("sco_detach_pcb");
	*p = NULL;
}
