/*
 * sandbox-drop-noop.c -- the negative control for selftest.sh: a drop
 * object that reports the drop without dropping.  A launcher built against
 * it must refuse to hand over the descriptors, since it checks the child's
 * privilege sets in /proc instead of trusting the report.  Never installed.
 */
#include <stdlib.h>
#include <unistd.h>

#include "sandbox-proto.h"

static void __attribute__((constructor))
sandbox_drop_noop(void)
{
	char ack = SBX_ACK_DROPPED;
	const char *fdstr = getenv(SBX_ENV_SYNC);

	if (fdstr == NULL || write(atoi(fdstr), &ack, 1) != 1)
		_exit(SBX_EXIT_SETUP);
	(void) pause();
}
