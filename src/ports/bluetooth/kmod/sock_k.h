/*
 * sock_k.h: the slice of NetBSD's socket layer that hci_socket.c (vendored,
 * unmodified) uses, mapped onto an illumos sockfs socket module (solnix, new
 * code). Part 2 of kshim_k.h.
 *
 * A "struct socket" here is not a sockfs object: sockbt.c allocates one per
 * sockfs socket and keeps sockfs's upper handle and upcalls in it. hci_socket.c
 * sees the fields it reads in NetBSD (so_pcb, so_lock, so_snd, so_rcv,
 * so_state, so_options); sock_k.c turns sbappendaddr into a T_UNITDATA_IND for
 * su_recv and the send buffer into su_txq_full, as sockmod_pfp.c does.
 *
 * Every socket's so_lock is bt_lock (hci_attach sets it), so solock(so) is
 * mutex_enter(bt_lock): sockbt.c takes it around each usrreq except pr_ioctl,
 * which takes bt_lock itself.
 */
#ifndef _SOLNIX_NETBT_SOCK_K_H
#define	_SOLNIX_NETBT_SOCK_K_H

struct socket;
struct lwp;
struct ifnet;
struct stat;

struct sockbuf {
	struct mbuf	*sb_mb;		/* records, chained through m_nextpkt */
	int		sb_hiwat;	/* soreserve() */
	int		sb_flowctrld;	/* rcv: sockfs said ENOSPC, drop until sd_clr_flowctrl */
	struct socket	*sb_so;
};

struct socket {
	void			*so_pcb;
	kmutex_t		*so_lock;
	struct sockbuf		so_snd;
	struct sockbuf		so_rcv;
	int			so_state;	/* SS_ISCONNECTED, SS_CANTSENDMORE (sys/socketvar.h values) */
	int			so_options;	/* SO_TIMESTAMP */
	sock_upper_handle_t	so_upper;	/* sockfs, from sd_activate */
	sock_upcalls_t		*so_upcalls;
};

#define	solock(so)		mutex_enter((so)->so_lock)
#define	sounlock(so)		mutex_exit((so)->so_lock)
#define	solocked(so)		MUTEX_HELD((so)->so_lock)
#define	sorwakeup(so)		((void)(so))	/* su_recv already notified sockfs */
#define	sowwakeup(so)		((void)(so))	/* sbdroprecord already did */
#define	soisconnected(so)	((void)((so)->so_state |= SS_ISCONNECTED))
#define	soisdisconnected(so)	((void)((so)->so_state &= ~SS_ISCONNECTED))
#define	socantsendmore(so)	((void)((so)->so_state |= SS_CANTSENDMORE))

int soreserve(struct socket *, int, int);
void sbappendrecord(struct sockbuf *, struct mbuf *);
void sbdroprecord(struct sockbuf *);
void sbrelease_k(struct sockbuf *);
int sbappendaddr(struct sockbuf *, const struct sockaddr *, struct mbuf *, struct mbuf *);
struct mbuf *sbcreatecontrol(void *, int, int, int);
struct mbuf *m_copypacket(struct mbuf *, int);

/* sockopt(9): sockbt.c fills one from a sockfs get/setsockopt */
struct sockopt {
	int	sopt_level;
	int	sopt_name;
	void	*sopt_data;
	size_t	sopt_size;	/* buffer size */
	size_t	sopt_retsize;	/* bytes a get returned */
};
int sockopt_set(struct sockopt *, const void *, size_t);
int sockopt_get(const struct sockopt *, void *, size_t);
int sockopt_setint(struct sockopt *, int);
int sockopt_getint(const struct sockopt *, int *);

