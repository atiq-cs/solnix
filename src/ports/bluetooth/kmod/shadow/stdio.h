/* solnix: libc shadow for the kernel flavour of ../../netbt/mbuf.c: its one message goes to the console. */
#include <sys/types.h>
#include <sys/cmn_err.h>
#define	stderr		0
#define	fprintf(f, ...)	cmn_err(CE_WARN, __VA_ARGS__)
