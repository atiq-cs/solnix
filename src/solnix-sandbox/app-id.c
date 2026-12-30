/*
 * app-id.c -- read an app's id from its process contract (app-id.h).
 * Only libc and libcontract, so xdg-desktop-portal can compile it in.
 */
#include <sys/types.h>
#include <sys/contract/process.h>
#include <errno.h>
#include <fcntl.h>
#include <libcontract.h>
#include <procfs.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "app-id.h"

static int
id_char(char c, int first)
{
	if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_' ||
	    c == '-')
		return (1);
	return (!first && c >= '0' && c <= '9');
}

int
solnix_app_id_valid(const char *id)
{
	size_t i, n = strlen(id);
	int dots = 0, first = 1;

	if (n == 0 || n > SOLNIX_APP_ID_MAX)
		return (0);
	for (i = 0; i < n; i++) {
		if (id[i] == '.') {
			if (first)
				return (0);	/* empty element */
			dots++;
			first = 1;
		} else if (id_char(id[i], first)) {
			first = 0;
		} else {
			return (0);
		}
	}
	return (dots > 0 && !first);
}

/* pid's process contract id, from /proc/<pid>/psinfo. */
static ctid_t
contract_of(pid_t pid)
{
	char path[64];
	psinfo_t ps;
	int fd;
	ssize_t n;

	(void) snprintf(path, sizeof (path), "/proc/%d/psinfo", (int)pid);
	if ((fd = open(path, O_RDONLY)) == -1)
		return (-1);
	n = read(fd, &ps, sizeof (ps));
	(void) close(fd);
	if (n != (ssize_t)sizeof (ps)) {
		errno = ESRCH;
		return (-1);
	}
	return (ps.pr_contract);
}

int
solnix_app_id_of_pid(pid_t pid, char *buf, size_t len)
{
	char path[80];
	ct_stathdl_t st;
	char *fmri = NULL;
	ctid_t ct = contract_of(pid);
	size_t plen = strlen(SOLNIX_APP_FMRI_PREFIX);
	int fd, r, ret = 0;

	if (ct == -1)
		return (-1);
	(void) snprintf(path, sizeof (path),
	    "/system/contract/process/%d/status", (int)ct);
	if ((fd = open(path, O_RDONLY)) == -1)
		return (-1);
	r = ct_status_read(fd, CTD_ALL, &st);
	(void) close(fd);
	if (r != 0) {
		errno = r;
		return (-1);
	}
	if (ct_pr_status_get_svc_fmri(st, &fmri) == 0 && fmri != NULL &&
	    strncmp(fmri, SOLNIX_APP_FMRI_PREFIX, plen) == 0 &&
	    solnix_app_id_valid(fmri + plen) && strlen(fmri + plen) < len) {
		(void) strcpy(buf, fmri + plen);
		ret = 1;
	}
	ct_status_free(st);
	return (ret);
}