/* pr_usrreqs as NetBSD sys/protosw.h, the members hci_socket.c fills */
struct pr_usrreqs {
	int	(*pr_attach)(struct socket *, int);
	void	(*pr_detach)(struct socket *);
	int	(*pr_accept)(struct socket *, struct sockaddr *);
	int	(*pr_connect)(struct socket *, struct sockaddr *, struct lwp *);
	int	(*pr_connect2)(struct socket *, struct socket *);
	int	(*pr_bind)(struct socket *, struct sockaddr *, struct lwp *);
	int	(*pr_listen)(struct socket *, struct lwp *);
	int	(*pr_disconnect)(struct socket *);
	int	(*pr_shutdown)(struct socket *);
	int	(*pr_abort)(struct socket *);
	int	(*pr_ioctl)(struct socket *, u_long, void *, struct ifnet *);
	int	(*pr_stat)(struct socket *, struct stat *);
	int	(*pr_peeraddr)(struct socket *, struct sockaddr *);
	int	(*pr_sockaddr)(struct socket *, struct sockaddr *);
	int	(*pr_rcvd)(struct socket *, int, struct lwp *);
	int	(*pr_recvoob)(struct socket *, struct mbuf *, int);
	int	(*pr_send)(struct socket *, struct mbuf *, struct sockaddr *,
		    struct mbuf *, struct lwp *);
	int	(*pr_sendoob)(struct socket *, struct mbuf *, struct mbuf *);
	int	(*pr_purgeif)(struct socket *, struct ifnet *);
};

/*
 * NetBSD's PR_WRAP_USRREQS makes <name>_<op>_wrapper functions that take the
 * kernel lock around each op. illumos has no kernel lock: each wrapper calls
 * the op directly.
 */
#define	PR_WRAP_USRREQS(n)						\
static int n##_attach_wrapper(struct socket *a, int b)			\
	{ return n##_attach(a, b); }					\
static void n##_detach_wrapper(struct socket *a)			\
	{ n##_detach(a); }						\
static int n##_accept_wrapper(struct socket *a, struct sockaddr *b)	\
	{ return n##_accept(a, b); }					\
static int n##_bind_wrapper(struct socket *a, struct sockaddr *b,	\
    struct lwp *c) { return n##_bind(a, b, c); }			\
static int n##_listen_wrapper(struct socket *a, struct lwp *b)		\
	{ return n##_listen(a, b); }					\
static int n##_connect_wrapper(struct socket *a, struct sockaddr *b,	\
    struct lwp *c) { return n##_connect(a, b, c); }			\
static int n##_connect2_wrapper(struct socket *a, struct socket *b)	\
	{ return n##_connect2(a, b); }					\
static int n##_disconnect_wrapper(struct socket *a)			\
	{ return n##_disconnect(a); }					\
static int n##_shutdown_wrapper(struct socket *a)			\
	{ return n##_shutdown(a); }					\
static int n##_abort_wrapper(struct socket *a)				\
	{ return n##_abort(a); }					\
static int n##_ioctl_wrapper(struct socket *a, u_long b, void *c,	\
    struct ifnet *d) { return n##_ioctl(a, b, c, d); }			\
static int n##_stat_wrapper(struct socket *a, struct stat *b)		\
	{ return n##_stat(a, b); }					\
static int n##_peeraddr_wrapper(struct socket *a, struct sockaddr *b)	\
	{ return n##_peeraddr(a, b); }					\
static int n##_sockaddr_wrapper(struct socket *a, struct sockaddr *b)	\
	{ return n##_sockaddr(a, b); }					\
static int n##_rcvd_wrapper(struct socket *a, int b, struct lwp *c)	\
	{ return n##_rcvd(a, b, c); }					\
static int n##_recvoob_wrapper(struct socket *a, struct mbuf *b, int c)	\
	{ return n##_recvoob(a, b, c); }				\
static int n##_send_wrapper(struct socket *a, struct mbuf *b,		\
    struct sockaddr *c, struct mbuf *d, struct lwp *e)			\
	{ return n##_send(a, b, c, d, e); }				\
static int n##_sendoob_wrapper(struct socket *a, struct mbuf *b,	\
    struct mbuf *c) { return n##_sendoob(a, b, c); }			\
static int n##_purgeif_wrapper(struct socket *a, struct ifnet *b)	\
	{ return n##_purgeif(a, b); }

#endif	/* _SOLNIX_NETBT_SOCK_K_H */
