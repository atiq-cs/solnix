/*
 * app-id.h -- an app's identity on solnix, as a process contract records it.
 *
 * solnix-app-launch starts an app in a new process contract whose service
 * FMRI is "app:/<app-id>".  Setting a contract's FMRI needs the
 * contract_identity privilege, which only the launcher holds (by an RBAC
 * profile entry, through pfexec), and a contract made by a process inside
 * it inherits the FMRI.  So an app can neither claim another app's id nor
 * shed its own.  This is what Flatpak gets from /.flatpak-info and cgroups.
 */
#ifndef SOLNIX_APP_ID_H
#define	SOLNIX_APP_ID_H

#include <sys/types.h>

#define	SOLNIX_APP_FMRI_PREFIX	"app:/"
#define	SOLNIX_APP_ID_MAX	255

/*
 * True when id is a valid app id: the D-Bus well-known-name rules
 * xdg-desktop-portal applies (xdp_is_valid_app_id()): two or more
 * elements separated by '.', each of [A-Za-z0-9_-] not starting with a
 * digit, at most 255 characters.
 */
int solnix_app_id_valid(const char *id);

/*
 * Write pid's app id into buf (size len).  Returns 1 when pid runs in an
 * app contract, 0 when it doesn't (a host process), and -1 with errno set
 * when pid's contract can't be read (the process is gone, for one).
 */
int solnix_app_id_of_pid(pid_t pid, char *buf, size_t len);

#endif /* SOLNIX_APP_ID_H */
