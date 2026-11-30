/*
 * htest.c: the checks.  POS on a patched tree.  On a stock tree the poll checks FAIL (nochpoll = ENXIO); on a tree
 * with 0033 but not 0038 the interval checks FAIL (raw 100 ns fractions such as 333333/10000000).
 */
static int fails, checks;
#define	CHECK(c, what)	do { checks++; if (!(c)) { fails++; printf("FAIL %s\n", what); } \
	else printf("ok   %s\n", what); } while (0)

static usbvc_stream_if_t strm;
static usbvc_state_t st;

static int
pollit(short events, int anyyet, short *rev, struct pollhead **php)
{
	*rev = 0x7fff; *php = NULL;
	return (POLLFN(0, events, anyyet, rev, php));
}

static void
poll_checks(void)
{
	short rev; struct pollhead *php; int r;

	st.usbvc_dev_state = USB_DEV_ONLINE;
	r = pollit(POLLIN | POLLRDNORM, 0, &rev, &php);
	CHECK(r == 0, "poll returns 0 (stock: ENXIO)");
	CHECK(r == 0 && rev == 0 && php == &st.usbvc_pollhead, "no frame: not ready, pollhead handed out");
	r = pollit(POLLIN, 1, &rev, &php);
	CHECK(r == 0 && rev == 0 && php == NULL, "no frame, anyyet: no pollhead");
	strm.buf_map.uv_buf_done.n = 1;
	r = pollit(POLLIN | POLLRDNORM, 0, &rev, &php);
	CHECK(r == 0 && rev == (POLLIN | POLLRDNORM) && php == NULL, "mmap frame done: POLLIN|POLLRDNORM");
	r = pollit(POLLOUT, 0, &rev, &php);
	CHECK(r == 0 && rev == 0 && php == &st.usbvc_pollhead, "POLLOUT only: never ready (capture device)");
	r = pollit(POLLIN | POLLET, 0, &rev, &php);
	CHECK(r == 0 && rev == POLLIN && php == &st.usbvc_pollhead, "POLLET: pollhead even when ready");
	strm.buf_map.uv_buf_done.n = 0; strm.buf_read.uv_buf_done.n = 2;
	r = pollit(POLLIN, 0, &rev, &php);
	CHECK(r == 0 && rev == POLLIN, "read(2) frame done: POLLIN");
	strm.buf_read.uv_buf_done.n = 0; st.usbvc_dev_state = USB_DEV_DISCONNECTED;
	r = pollit(POLLIN, 0, &rev, &php);
	CHECK(r == 0 && rev == (POLLHUP | POLLERR), "unplugged: POLLHUP|POLLERR though not asked");
	CHECK(mutex_depth == 0, "usbvc_mutex released on every path");
}

#ifdef HAVE_0033
/* a camera like lixi's: YUYV 640x480 (30, 15 fps discrete) + 1280x720 (continuous 30..5 fps), MJPEG 1920x1080 */
static usbvc_format_descr_t fyuyv = { VS_FORMAT_UNCOMPRESSED, 1 }, fmjpg = { VS_FORMAT_MJPEG, 2 };
static usbvc_frame_descr_t d1 = { 1, {0x80, 2}, {0xe0, 1}, {0, 0x60, 9, 0}, {0x15, 0x16, 5, 0}, 2 },
	d2 = { 2, {0, 5}, {0xd0, 2}, {0, 0x20, 0x1c, 0}, {0x15, 0x16, 5, 0}, 0 },
	d3 = { 1, {0x80, 7}, {0x38, 4}, {0, 0, 0x3f, 0}, {0x15, 0x16, 5, 0}, 1 };
static uint8_t iv1[8] = { 0x15, 0x16, 5, 0, 0x2a, 0x2c, 0x0a, 0 }, iv3[4] = { 0x15, 0x16, 5, 0 };
static usbvc_frames_t fr1[2] = { { &d1, 0, 0, 0, iv1 }, { &d2, 333333, 2000000, 333333, NULL } },
	fr3[1] = { { &d3, 0, 0, 0, iv3 } };
static usbvc_format_group_t grp[2] = {
	{ &fyuyv, fr1, 2, 2, 8, V4L2_PIX_FMT_YUYV }, { &fmjpg, fr3, 1, 0, 8, V4L2_PIX_FMT_MJPEG } };

