/* SPDX-License-Identifier: MIT */
/*
 * test-loudness: the unit tests of solnix_loudness, run in its build.  The test includes the
 * plugin's source, so it drives the same descriptor the host loads and can read the meter's
 * state.  Built with one of these, it is a negative control, and the build requires it to fail
 * the named test:
 *   -DSOLNIX_LOUDNESS_TEST_NO_LIMITER     the limiter's gain never moves: c-ceiling;
 *   -DSOLNIX_LOUDNESS_TEST_NO_GATE        no -70 LUFS gate: g-gate (-80 dBFS noise gets boosted);
 *   -DSOLNIX_LOUDNESS_TEST_LOOKAHEAD_5MS  a 5 ms look-ahead: e-click (steps over 0.05 dB).
 *
 * Every test runs the plugin as a host would: activate, then run() over 1024-sample blocks, at
 * 48 kHz (and the K-weighting and click tests at 44.1 kHz too).  Output: one line per test,
 * "PASS <name> ..." or "FAIL <name> ...", then "ok" when all passed.  The exit status is the
 * number of failures.
 */
#include "solnix_loudness.c"
#include <stdio.h>

#define BLOCK 1024

/* The control values a test runs with: the defaults unless it changes them. */
struct controls {
	float target, max_boost, release, ceiling, enable, latency;
};

static const struct controls defaults = { -16.0f, 12.0f, 4.0f, -1.0f, 1.0f, 0.0f };

/* A plugin instance and its control storage. */
struct rig {
	LADSPA_Handle h;
	struct controls c;
	unsigned long rate;
};

/* A stereo test signal and the plugin's output for it, n samples each. */
struct sig {
	float *l, *r, *ol, *or;
	size_t n;
};

static int failures;

static void report(int ok, const char *name, const char *fmt, double a, double b)
{
	printf("%s %s ", ok ? "PASS" : "FAIL", name);
	printf(fmt, a, b);
	putchar('\n');
	failures += !ok;
}

static void rig_open(struct rig *r, unsigned long rate, const struct controls *c)
{
	const LADSPA_Descriptor *d = ladspa_descriptor(0);

	r->rate = rate;
	r->c = *c;
	r->h = d->instantiate(d, rate);
	if (r->h == NULL) {
		printf("FAIL instantiate at %lu Hz\n", rate);
		exit(1);
	}
	d->connect_port(r->h, P_TARGET, &r->c.target);
	d->connect_port(r->h, P_MAX_BOOST, &r->c.max_boost);
	d->connect_port(r->h, P_RELEASE, &r->c.release);
	d->connect_port(r->h, P_CEILING, &r->c.ceiling);
	d->connect_port(r->h, P_ENABLE, &r->c.enable);
	d->connect_port(r->h, P_LATENCY, &r->c.latency);
	d->activate(r->h);
}

/* Run the whole signal through the plugin, in BLOCK-sized calls. */
static void rig_run(struct rig *r, struct sig *s)
{
	const LADSPA_Descriptor *d = ladspa_descriptor(0);

	for (size_t off = 0; off < s->n; off += BLOCK) {
		unsigned long m = s->n - off < BLOCK ? (unsigned long)(s->n - off) : BLOCK;

		d->connect_port(r->h, P_IN_L, s->l + off);
		d->connect_port(r->h, P_IN_R, s->r + off);
		d->connect_port(r->h, P_OUT_L, s->ol + off);
		d->connect_port(r->h, P_OUT_R, s->or + off);
		d->run(r->h, m);
	}
}

static void rig_close(struct rig *r)
{
	ladspa_descriptor(0)->cleanup(r->h);
}

static float *buf(size_t n)
{
	float *p = calloc(n, sizeof(float));

	if (p == NULL) {
		printf("FAIL out of memory\n");
		exit(1);
	}
	return p;
}

/* A silent signal of n samples. */
static struct sig sig_new(size_t n)
{
	struct sig s = { buf(n), buf(n), buf(n), buf(n), n };

	return s;
}

static void sig_free(struct sig *s)
{
	free(s->l);
	free(s->r);
	free(s->ol);
	free(s->or);
}

static double db(double v)
{
	return 20.0 * log10(v);
}

/* A 997 Hz sine at peak dBFS from sample start to end, in both channels. */
static void sine(struct sig *s, size_t start, size_t end, double peak_dbfs, double rate)
{
	double a = pow(10.0, peak_dbfs / 20.0);

	for (size_t i = start; i < end; i++)
		s->l[i] = s->r[i] = (float)(a * sin(2.0 * M_PI * 997.0 * (double)i / rate));
}

/* xorshift noise, uniform in [-a, a] (a fixed seed, so every run is the same). */
static uint32_t rng = 0x9e3779b9u;

static float noise(double a)
{
	rng ^= rng << 13;
	rng ^= rng >> 17;
	rng ^= rng << 5;
	return (float)(a * ((double)rng / 2147483647.5 - 1.0));
}

