/*
 * test-libdlwlan-convert.c: unit test for the mode and speed conversions that
 * scripts/patches/0037-dladm-show-wifi-ac-ax-and-ifspeed.patch adds to
 * libdladm's libdlwlan.c.  The converters are static, so this file includes
 * libdlwlan.c itself and links against libdladm for everything else.  It needs
 * no WiFi link: it checks the pure functions on every value and boundary.
 *
 * Built and run by scripts/test-libdlwlan-convert.sh.  Exits 0 when every case
 * passes, 1 otherwise, and prints one line per failure.
 */
#include "libdlwlan.c"

static int failures;

static void
check_mode(const char *what, dladm_wlan_mode_t got, dladm_wlan_mode_t want)
{
	if (got != want) {
		(void) printf("FAIL %s: mode %d, want %d\n", what, got, want);
		failures++;
	}
}

static void
check_str(const char *what, const char *got, const char *want)
{
	if (strcmp(got, want) != 0) {
		(void) printf("FAIL %s: \"%s\", want \"%s\"\n", what, got, want);
		failures++;
	}
}

/*
 * Every mac_wifi_media_t value maps to its dladm mode, and values that carry
 * no mode (unknown, not associated, beyond the enum) map to NONE, which tells
 * dladm_wlan_get_linkattr() to keep the PHY_CONFIG mode.
 */
static void
test_media(void)
{
	static const struct {
		uint32_t		media;
		dladm_wlan_mode_t	mode;
	} cases[] = {
		{ WIFI_MEDIA_UNKNOWN,		DLADM_WLAN_MODE_NONE },
		{ WIFI_MEDIA_NONE,		DLADM_WLAN_MODE_NONE },
		{ WIFI_MEDIA_80211A,		DLADM_WLAN_MODE_80211A },
		{ WIFI_MEDIA_80211B,		DLADM_WLAN_MODE_80211B },
		{ WIFI_MEDIA_80211G,		DLADM_WLAN_MODE_80211G },
		{ WIFI_MEDIA_80211N_2GHZ,	DLADM_WLAN_MODE_80211GN },
		{ WIFI_MEDIA_80211N_5GHZ,	DLADM_WLAN_MODE_80211AN },
		{ WIFI_MEDIA_80211AC,		DLADM_WLAN_MODE_80211AC },
		{ WIFI_MEDIA_80211AX_2GHZ,	DLADM_WLAN_MODE_80211AX },
		{ WIFI_MEDIA_80211AX_5GHZ,	DLADM_WLAN_MODE_80211AX },
		{ WIFI_MEDIA_80211AX_6GHZ,	DLADM_WLAN_MODE_80211AX },
		{ WIFI_MEDIA_80211AX_6GHZ + 1,	DLADM_WLAN_MODE_NONE },
		{ UINT32_MAX,			DLADM_WLAN_MODE_NONE },
	};
	char what[64];

	for (size_t i = 0; i < sizeof (cases) / sizeof (cases[0]); i++) {
		(void) snprintf(what, sizeof (what), "media %u", cases[i].media);
		check_mode(what, do_convert_media(cases[i].media),
		    cases[i].mode);
	}
}

/*
 * ifspeed (b/s) to 500 kb/s units, rounded to nearest; 0 for unknown, for a
 * speed below a quarter-megabit, and for one the uint32_t cannot hold.
 */
static void
test_ifspeed(void)
{
	static const struct {
		uint64_t		bps;
		dladm_wlan_speed_t	units;
	} cases[] = {
		{ 0,				0 },
		{ 1,				0 },
		{ 249999,			0 },
		{ 250000,			1 },
		{ 1000000,			2 },
		{ 54000000,			108 },
		{ 63500000,			127 },
		{ 65000000,			130 },
		{ 866666667,			1733 },
		{ 1201000000,			2402 },
		{ 2401961000ULL,		4804 },
		{ 500000ULL * (UINT32_MAX - 1),	UINT32_MAX - 1 },
		{ 500000ULL * UINT32_MAX,	0 },
		{ UINT64_MAX,			0 },
	};

	for (size_t i = 0; i < sizeof (cases) / sizeof (cases[0]); i++) {
		dladm_wlan_speed_t got = do_convert_ifspeed(cases[i].bps);

		if (got != cases[i].units) {
			(void) printf("FAIL ifspeed %llu: %u, want %u\n",
			    (unsigned long long)cases[i].bps, got,
			    cases[i].units);
			failures++;
		}
	}
}

/* The strings show-wifi prints, and the names connect-wifi -m takes. */
static void
test_strings(void)
{
	char buf[DLADM_STRSIZE];
	dladm_wlan_mode_t m;
	dladm_wlan_speed_t s;

	m = DLADM_WLAN_MODE_80211AC;
	check_str("mode2str ac", dladm_wlan_mode2str(&m, buf), "ac");
	m = DLADM_WLAN_MODE_80211AX;
	check_str("mode2str ax", dladm_wlan_mode2str(&m, buf), "ax");
	m = DLADM_WLAN_MODE_80211AN;
	check_str("mode2str an", dladm_wlan_mode2str(&m, buf), "n");
	m = DLADM_WLAN_MODE_80211GN;
	check_str("mode2str gn", dladm_wlan_mode2str(&m, buf), "n");
	m = DLADM_WLAN_MODE_80211A;
	check_str("mode2str a", dladm_wlan_mode2str(&m, buf), "a");

	s = do_convert_ifspeed(866666667);
	check_str("speed2str 866.7M", dladm_wlan_speed2str(&s, buf), "866.5");
	s = do_convert_ifspeed(1201000000);
	check_str("speed2str 1201M", dladm_wlan_speed2str(&s, buf), "1201");

	/* A scan result cannot say ac or ax, so -m refuses them. */
	if (dladm_wlan_str2mode("ac", &m) != DLADM_STATUS_BADARG ||
	    dladm_wlan_str2mode("ax", &m) != DLADM_STATUS_BADARG) {
		(void) printf("FAIL str2mode accepts ac or ax\n");
		failures++;
	}
	if (dladm_wlan_str2mode("n", &m) != DLADM_STATUS_OK ||
	    m != DLADM_WLAN_MODE_80211GN) {
		(void) printf("FAIL str2mode n\n");
		failures++;
	}
}

int
main(void)
{
	test_media();
	test_ifspeed();
	test_strings();
	if (failures != 0) {
		(void) printf("%d failure(s)\n", failures);
		return (1);
	}
	(void) printf("test-libdlwlan-convert: all passed\n");
	return (0);
}
