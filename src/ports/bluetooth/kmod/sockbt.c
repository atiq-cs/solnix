/*
 * sockbt: the PF_BLUETOOTH socket module, BTPROTO_HCI over SOCK_RAW only
 * (bluetooth-phase1-plan.md 2.5; solnix, new code). Shaped like sockmod_pfp.c:
 * an smod_reg_t whose create function returns a lower handle and a
 * sock_downcalls_t. Each downcall turns into one of netbt's own hci_usrreqs
 * (hci_socket.c, vendored), under bt_lock, the socket lock NetBSD gives every
 * Bluetooth socket. sock2path entry: 33 4 1 sockbt (soconfig, or the
 * hardware.bluetoothUbt module).
 *
 * The user's sockaddr_bt has no bt_len (plan 2.6); btabi.h converts it at
 * this boundary, so netbt sees its own layout. The privileged/unprivileged
 * split is netbt's (hci_device_cb via kshim_kauth_device): anyone may open
 * the socket, read most events and send the safe-command list; net_config
 * may send anything and set unit flags.
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>
#include "btabi.h"

extern int hci_sendspace, hci_recvspace;

#define	SO(h)	((struct socket *)(void *)(h))

static void
sbt_activate(sock_lower_handle_t h, sock_upper_handle_t up,
    sock_upcalls_t *uc, int flags, cred_t *cr)
{
	struct socket *so = SO(h);
	struct sock_proto_props pp;

	(void) flags;
	(void) cr;
	bzero(&pp, sizeof (pp));
	pp.sopp_flags = SOCKOPT_RCVHIWAT | SOCKOPT_MAXPSZ | SOCKOPT_MAXBLK;
	pp.sopp_rxhiwat = hci_recvspace;
	pp.sopp_maxpsz = HCI_CMD_PKT_SIZE;	/* one command per send */
	pp.sopp_maxblk = HCI_CMD_PKT_SIZE;
	uc->su_set_proto_props(up, &pp);
	mutex_enter(bt_lock);
	so->so_upper = up;
	so->so_upcalls = uc;
	mutex_exit(bt_lock);
}

static int
sbt_addr(const struct sockaddr *sa, socklen_t len, struct sockaddr_bt *k)
{
	return (BTABI_FROM_USER((const struct btabi_sockaddr *)(const void *)sa,
	    len, k));
}

static int
sbt_bind(sock_lower_handle_t h, struct sockaddr *sa, socklen_t len, cred_t *cr)
{
	struct sockaddr_bt k;
	int e;

	(void) cr;
	if (sa == NULL || (e = sbt_addr(sa, len, &k)) != 0)
		return (EINVAL);
	mutex_enter(bt_lock);
	e = hci_usrreqs.pr_bind(SO(h), (struct sockaddr *)&k, NULL);
	mutex_exit(bt_lock);
	return (e);
}

static int
sbt_connect(sock_lower_handle_t h, const struct sockaddr *sa, socklen_t len,
    sock_connid_t *id, cred_t *cr)
{
	struct socket *so = SO(h);
	struct sockaddr_bt k;
	int e;

	if ((e = sbt_addr(sa, len, &k)) != 0)
		return (e);
	mutex_enter(bt_lock);
	e = hci_usrreqs.pr_connect(so, (struct sockaddr *)&k, NULL);
	mutex_exit(bt_lock);
	if (e == 0) {
		*id = 0;
		so->so_upcalls->su_connected(so->so_upper, 0, cr, -1);
	}
	return (e);
}

static int
sbt_name(sock_lower_handle_t h, struct sockaddr *sa, socklen_t *len, int peer)
{
	struct sockaddr_bt k;
	struct btabi_sockaddr u;
	int e;

	if (*len < (socklen_t)sizeof (u))
		return (EINVAL);
	mutex_enter(bt_lock);
	e = peer ? hci_usrreqs.pr_peeraddr(SO(h), (struct sockaddr *)&k) :
	    hci_usrreqs.pr_sockaddr(SO(h), (struct sockaddr *)&k);
	mutex_exit(bt_lock);
	if (e == 0) {
		BTABI_TO_USER(&k, &u);
		bcopy(&u, sa, sizeof (u));
		*len = sizeof (u);
	}
	return (e);
}

