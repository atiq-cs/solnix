/*
 * solnix-chvt -- show virtual console N, as Linux's chvt(1); with no argument print the active one.  illumos has the
 * ioctls (vt(4I)) but no command for them.  solnix-gui-start uses it to give the screen back to the text console after
 * a desktop session that died: greetd leaves its own console showing.
 */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stropts.h>
#include <sys/kd.h>
#include <sys/vt.h>
#include <unistd.h>

int
main(int argc, char **argv)
{
	struct vt_stat st;
	struct vt_mode mode;
	char path[32];
	long n;
	int fd, vt;

	if ((fd = open("/dev/vt/0", O_RDWR | O_NOCTTY)) < 0 || ioctl(fd, VT_GETSTATE, &st) != 0) {
		(void) fprintf(stderr, "solnix-chvt: /dev/vt/0: %s\n", strerror(errno));
		return (1);
	}
	if (argc == 1) {
		(void) printf("%d\n", st.v_active);
		return (0);
	}
	n = strtol(argv[1], NULL, 10);
	if (argc != 2 || n < 1 || n > 63) {
		(void) fprintf(stderr, "usage: solnix-chvt [1-63]\n");
		return (2);
	}
	/*
	 * A dead compositor can leave its console in graphics mode and owned by a process that is gone (VT_PROCESS), and
	 * the kernel then waits for that process to allow the switch.  Both are undone first; failures there do not
	 * matter, the switch itself says whether it worked.  The signals must be valid ones even in VT_AUTO.
	 * The descriptor stays open until the program ends: vt_switch() refuses (EINVAL) to leave a console that nobody
	 * has open, which is how a session that died leaves it.
	 */
	(void) snprintf(path, sizeof (path), "/dev/vt/%d", st.v_active);
	if ((vt = open(path, O_RDWR | O_NOCTTY)) >= 0) {
		(void) memset(&mode, 0, sizeof (mode));
		mode.mode = VT_AUTO;
		mode.relsig = SIGUSR1;
		mode.acqsig = SIGUSR2;
		(void) ioctl(vt, VT_SETMODE, &mode);
		(void) ioctl(vt, KDSETMODE, KD_TEXT);
	}
	if (ioctl(fd, VT_ACTIVATE, (int)n) != 0 || ioctl(fd, VT_GETSTATE, &st) != 0) {
		(void) fprintf(stderr, "solnix-chvt: cannot show console %ld: %s\n", n, strerror(errno));
		return (1);
	}
	return (0);
}
