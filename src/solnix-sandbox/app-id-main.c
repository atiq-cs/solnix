/*
 * solnix-app-id [PID] -- print the app id of PID (default: this process),
 * or "(host)" when it runs in no app contract.  See app-id.h.
 */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "app-id.h"

int
main(int argc, char **argv)
{
	char id[SOLNIX_APP_ID_MAX + 1];
	pid_t pid = argc > 1 ? (pid_t)atoi(argv[1]) : getpid();
	int r = solnix_app_id_of_pid(pid, id, sizeof (id));

	if (r == -1) {
		(void) fprintf(stderr, "solnix-app-id: %d: %s\n", (int)pid,
		    strerror(errno));
		return (1);
	}
	(void) printf("%s\n", r == 1 ? id : "(host)");
	return (0);
}