static void
ioctl_checks(void)
{
	struct v4l2_frmsizeenum fs; struct v4l2_frmivalenum fi; struct v4l2_format f;

	strm.fmtgrp_cnt = 2; strm.format_group = grp;
	memset(&fs, 0xa5, sizeof (fs)); fs.index = 0; fs.pixel_format = V4L2_PIX_FMT_YUYV;
	CHECK(usbvc_v4l2_enum_framesizes(&st, &fs) == 0 && fs.type == V4L2_FRMSIZE_TYPE_DISCRETE &&
	    fs.discrete.width == 640 && fs.discrete.height == 480 && fs.reserved[0] == 0, "FRAMESIZES YUYV 0 = 640x480");
	fs.index = 1;
	CHECK(usbvc_v4l2_enum_framesizes(&st, &fs) == 0 && fs.discrete.width == 1280 && fs.discrete.height == 720,
	    "FRAMESIZES YUYV 1 = 1280x720");
	fs.index = 2;
	CHECK(usbvc_v4l2_enum_framesizes(&st, &fs) == EINVAL, "FRAMESIZES past the end: EINVAL");
	fs.index = 0; fs.pixel_format = V4L2_PIX_FMT_NV12;
	CHECK(usbvc_v4l2_enum_framesizes(&st, &fs) == EINVAL, "FRAMESIZES unknown format: EINVAL");
	fs.pixel_format = V4L2_PIX_FMT_MJPEG;
	CHECK(usbvc_v4l2_enum_framesizes(&st, &fs) == 0 && fs.discrete.width == 1920, "FRAMESIZES MJPEG 0 = 1920");
	memset(&fi, 0, sizeof (fi)); fi.pixel_format = V4L2_PIX_FMT_YUYV; fi.width = 640; fi.height = 480;
	CHECK(usbvc_v4l2_enum_frameintervals(&st, &fi) == 0 && fi.type == V4L2_FRMIVAL_TYPE_DISCRETE &&
	    fi.discrete.numerator == 1 && fi.discrete.denominator == 30,
	    "FRAMEINTERVALS 640x480 0 = 1/30 (stock 0033: 333333/10000000)");
	fi.index = 1;
	CHECK(usbvc_v4l2_enum_frameintervals(&st, &fi) == 0 && fi.discrete.numerator == 1 &&
	    fi.discrete.denominator == 15, "FRAMEINTERVALS 640x480 1 = 1/15");
	fi.index = 2;
	CHECK(usbvc_v4l2_enum_frameintervals(&st, &fi) == EINVAL, "FRAMEINTERVALS past the end: EINVAL");
	fi.index = 0; fi.width = 1280; fi.height = 720;
	CHECK(usbvc_v4l2_enum_frameintervals(&st, &fi) == 0 && fi.type == V4L2_FRMIVAL_TYPE_STEPWISE &&
	    fi.stepwise.min.numerator == 1 && fi.stepwise.min.denominator == 30 &&
	    fi.stepwise.max.numerator == 1 && fi.stepwise.max.denominator == 5 &&
	    fi.stepwise.step.numerator == 1 && fi.stepwise.step.denominator == 30,
	    "FRAMEINTERVALS 1280x720 = stepwise 1/30..1/5, step 1/30");
	fi.index = 1;
	CHECK(usbvc_v4l2_enum_frameintervals(&st, &fi) == EINVAL, "FRAMEINTERVALS stepwise index 1: EINVAL");
	fi.index = 0; fi.width = 800; fi.height = 600;
	CHECK(usbvc_v4l2_enum_frameintervals(&st, &fi) == EINVAL, "FRAMEINTERVALS unknown size: EINVAL");
	memset(&f, 0, sizeof (f)); f.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	f.fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV; f.fmt.pix.width = 1200; f.fmt.pix.height = 700;
	CHECK(usbvc_v4l2_try_format(&st, &f) == 0 && f.fmt.pix.width == 1280 && f.fmt.pix.height == 720 &&
	    f.fmt.pix.bytesperline == 2560 && f.fmt.pix.sizeimage == 0x1c2000 && f.fmt.pix.field == V4L2_FIELD_NONE,
	    "TRY_FMT YUYV 1200x700 -> 1280x720");
	f.fmt.pix.pixelformat = V4L2_PIX_FMT_NV12; f.fmt.pix.width = 0; f.fmt.pix.height = 0;
	CHECK(usbvc_v4l2_try_format(&st, &f) == 0 && f.fmt.pix.pixelformat == V4L2_PIX_FMT_YUYV &&
	    f.fmt.pix.width == 640, "TRY_FMT unknown format -> the first format, smallest size for 0x0");
	f.type = 2;
	CHECK(usbvc_v4l2_try_format(&st, &f) == EINVAL, "TRY_FMT non-capture type: EINVAL");
	CHECK(sizeof (struct v4l2_pix_format) == 48 && sizeof (struct v4l2_frmsizeenum) == 44 &&
	    sizeof (struct v4l2_frmivalenum) == 52 && sizeof (struct v4l2_exportbuffer) == 64 &&
	    sizeof (struct v4l2_selection) == 64 && sizeof (struct v4l2_query_ext_ctrl) == 232 &&
	    sizeof (struct v4l2_capability) == 104, "struct sizes = Linux's (x86_64)");
	CHECK(mutex_depth == 0, "usbvc_mutex released on every 0033 path");
}