static int
sbt_getpeername(sock_lower_handle_t h, struct sockaddr *sa, socklen_t *len,
    cred_t *cr)
{
	(void) cr;
	return (sbt_name(h, sa, len, 1));
}

static int
sbt_getsockname(sock_lower_handle_t h, struct sockaddr *sa, socklen_t *len,
    cred_t *cr)
{
	(void) cr;
	return (sbt_name(h, sa, len, 0));
}

static int
sbt_getsockopt(sock_lower_handle_t h, int level, int name, void *val,
    socklen_t *len, cred_t *cr)
{
	struct sockopt s = { level, name, val, *len, 0 };
	int e;

	(void) cr;
	if (level != BTPROTO_HCI)
		return (ENOPROTOOPT);	/* sockfs answers SOL_SOCKET itself */
	mutex_enter(bt_lock);
	e = hci_ctloutput(PRCO_GETOPT, SO(h), &s);
	mutex_exit(bt_lock);
	if (e == 0)
		*len = (socklen_t)s.sopt_retsize;
	return (e);
}

/*
 * SOL_SOCKET options were already applied by sockfs, which passes them down
 * too; only SO_TIMESTAMP matters to netbt (hci_mtap adds SCM_TIMESTAMP). It
 * is not a single bit on illumos (0x1013), so so_options is either it or 0.
 */
static int
sbt_setsockopt(sock_lower_handle_t h, int level, int name, const void *val,
    socklen_t len, cred_t *cr)
{
	struct sockopt s = { level, name, (void *)(uintptr_t)val, len, 0 };
	int e;

	(void) cr;
	if (level == SOL_SOCKET) {
		if (name == SO_TIMESTAMP && len == sizeof (int)) {
			mutex_enter(bt_lock);
			SO(h)->so_options = *(const int *)val ? SO_TIMESTAMP : 0;
			mutex_exit(bt_lock);
		}
		return (0);
	}
	if (level != BTPROTO_HCI)
		return (ENOPROTOOPT);
	mutex_enter(bt_lock);
	e = hci_ctloutput(PRCO_SETOPT, SO(h), &s);
	mutex_exit(bt_lock);
	return (e);
}

/* One command: the mblk chain becomes an mbuf packet for hci_send. */
static int
sbt_send(sock_lower_handle_t h, mblk_t *mp, struct nmsghdr *msg, cred_t *cr)
{
	struct socket *so = SO(h);
	struct sockaddr_bt k, *nam = NULL;
	struct mbuf *m;
	mblk_t *b;
	int e;

	(void) cr;
	if (msg != NULL && msg->msg_namelen > 0) {
		if ((e = sbt_addr(msg->msg_name, msg->msg_namelen, &k)) != 0) {
			freemsg(mp);
			return (e);
		}
		nam = &k;
	}
	if ((m = m_gethdr(M_DONTWAIT, MT_DATA)) == NULL) {
		freemsg(mp);
		return (ENOBUFS);
	}
	m->m_len = m->m_pkthdr.len = 0;
	for (b = mp; b != NULL; b = b->b_cont)
		if (MBLKL(b) > 0)
			m_copyback(m, m->m_pkthdr.len, (int)MBLKL(b), b->b_rptr);
	if (m->m_pkthdr.len != (int)msgdsize(mp)) {
		freemsg(mp);
		m_freem(m);
		return (ENOBUFS);
	}
	freemsg(mp);
	mutex_enter(bt_lock);
	if (so->so_snd.sb_mb != NULL) {
		/* a command still waits for the controller (sock_k.c header) */
		mutex_exit(bt_lock);
		m_freem(m);
		return (EWOULDBLOCK);
	}
	e = hci_usrreqs.pr_send(so, m, (struct sockaddr *)nam, NULL, NULL);
	mutex_exit(bt_lock);
	return (e);
}

static void
sbt_clr_flowctrl(sock_lower_handle_t h)
{
	mutex_enter(bt_lock);
	SO(h)->so_rcv.sb_flowctrld = 0;
	mutex_exit(bt_lock);
}