/*
 * The true peak of a stereo buffer in dBTP, measured independently of the plugin's limiter: a
 * 16x windowed-sinc interpolation (32 taps a side, Blackman window), plus the samples
 * themselves.  BS.1770-5 Annex 2's table puts the 16x under-read at 0.04 dB at most.
 * shortcut: it interpolates only next to samples within 12 dB of the buffer's sample peak (an
 * inter-sample peak 12 dB over both its neighbours needs a pathological signal, which no test
 * plays); scan every pair if a test ever does.
 */
#define TP_HALF 32
#define TP_OS 16
static double true_peak_dbtp(const float *l, const float *r, size_t n)
{
	static double kern[TP_OS][2 * TP_HALF];
	double peak = 0.0, floor_lin = 0.0;

	for (int p = 1; p < TP_OS; p++) {
		for (int k = -TP_HALF + 1; k <= TP_HALF; k++) {
			double t = (double)k - (double)p / TP_OS;
			double u = M_PI * t / TP_HALF;
			double w = 0.42 + 0.5 * cos(u) + 0.08 * cos(2 * u);

			kern[p][k + TP_HALF - 1] = sin(M_PI * t) / (M_PI * t) * w;
		}
	}
	for (size_t i = 0; i < n; i++)
		floor_lin = fmax(floor_lin, fmax(fabs(l[i]), fabs(r[i])));
	floor_lin *= 0.25;
	for (int ch = 0; ch < 2; ch++) {
		const float *x = ch ? r : l;

		for (size_t i = 0; i < n; i++) {
			peak = fmax(peak, fabs(x[i]));
			if (fabs(x[i]) < floor_lin && (i + 1 >= n || fabs(x[i + 1]) < floor_lin))
				continue;
			for (int p = 1; p < TP_OS; p++) {
				double v = 0.0;

				for (int k = -TP_HALF + 1; k <= TP_HALF; k++) {
					long j = (long)i + k;

					if (j >= 0 && j < (long)n)
						v += x[j] * kern[p][k + TP_HALF - 1];
				}
				peak = fmax(peak, fabs(v));
			}
		}
	}
	return peak > 0.0 ? db(peak) : -HUGE_VAL;
}

/* The RMS of the left output over [start, end), as a sine's peak dBFS (a -40 dBFS sine: -40). */
static double sine_level_db(const struct sig *s, size_t start, size_t end)
{
	double acc = 0.0;

	for (size_t i = start; i < end; i++)
		acc += (double)s->ol[i] * s->ol[i];
	return db(sqrt(2.0 * acc / (double)(end - start)));
}

/*
 * The largest sample-to-sample step of the applied gain, in dB: the ratio of the left output to
 * the delayed left input, where the input is large enough (above -60 dBFS) for the ratio to be
 * exact.
 */
static double max_gain_step_db(const struct sig *s, unsigned delay)
{
	double prev = NAN, worst = 0.0;

	for (size_t i = delay; i < s->n; i++) {
		double x = s->l[i - delay], g;

		if (fabs(x) < 1e-3) {
			prev = NAN;
			continue;
		}
		g = db(fabs(s->ol[i] / x));
		if (!isnan(prev) && fabs(g - prev) > worst)
			worst = fabs(g - prev);
		prev = g;
	}
	return worst;
}

/* (a) BS.1770's check, per Tech 3341: a 997 Hz stereo sine at -20 dBFS reads -20.0 +/- 0.1. */
static void test_a(unsigned long rate, const char *name)
{
	struct sig s = sig_new(rate * 2);
	struct rig g;

	sine(&s, 0, s.n, -20.0, (double)rate);
	rig_open(&g, rate, &defaults);
	rig_run(&g, &s);
	double m = momentary_lufs(g.h);
	report(fabs(m + 20.0) <= 0.1, name, "momentary %.3f LUFS (want -20.0 +/- 0.1) at %.0f Hz",
	       m, (double)rate);
	rig_close(&g);
	sig_free(&s);
}

/*
 * (b) a -40 dBFS passage, 10 s after it starts, has risen by maxBoost +/- 1 dB.  It reads
 * -40 LUFS, 24 dB under the target, so the clamp is what sets the gain.
 */
static void test_b(void)
{
	struct sig s = sig_new(12 * 48000);
	struct rig g;

	sine(&s, 0, s.n, -40.0, 48000.0);
	rig_open(&g, 48000, &defaults);
	rig_run(&g, &s);
	double rise = sine_level_db(&s, 10 * 48000, 10 * 48000 + 24000) - (-40.0);
	report(fabs(rise - 12.0) <= 1.0, "b-boost", "rise after 10 s %.2f dB (want %.0f +/- 1)",
	       rise, 12.0);
	rig_close(&g);
	sig_free(&s);
}

/*
 * (c) and (e) at the defaults' worst case: a quiet passage long enough for the full +12 dB
 * boost, then a 0 dBFS click (a 2 ms 997 Hz burst at full scale) and the passage again.  The
 * click needs 13 dB of reduction.  The output's true peak stays at or under the ceiling, and no
 * sample-to-sample gain step exceeds 0.05 dB.
 */