/*
 * S_PARM and G_PARM speak reduced fractions to the application and exact 100 ns intervals to the device: S_PARM
 * 1/30 commits 333333, and G_PARM reads that back as 1/30.
 */
static void
parm_checks(void)
{
	struct v4l2_streamparm p; uint32_t iv;

	grp[0].cur_frame = &fr1[0]; strm.cur_format_group = &grp[0];
	memset(&p, 0, sizeof (p)); p.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
	p.parm.capture.timeperframe.numerator = 1; p.parm.capture.timeperframe.denominator = 15;
	CHECK(usbvc_v4l2_set_parm(&st, &p) == USB_SUCCESS && p.parm.capture.timeperframe.numerator == 1 &&
	    p.parm.capture.timeperframe.denominator == 15, "S_PARM 1/15 answers 1/15 (stock: 666666/10000000)");
	LE_TO_UINT32(strm.ctrl_pc.dwFrameInterval, 0, iv);
	CHECK(iv == 666666 && probe_commits == 2, "S_PARM 1/15 probes and commits the device's exact 666666");
	p.parm.capture.timeperframe.numerator = 1; p.parm.capture.timeperframe.denominator = 30;
	CHECK(usbvc_v4l2_set_parm(&st, &p) == USB_SUCCESS && p.parm.capture.timeperframe.numerator == 1 &&
	    p.parm.capture.timeperframe.denominator == 30, "S_PARM 1/30 answers 1/30");
	LE_TO_UINT32(strm.ctrl_pc.dwFrameInterval, 0, iv);
	CHECK(iv == 333333, "S_PARM 1/30 commits 333333");
	CHECK(usbvc_v4l2_get_parm(&st, &p) == USB_SUCCESS && p.parm.capture.timeperframe.numerator == 1 &&
	    p.parm.capture.timeperframe.denominator == 30 && p.parm.capture.capability == V4L2_CAP_TIMEPERFRAME,
	    "G_PARM reads 333333 back as 1/30");
	CHECK(mutex_depth == 0, "usbvc_mutex released on the parm paths");
}
#endif

#ifdef HAVE_0038
/* usbvc_simplify_fraction() on 100 ns UVC intervals, and its edges */
static int
simp(uint32_t n, uint32_t d, uint32_t wn, uint32_t wd)
{
	usbvc_simplify_fraction(&n, &d);
	if (n == wn && d == wd)
		return (1);
	printf("     got %u/%u, want %u/%u\n", n, d, wn, wd);
	return (0);
}

static void
fraction_checks(void)
{
	CHECK(simp(333333, 10000000, 1, 30), "simplify 333333 -> 1/30");
	CHECK(simp(666666, 10000000, 1, 15), "simplify 666666 -> 1/15");
	CHECK(simp(400000, 10000000, 1, 25), "simplify 400000 -> 1/25");
	CHECK(simp(166666, 10000000, 1, 60), "simplify 166666 -> 1/60");
	CHECK(simp(500000, 10000000, 1, 20), "simplify 500000 -> 1/20");
	CHECK(simp(1000000, 10000000, 1, 10), "simplify 1000000 -> 1/10");
	CHECK(simp(333007, 10000000, 333007, 10000000), "simplify 333007/10000000: nothing simpler, unchanged");
	CHECK(simp(10000, 10000000, 1, 1000), "simplify 10000 -> 1/1000 (a big term after the first two stays)");
	CHECK(simp(20000000, 10000000, 2, 1), "simplify 20000000 -> 2/1 (longer than a second)");
	CHECK(simp(7, 0, 7, 0), "simplify x/0: left alone");
	CHECK(simp(0xffffffffu, 1, 0xffffffffu, 1), "simplify 0xffffffff/1: no overflow");
}
#endif

int
main(void)
{
	soft = &st; st.usbvc_curr_strm = &strm; (void) usbvc_statep;
	poll_checks();
#ifdef HAVE_0038
	fraction_checks();
#endif
#ifdef HAVE_0033
	ioctl_checks();
	parm_checks();
#endif
	printf("%d/%d checks passed\n", checks - fails, checks);
	return (fails != 0);
}
