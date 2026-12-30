/* hmock.h: the kernel types and calls the extracted usbvc functions use, as userland mocks (test-usbvc-v4l2.sh). */
#include <errno.h>
#include <poll.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <assert.h>
#ifndef POLLET
#define	POLLET	0x2000
#endif
typedef unsigned long dev_t_;
#define	dev_t dev_t_
typedef int boolean_t;
#define	B_TRUE 1
#define	B_FALSE 0
typedef unsigned char uchar_t;
struct pollhead { int dummy; };
typedef struct { int held; } kmutex_t;
static int mutex_depth;
#define	mutex_enter(m)	((m)->held++, mutex_depth++)
#define	mutex_exit(m)	((m)->held--, mutex_depth--)
#define	ASSERT(x)	assert(x)
typedef struct { int n; } list_t;
#define	list_is_empty(l)	((l)->n == 0)
#define	USB_DEV_ONLINE		1
#define	USB_DEV_DISCONNECTED	2
#define	VS_FORMAT_UNCOMPRESSED	0x04
#define	VS_FORMAT_MJPEG		0x06
#define	USBVC_FRAME_INTERVAL_DENOMINATOR 10000000
#define	LE_TO_UINT16(src, off, des)	{ des = (src)[(off)] | ((src)[(off) + 1] << 8); }
#define	LE_TO_UINT32(src, off, des)	{ des = (uint32_t)(src)[(off)] | ((uint32_t)(src)[(off) + 1] << 8) | \
	((uint32_t)(src)[(off) + 2] << 16) | ((uint32_t)(src)[(off) + 3] << 24); }
#define	bzero(p, n)	memset((p), 0, (n))
#define	min(a, b)	((a) < (b) ? (a) : (b))
#define	USB_DPRINTF_L2(...)	((void)0)
#define	USB_DPRINTF_L3(...)	((void)0)
#define	USB_DPRINTF_L4(...)	((void)0)
typedef struct { uint8_t bDescriptorSubType, bFormatIndex; } usbvc_format_descr_t;
typedef struct { uint8_t bFrameIndex, wWidth[2], wHeight[2], dwMaxVideoFrameBufferSize[4],
	dwDefaultFrameInterval[4], bFrameIntervalType; } usbvc_frame_descr_t;
typedef struct { usbvc_frame_descr_t *descr; uint32_t dwMinFrameInterval, dwMaxFrameInterval,
	dwFrameIntervalStep; uint8_t *dwFrameInterval; } usbvc_frames_t;
typedef struct { usbvc_format_descr_t *format; usbvc_frames_t *frames; uint8_t frame_cnt, v4l2_bpp, v4l2_color;
	uint32_t v4l2_pixelformat; usbvc_frames_t *cur_frame; } usbvc_format_group_t;
typedef struct { list_t uv_buf_done; unsigned buf_cnt; } usbvc_buf_grp_t;
typedef unsigned int uint_t;
#define	USB_SUCCESS	0
#define	USB_FAILURE	(-1)
#define	VS_PROBE_CONTROL	0x01
#define	VS_COMMIT_CONTROL	0x02
#define	USBVC_MAX_READ_BUF_NUM	40
#define	UINT32_TO_LE(src, off, des)	{ (des)[(off)] = 0xff & (src); (des)[(off) + 1] = 0xff & ((src) >> 8); \
	(des)[(off) + 2] = 0xff & ((src) >> 16); (des)[(off) + 3] = 0xff & ((src) >> 24); }
#define	bcopy(s, d, n)	memcpy((d), (s), (n))
typedef struct { uint8_t bmHint[2], bFormatIndex, bFrameIndex, dwFrameInterval[4]; } usbvc_vs_probe_commit_t;
typedef struct { uint8_t fmtgrp_cnt; usbvc_format_group_t *format_group; usbvc_buf_grp_t buf_read, buf_map;
	usbvc_format_group_t *cur_format_group; usbvc_vs_probe_commit_t ctrl_pc; uint8_t buf_read_num; }
	usbvc_stream_if_t;
typedef struct { int usbvc_dev_state; kmutex_t usbvc_mutex; usbvc_stream_if_t *usbvc_curr_strm;
	struct pollhead usbvc_pollhead; } usbvc_state_t;
static usbvc_state_t *soft;
static void *usbvc_statep;
#define	ddi_get_soft_state(sp, m)	((void)(sp), (void)(m), soft)
#define	getminor(d)	((int)(d))
/* sunddi.c nochpoll(): what stock usbvc's cb_ops poll entry runs */
static int nochpoll(dev_t d, short e, int a, short *r, struct pollhead **p)
{ (void)d; (void)e; (void)a; (void)r; (void)p; return (ENXIO); }
/* the device's side of probe/commit: it takes the requested interval (a real camera may round it) */
static int probe_commits;
static int usbvc_vs_set_probe_commit(usbvc_state_t *u, usbvc_stream_if_t *s, usbvc_vs_probe_commit_t *c, uchar_t cs)
{ (void)u; (void)s; (void)c; (void)cs; probe_commits++; return (USB_SUCCESS); }