static void test_click(unsigned long rate, const char *name_c, const char *name_e)
{
	struct sig s = sig_new(14 * rate);
	size_t click = 12 * rate;
	struct rig g;

	sine(&s, 0, s.n, -40.0, (double)rate);
	sine(&s, click, click + rate / 500, 0.0, (double)rate);
	rig_open(&g, rate, &defaults);
	rig_run(&g, &s);
	double tp = true_peak_dbtp(s.ol, s.or, s.n);
	double step = max_gain_step_db(&s, (unsigned)g.c.latency);
	report(tp <= -1.0, name_c, "output true peak %.3f dBTP (want <= ceiling %.1f)", tp, -1.0);
	report(step <= 0.05, name_e, "largest gain step %.4f dB a sample (want <= %.2f)",
	       step, 0.05);
	rig_close(&g);
	sig_free(&s);
}

/* (d) digital silence in, digital silence out, and the gain never moves. */
static void test_d(void)
{
	struct sig s = sig_new(5 * 48000);
	size_t bad = 0;
	struct rig g;

	for (size_t i = 0; i < s.n; i++)
		s.ol[i] = s.or[i] = 1.0f;
	rig_open(&g, 48000, &defaults);
	rig_run(&g, &s);
	for (size_t i = 0; i < s.n; i++)
		bad += s.ol[i] != 0.0f || s.or[i] != 0.0f;
	double gain = ((struct loud *)g.h)->lev_db;
	report(bad == 0 && gain == 0.0, "d-silence", "%.0f non-zero samples, leveller gain %.3f dB",
	       (double)bad, gain);
	rig_close(&g);
	sig_free(&s);
}

/*
 * (e) through level changes: -10 dBFS, then -40 dBFS, then -6 dBFS, so the leveller's attack and
 * release and the limiter all move.  No gain step exceeds 0.05 dB, and where the -6 dBFS passage
 * meets the boost the quiet one earned, the true peak stays at the ceiling.
 */
static void test_e(void)
{
	struct sig s = sig_new(30 * 48000);
	struct rig g;

	sine(&s, 0, 4 * 48000, -10.0, 48000.0);
	sine(&s, 4 * 48000, 20 * 48000, -40.0, 48000.0);
	sine(&s, 20 * 48000, s.n, -6.0, 48000.0);
	rig_open(&g, 48000, &defaults);
	rig_run(&g, &s);
	double step = max_gain_step_db(&s, (unsigned)g.c.latency);
	double tp = true_peak_dbtp(s.ol + 20 * 48000, s.or + 20 * 48000, 2 * 48000);
	report(step <= 0.05 && tp <= -1.0, "e-steps",
	       "largest gain step %.4f dB a sample, true peak %.3f dBTP", step, tp);
	rig_close(&g);
	sig_free(&s);
}

/* (g) -80 dBFS noise for 10 s: under the -70 LUFS gate, so the gain holds at 0 dB. */
static void test_g(void)
{
	struct sig s = sig_new(10 * 48000);
	double a = pow(10.0, -80.0 / 20.0) * sqrt(3.0);
	struct rig g;

	for (size_t i = 0; i < s.n; i++) {
		s.l[i] = noise(a);
		s.r[i] = noise(a);
	}
	rig_open(&g, 48000, &defaults);
	rig_run(&g, &s);
	double gain = ((struct loud *)g.h)->lev_db, m = momentary_lufs(g.h);
	report(gain == 0.0, "g-gate", "leveller gain %.3f dB on noise at %.1f LUFS (want 0)",
	       gain, m);
	rig_close(&g);
	sig_free(&s);
}

/* Off: the output is the input delayed by the reported latency, bit for bit. */
static void test_off(void)
{
	struct sig s = sig_new(3 * 48000);
	struct controls c = defaults;
	size_t bad = 0;
	struct rig g;

	for (size_t i = 0; i < s.n; i++) {
		s.l[i] = noise(0.5);
		s.r[i] = noise(0.5);
	}
	c.enable = 0.0f;
	rig_open(&g, 48000, &c);
	rig_run(&g, &s);
	unsigned d = (unsigned)g.c.latency;
	for (size_t i = 0; i < s.n; i++) {
		if (i < d)
			bad += s.ol[i] != 0.0f || s.or[i] != 0.0f;
		else
			bad += s.ol[i] != s.l[i - d] || s.or[i] != s.r[i - d];
	}
	report(bad == 0 && d == 288, "off-bitexact",
	       "%.0f differing samples, latency %.0f samples (want 288)", (double)bad, (double)d);
	rig_close(&g);
	sig_free(&s);
}

int main(void)
{
	test_a(48000, "a-kweight-48k");
	test_a(44100, "a-kweight-44k1");
	test_b();
	test_click(48000, "c-ceiling", "e-click");
	test_click(44100, "c-ceiling-44k1", "e-click-44k1");
	test_d();
	test_e();
	test_g();
	test_off();
	if (failures == 0)
		printf("ok\n");
	return failures;
}
