/*
 * sandbox-proto.h -- what solnix-sandbox-exec and solnix-sandbox-drop.so
 * agree on: the sync socket's descriptor and environment names, and the
 * message that carries the brokered descriptors after the drop.
 */
#ifndef SANDBOX_PROTO_H
#define	SANDBOX_PROTO_H

#define	SBX_MAXFDS	8	/* brokered descriptors per run */
#define	SBX_FD_CEILING	64	/* brokered numbers lie in [3, 64) */
#define	SBX_SYNC_FD	64	/* the sync socket, above them all */
#define	SBX_ENV_SYNC	"SOLNIX_SANDBOX_SYNC_FD"
#define	SBX_ENV_PRIV	"SOLNIX_SANDBOX_PRIV"
#define	SBX_ACK_DROPPED	'D'
#define	SBX_EXIT_SETUP	126

typedef struct sbx_msg {
	int	nfds;
	int	target[SBX_MAXFDS];	/* the number each one gets */
} sbx_msg_t;

#endif /* SANDBOX_PROTO_H */