/* The SIOC?BT* ioctls: _IOWR('b', n, struct btreq), copied in and out whole. */
static int
sbt_ioctl(sock_lower_handle_t h, int cmd, intptr_t arg, int mode,
    int32_t *rvalp, cred_t *cr)
{
	struct btreq btr;
	int e;

	(void) cr;
	*rvalp = 0;
	if (((cmd >> 8) & 0xff) != 'b' ||
	    ((cmd >> 16) & IOCPARM_MASK) != sizeof (btr))
		return (EINVAL);
	if (ddi_copyin((void *)arg, &btr, sizeof (btr), mode) != 0)
		return (EFAULT);
	/*
	 * Sign-extend, as the C conversion of netbt's case labels does: _IOWR
	 * is a negative int (IOC_INOUT sets bit 31), and hci_ioctl_pcb
	 * switches on a u_long. Zero-extending missed every label (T3 found it).
	 */
	e = hci_usrreqs.pr_ioctl(SO(h), (u_long)(long)cmd, &btr, NULL);
	if (e == EPASSTHROUGH)
		return (EINVAL);
	if (e == 0 && ddi_copyout(&btr, (void *)arg, sizeof (btr), mode) != 0)
		return (EFAULT);
	return (e);
}

static int
sbt_close(sock_lower_handle_t h, int flag, cred_t *cr)
{
	struct socket *so = SO(h);

	(void) flag;
	(void) cr;
	mutex_enter(bt_lock);
	hci_usrreqs.pr_detach(so);
	sbrelease_k(&so->so_snd);
	mutex_exit(bt_lock);
	kmem_free(so, sizeof (*so));
	return (0);
}

static sock_downcalls_t sbt_downcalls = {
	sbt_activate,
	sock_accept_notsupp,
	sbt_bind,
	sock_listen_notsupp,
	sbt_connect,
	sbt_getpeername,
	sbt_getsockname,
	sbt_getsockopt,
	sbt_setsockopt,
	sbt_send,
	NULL,			/* sd_send_uio */
	NULL,			/* sd_recv_uio */
	/*
	 * NULL, as udp's: sockfs's so_poll() then reports POLLIN from its own
	 * receive queue, where su_recv put the record. A non-NULL sd_poll
	 * replaces that check, and sock_poll_notsupp's EOPNOTSUPP masked as
	 * event bits leaves poll(POLLIN) asleep with a packet queued.
	 */
	NULL,			/* sd_poll */
	sock_shutdown_notsupp,
	sbt_clr_flowctrl,
	sbt_ioctl,
	sbt_close,
};

static sock_lower_handle_t
sbt_create(int family, int type, int proto, sock_downcalls_t **dc,
    uint_t *smodep, int *errorp, int sflags, cred_t *cr)
{
	struct socket *so;
	int e;

	(void) cr;
	if (family != AF_BLUETOOTH) {
		*errorp = EAFNOSUPPORT;
		return (NULL);
	}
	if (type != SOCK_RAW) {
		*errorp = ESOCKTNOSUPPORT;
		return (NULL);
	}
	if (proto != BTPROTO_HCI) {
		*errorp = EPROTONOSUPPORT;	/* L2CAP, RFCOMM and SCO are phase 3 */
		return (NULL);
	}
	so = kmem_zalloc(sizeof (*so),
	    (sflags & SOCKET_NOSLEEP) ? KM_NOSLEEP : KM_SLEEP);
	if (so == NULL) {
		*errorp = ENOMEM;
		return (NULL);
	}
	/* hci_attach takes the socket lock (bt_lock) itself and returns holding it, as in NetBSD */
	if ((e = hci_usrreqs.pr_attach(so, BTPROTO_HCI)) != 0) {
		if (so->so_lock != NULL)
			sounlock(so);
		kmem_free(so, sizeof (*so));
		*errorp = e;
		return (NULL);
	}
	sounlock(so);
	*dc = &sbt_downcalls;
	*smodep = SM_ATOMIC;
	*errorp = 0;
	return ((sock_lower_handle_t)so);
}

static smod_reg_t sbt_reg = {
	SOCKMOD_VERSION,
	"sockbt",
	SOCK_UC_VERSION,
	SOCK_DC_VERSION,
	sbt_create,
	NULL
};

static struct modlsockmod sbt_modlsockmod = {
	&mod_sockmodops, "PF_BLUETOOTH HCI socket (NetBSD netbt)", &sbt_reg
};

static struct modlinkage sbt_modlinkage = {
	MODREV_1, { &sbt_modlsockmod, NULL }
};

int
_init(void)
{
	return (mod_install(&sbt_modlinkage));
}

int
_fini(void)
{
	return (mod_remove(&sbt_modlinkage));
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&sbt_modlinkage, mi));
}
