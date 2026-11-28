/*
 * hph.c -- run illumos-gate's hidparser (built from a source tree with
 * shim.h) on HID report descriptors, as hid(4D)'s attach does: one
 * hidparser_parse_report_descriptor() per file, then the top-level
 * collection usage.  Prints one line per file, "OK" or "FAIL", and exits 1
 * if any descriptor failed.
 */
#include "shim.h"
#include <sys/usb/clients/hid/hid.h>
#include <sys/usb/clients/hidparser/hidparser.h>
#include <sys/usb/clients/hidparser/hid_parser_driver.h>

int hph_verbose;
struct mod_ops mod_miscops;

int
main(int argc, char **argv)
{
	int a, bad = 0;

	hph_verbose = getenv("HPH_VERBOSE") != NULL;
	for (a = 1; a < argc; a++) {
		FILE *f = fopen(argv[a], "rb");
		uchar_t buf[8192];
		size_t n;
		hidparser_handle_t h;
		usb_hid_descr_t hd = { 9, 0x21, 0x111, 0, 1, 0x22, 0 };
		uint_t up = 0, u = 0;
		int r;

		if (f == NULL) {
			perror(argv[a]);
			return (2);
		}
		n = fread(buf, 1, sizeof (buf), f);
		(void) fclose(f);
		hd.wReportDescriptorLength = (ushort_t)n;
		r = hidparser_parse_report_descriptor(buf, n, &hd, &h);
		if (r == HIDPARSER_SUCCESS) {
			(void) hidparser_get_top_level_collection_usage(h,
			    &up, &u);
			(void) hidparser_free_report_descriptor_handle(h);
		}
		printf("%s %s %zu 0x%x/0x%x\n", r == HIDPARSER_SUCCESS ?
		    "OK" : "FAIL", argv[a], n, up, u);
		bad += r != HIDPARSER_SUCCESS;
	}
	return (bad != 0);
}
