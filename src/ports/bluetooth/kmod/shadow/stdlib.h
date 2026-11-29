/* solnix: libc shadow for the kernel flavour of ../../netbt/mbuf.c: the allocator is mbuf_k.c. */
#include <sys/types.h>
void *mbuf_k_calloc(size_t, size_t);
void mbuf_k_free(void *);
void mbuf_k_abort(void) __NORETURN;
#define	calloc(n, s)	mbuf_k_calloc((n), (s))
#define	free(p)		mbuf_k_free(p)
#define	abort()		mbuf_k_abort()
