/*
 * sock_k.c: the NetBSD socket-buffer and sockopt calls hci_socket.c makes,
 * over an illumos sockfs socket (solnix, new code). Part of misc/netbt.
 * Every function here runs with bt_lock held (the socket's so_lock).
 *
 * Receive: sbappendaddr builds the record sockfs wants from a socket module,
 * as sockmod_pfp.c does: one M_PROTO T_UNITDATA_IND carrying the source
 * address (the userland sockaddr_bt, btabi.h) and any control messages as
 * T_opthdr options, followed by the packet as M_DATA. su_recv takes it. When
 * sockfs answers ENOSPC the socket is flow-controlled and records are dropped
 * (returning 0, as a full NetBSD sockbuf does) until sd_clr_flowctrl.
 *
 * Send: NetBSD keeps one record in so_snd per command queued in the unit
 * and drops it when the command leaves (hci_drop -> sbdroprecord). A socket
 * holds at most hci_sendspace bytes (one command, soreserve), so a second
 * send while a command waits for the controller's credit is refused by
 * sockbt.c with su_txq_full set, and sockfs sleeps the sender until
 * sbdroprecord clears it. That is NetBSD's sosend sleep, in sockfs terms.
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>
#include "btabi.h"

int
soreserve(struct socket *so, int snd, int rcv)
{
	so->so_snd.sb_hiwat = snd;
	so->so_rcv.sb_hiwat = rcv;
	so->so_snd.sb_so = so->so_rcv.sb_so = so;
	return (0);
}

void
sbappendrecord(struct sockbuf *sb, struct mbuf *m)
{
	struct mbuf **mp = &sb->sb_mb;

	while (*mp != NULL)
		mp = &(*mp)->m_nextpkt;
	m->m_nextpkt = NULL;
	*mp = m;
	if (sb == &sb->sb_so->so_snd && sb->sb_so->so_upcalls != NULL)
		sb->sb_so->so_upcalls->su_txq_full(sb->sb_so->so_upper, B_TRUE);
}

void
sbdroprecord(struct sockbuf *sb)
{
	struct mbuf *m = sb->sb_mb;

	if (m == NULL)
		return;
	sb->sb_mb = m->m_nextpkt;
	m_freem(m);
	if (sb->sb_mb == NULL && sb == &sb->sb_so->so_snd &&
	    sb->sb_so->so_upcalls != NULL)
		sb->sb_so->so_upcalls->su_txq_full(sb->sb_so->so_upper, B_FALSE);
}

/* sockbt.c's close: free what hci_detach leaves (it clears the cmdwait contexts first). */
void
sbrelease_k(struct sockbuf *sb)
{
	struct mbuf *m;

	while ((m = sb->sb_mb) != NULL) {
		sb->sb_mb = m->m_nextpkt;
		m_freem(m);
	}
}

/* A control message: an mbuf holding one T_opthdr and its value. */
struct mbuf *
sbcreatecontrol(void *p, int size, int type, int level)
{
	struct T_opthdr oh;
	struct mbuf *m;
	int len = (int)_TPI_ALIGN_TOPT(sizeof (oh) + size);

	if (len > MLEN || (m = m_get(M_DONTWAIT, MT_DATA)) == NULL)
		return (NULL);
	bzero(m->m_data, len);
	oh.len = sizeof (oh) + size;
	oh.level = level;
	oh.name = type;
	oh.status = 0;
	bcopy(&oh, m->m_data, sizeof (oh));
	bcopy(p, m->m_data + sizeof (oh), size);
	m->m_len = len;
	return (m);
}

/* A copy of the whole packet with its own header (data copied; MLEN mbufs share nothing). */
struct mbuf *
m_copypacket(struct mbuf *m, int how)
{
	struct mbuf *n;

	if ((n = m_gethdr(how, MT_DATA)) == NULL)
		return (NULL);
	n->m_len = 0;
	n->m_pkthdr.len = 0;
	n->m_flags |= m->m_flags & (M_LINK0 | M_PROTO1);
	for (; m != NULL; m = m->m_next) {
		m_copyback(n, n->m_pkthdr.len, m->m_len, m->m_data);
	}
	if (n->m_pkthdr.len != m_length(n)) {
		m_freem(n);
		return (NULL);
	}
	return (n);
}

static int
sb_ctl_len(struct mbuf *c)
{
	int n = 0;

	for (; c != NULL; c = c->m_next)
		n += c->m_len;
	return (n);
}

/*
 * Returns 1 if the record was queued (m and ctl consumed), 0 if not (the
 * caller frees both, as with NetBSD sbappendaddr).
 */
int
sbappendaddr(struct sockbuf *sb, const struct sockaddr *sa, struct mbuf *m,
    struct mbuf *ctl)
{
	struct socket *so = sb->sb_so;
	struct T_unitdata_ind *tu;
	struct btabi_sockaddr ua;
	struct mbuf *c;
	mblk_t *hdr, *data;
	size_t hl;
	int clen = sb_ctl_len(ctl), len = m_length(m), err = 0;
	boolean_t push = B_TRUE;
	char *o;

	if (so->so_upcalls == NULL || sb->sb_flowctrld)
		return (0);
	hl = sizeof (*tu) + _TPI_ALIGN_TOPT(sizeof (ua)) + clen;
	if ((hdr = allocb(hl, BPRI_HI)) == NULL)
		return (0);
	if ((data = allocb(len, BPRI_HI)) == NULL) {
		freeb(hdr);
		return (0);
	}
	bzero(hdr->b_rptr, hl);
	DB_TYPE(hdr) = M_PROTO;
	tu = (struct T_unitdata_ind *)(void *)hdr->b_rptr;
	tu->PRIM_type = T_UNITDATA_IND;
	tu->SRC_length = sizeof (ua);
	tu->SRC_offset = sizeof (*tu);
	BTABI_TO_USER((const struct sockaddr_bt *)(const void *)sa, &ua);
	bcopy(&ua, hdr->b_rptr + tu->SRC_offset, sizeof (ua));
	if (clen > 0) {
		tu->OPT_length = clen;
		tu->OPT_offset = sizeof (*tu) + _TPI_ALIGN_TOPT(sizeof (ua));
		o = (char *)hdr->b_rptr + tu->OPT_offset;
		for (c = ctl; c != NULL; o += c->m_len, c = c->m_next)
			bcopy(c->m_data, o, c->m_len);
	}
	hdr->b_wptr = hdr->b_rptr + hl;
	m_copydata(m, 0, len, data->b_wptr);
	data->b_wptr += len;
	hdr->b_cont = data;
	m_freem(m);
	m_freem(ctl);
	if (so->so_upcalls->su_recv(so->so_upper, hdr, len, 0, &err, &push) < 0 &&
	    err == ENOSPC)
		sb->sb_flowctrld = 1;	/* sockfs kept this one; drop the next ones */
	return (1);
}

int
sockopt_set(struct sockopt *s, const void *p, size_t n)
{
	if (s->sopt_size < n)
		return (EINVAL);
	bcopy(p, s->sopt_data, n);
	s->sopt_retsize = n;
	return (0);
}

int
sockopt_get(const struct sockopt *s, void *p, size_t n)
{
	if (s->sopt_size != n)
		return (EINVAL);
	bcopy(s->sopt_data, p, n);
	return (0);
}

int
sockopt_setint(struct sockopt *s, int v)
{
	return (sockopt_set(s, &v, sizeof (v)));
}

int
sockopt_getint(const struct sockopt *s, int *v)
{
	return (sockopt_get(s, v, sizeof (*v)));
}
