/* SPDX-License-Identifier: MIT */
/*
 * hold-dgpu -- attach the nouveau dGPU and hold it attached for a deliberate
 * test, so a connector probe or a modeset has a stable warm window instead of
 * the GPU parking cold within seconds (docs/lixi-nvk-first-frame.md,
 * docs/gpu-offload-g2.md).
 *
 * On a nouveau BE (hardware.graphics.nvidia.driver = "nouveau") the driver
 * runs a 5 s idle power-off (N5, nouveau.conf runpm=1,
 * src/drm-port/nouveau/port/nouveau_illumos.c): once no open file, devmap
 * mapping or drm reference has held the GPU for the autosuspend delay, it
 * detaches (GSP-RM shuts down) and parks the GPU in PCI D3hot, or D3cold
 * through the root port's _PR3 with pr3=1.  An open of card/renderD alone does
 * not wake or attach the GPU: the attach runs on the first ioctl other than
 * DRM_IOCTL_GET_PCIINFO (nouveau_il_live).  So to keep the GPU warm this tool
 * must both touch it (one ioctl, which runs the attach) and then HOLD the node
 * open: while an open file holds the GPU, nouveau_il_power_off will not park
 * it (open_count > 0), exactly as a running render app holds it.
 *
 *   hold-dgpu [-s SECS] [NODE]
 *
 * NODE defaults to /dev/dri/card1 (nouveau's card node on a hybrid laptop
 * where i915 is card0; modetest needs the card node for KMS, as a render minor
 * refuses every non-DRM_RENDER_ALLOW ioctl).  SECS defaults to 120; 0 holds
 * until the process is killed.
 *
 * It opens the node, issues drmGetVersion (DRM_IOCTL_VERSION, an attach-
 * triggering ioctl), prints the driver name so the caller sees the attach
 * took, and then sleeps with the fd open.  A SIGINT or SIGTERM ends the hold
 * early and closes the fd cleanly, so the caller can stop the hold on demand.
 *
 * This prevents only the IDLE park.  It does NOT touch the thermal fail-safe:
 * site/solnix-nvidia-guard (modules/config/nvidia-guard.sh) keeps sampling the
 * EC's dGPU sensor the whole time, and on a real thermal fault it still
 * SIGSTOPs, kills or reboots.  An fd held here does not stop the guard from
 * cold-parking the GPU on a fault; it only stops the driver's own idle sweep.
 */
#include <sys/types.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <xf86drm.h>

static volatile sig_atomic_t stop;

static void
on_signal(int sig)
{
	(void) sig;
	stop = 1;
}

static void
usage(void)
{
	fprintf(stderr, "usage: hold-dgpu [-s SECS] [NODE]\n"
	    "  hold the nouveau dGPU attached (blocks the 5 s idle park)\n"
	    "  -s SECS   hold this many seconds (default 120; 0 = until killed)\n"
	    "  NODE      DRM node (default /dev/dri/card1)\n");
}

int
main(int argc, char **argv)
{
	const char *node = "/dev/dri/card1";
	long secs = 120;
	int c, fd;
	drmVersionPtr ver;
	struct sigaction sa;
	time_t start, now;

	while ((c = getopt(argc, argv, "s:h")) != -1) {
		switch (c) {
		case 's':
			secs = strtol(optarg, NULL, 10);
			if (secs < 0) {
				fprintf(stderr, "hold-dgpu: SECS must be >= 0\n");
				return (2);
			}
			break;
		case 'h':
			usage();
			return (0);
		default:
			usage();
			return (2);
		}
	}
	if (optind < argc)
		node = argv[optind];

	/*
	 * An open alone neither wakes nor attaches the GPU; the attach runs on
	 * the first ioctl below.  Open read-write: the card node is root-only
	 * (0600), and a modeset test runs as root anyway.
	 */
	if ((fd = open(node, O_RDWR | O_CLOEXEC)) < 0) {
		fprintf(stderr, "hold-dgpu: open '%s': %s\n", node,
		    strerror(errno));
		return (3);
	}

	/*
	 * drmGetVersion issues DRM_IOCTL_VERSION, which is not
	 * DRM_IOCTL_GET_PCIINFO, so nouveau_il_live promotes the clone: the
	 * cold/parked GPU powers on, GSP-RM boots and nouveau binds.  The open
	 * fd then holds open_count > 0, so the idle sweep leaves it attached.
	 */
	if ((ver = drmGetVersion(fd)) == NULL) {
		fprintf(stderr, "hold-dgpu: drmGetVersion('%s') failed: %s "
		    "(did the attach fail? check the thermal guard and "
		    "/var/adm/messages)\n", node, strerror(errno));
		(void) close(fd);
		return (4);
	}
	printf("hold-dgpu: attached %s via %s (driver '%.*s' %d.%d.%d)\n", node,
	    ver->name != NULL ? "DRM_IOCTL_VERSION" : "open",
	    ver->name_len, ver->name != NULL ? ver->name : "?",
	    ver->version_major, ver->version_minor, ver->version_patchlevel);
	drmFreeVersion(ver);

	(void) memset(&sa, 0, sizeof (sa));
	sa.sa_handler = on_signal;
	(void) sigaction(SIGINT, &sa, NULL);
	(void) sigaction(SIGTERM, &sa, NULL);

	if (secs == 0)
		printf("hold-dgpu: holding %s open until killed\n", node);
	else
		printf("hold-dgpu: holding %s open for %ld s\n", node, secs);
	(void) fflush(stdout);

	/*
	 * Sleep one second at a time so a signal ends the hold promptly and the
	 * fd closes cleanly (the kernel closes it on exit too, but an explicit
	 * close makes the idle edge deterministic for the watch loop).
	 */
	start = time(NULL);
	while (!stop) {
		if (secs != 0) {
			now = time(NULL);
			if (now - start >= secs)
				break;
		}
		(void) sleep(1);
	}

	(void) close(fd);
	printf("hold-dgpu: released %s (the dGPU idle-parks ~5 s from now)\n",
	    node);
	return (0);
}
