/* SPDX-License-Identifier: MIT */
/*
 * solnix_loudness: a stereo loudness leveller and true-peak limiter as one LADSPA plugin
 * (label solnix_loudness), for PipeWire's filter-chain.  services.pipewire.loudness
 * (modules/config/pipewire.nix) runs it as the last node of a filter-chain sink.
 *
 * Sources: ITU-R BS.1770-5 (the K-weighting pre-filter of Tables 1 and 2, the -0.691 constant,
 * the -70 LKFS absolute gate, and the 4x true-peak interpolator of Annex 2), EBU Tech 3341 (the
 * 400 ms momentary window, updated at least 10 times a second), and textbook dynamics design
 * (one-pole gain smoothing in dB; a look-ahead limiter made of a minimum hold and a moving
 * average).
 *
 * The leveller measures the input, not its own output (a feed-forward design):
 *   - Both channels pass through the two K-weighting stages.  The table coefficients are for
 *     48 kHz, so the plugin re-derives each stage for the actual rate (kw_design()).
 *   - The mean square of the weighted signal is kept over four 100 ms sub-blocks, so the 400 ms
 *     momentary loudness, -0.691 + 10 log10(z_L + z_R), updates every 100 ms.
 *   - Below -70 LUFS the gain holds: silence and near-silence never get boosted.  Otherwise the
 *     target gain is target - loudness, clamped to [-20 dB, +maxBoost].
 *   - A one-pole smoother in dB moves the gain towards the target on every sample.  The attack
 *     (gain going down) takes 0.5 s, the release (gain going up) the release control.  Both are
 *     10% to 90% rise times, so the pole's time constant is the time / ln 9.
 *
 * The limiter sees the levelled signal and delays it by the look-ahead, D samples
 * (lookahead_samples()):
 *   - The true peak of each new sample is the largest of the four Annex 2 interpolator phases
 *     and the sample itself, over both channels (the channels share one gain).  The gain that
 *     would hold that peak at the ceiling, in dB, enters a minimum hold of H = D + 2 samples and
 *     then a moving average of A = D - 12 samples.  The average reaches the held minimum A - 1
 *     samples after the peak is seen, and stays at or below it until the hold ends, so the whole
 *     interpolator span around the peak (y[n - 11] to y[n]) leaves the delay line with the full
 *     reduction in place.
 *   - Going down, the gain follows that average at once.  Going up, it releases with a 50 ms
 *     one-pole.
 *   - The step arithmetic: the average moves by at most (the reduction) / A per sample.  With
 *     D = 288 and A = 276, a reduction up to 13.8 dB (0.05 x 276) keeps every step within
 *     0.05 dB.  The worst case at the defaults needs 13.01 dB: a 0 dBFS click boosted by 12 dB,
 *     brought down to -1 dBTP less LIM_MARGIN_DB.  That is 0.0471 dB a sample; the leveller adds
 *     at most 0.003 dB (its attack pole times the widest target swing).  A 5 ms look-ahead
 *     (240 samples, A = 228) would give 0.057 dB.  The limit is per sample, so the sample count
 *     is what matters at any rate: D is 6 ms but never under 288 samples (at 44.1 kHz, 6 ms is
 *     265 samples, so D is 288, 6.5 ms).
 *   - NB: a click whose inter-sample peak is over 0 dBTP (a 0 dBFS square wave or an fs/4 tone,
 *     up to about +3 dBTP) needs more than 13.8 dB at the defaults.  The ceiling still holds,
 *     but its steps exceed 0.05 dB, at (the reduction) / 276 a sample.
 *   - Latency: D samples, reported on the "latency" output port, which filter-chain adds to the
 *     graph's latency.
 *
 * NB: the enable control switches at once (no crossfade).  Off, the output is the input delayed
 * by D, bit for bit.  The meters keep running, so turning it back on resumes from the current
 * reading.
 */
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <ladspa.h>

enum {
	P_IN_L, P_IN_R, P_OUT_L, P_OUT_R,
	P_TARGET, P_MAX_BOOST, P_RELEASE, P_CEILING, P_ENABLE, P_LATENCY,
	N_PORTS
};

#define GATE_LUFS (-70.0)
#define MIN_GAIN_DB (-20.0)
#define ATTACK_S 0.5
#define LIM_RELEASE_S 0.05
#define LOOKAHEAD_S 0.006
#define LOOKAHEAD_MIN 288	/* samples: the header's step arithmetic */
#define SUB_BLOCKS 4		/* 4 x 100 ms = the 400 ms momentary window */
#define FIR_LEN 12		/* taps per interpolator phase */
/* Aim this far under the ceiling, for float rounding in the gain path. */
#define LIM_MARGIN_DB 0.01
/* The limiter's moving average runs on integers (1e-5 dB units), so its running sum can't drift. */
#define Q_PER_DB 100000.0

/* BS.1770-5 Annex 2: the 48-tap, 4-phase interpolator as the standard lists it (row k, phase p). */
static const float tp_fir[FIR_LEN][4] = {
	{ 0.0017089843750f, -0.0291748046875f, -0.0189208984375f, -0.0083007812500f },
	{ 0.0109863281250f, 0.0292968750000f, 0.0330810546875f, 0.0148925781250f },
	{ -0.0196533203125f, -0.0517578125000f, -0.0582275390625f, -0.0266113281250f },
	{ 0.0332031250000f, 0.0891113281250f, 0.1015625000000f, 0.0476074218750f },
	{ -0.0594482421875f, -0.1665039062500f, -0.2003173828125f, -0.1022949218750f },
	{ 0.1373291015625f, 0.4650878906250f, 0.7797851562500f, 0.9721679687500f },
	{ 0.9721679687500f, 0.7797851562500f, 0.4650878906250f, 0.1373291015625f },
	{ -0.1022949218750f, -0.2003173828125f, -0.1665039062500f, -0.0594482421875f },
	{ 0.0476074218750f, 0.1015625000000f, 0.0891113281250f, 0.0332031250000f },
	{ -0.0266113281250f, -0.0582275390625f, -0.0517578125000f, -0.0196533203125f },
	{ 0.0148925781250f, 0.0330810546875f, 0.0292968750000f, 0.0109863281250f },
	{ -0.0083007812500f, -0.0189208984375f, -0.0291748046875f, 0.0017089843750f },
};

struct biquad {
	double b0, b1, b2, a1, a2;
	double s1[2], s2[2];	/* transposed direct form II state, per channel */
};

struct loud {
	LADSPA_Data *port[N_PORTS];
	double rate;

	/* leveller */
	struct biquad kw[2];
	unsigned sub_len, sub_pos, sub_idx, sub_seen;
	double sub_acc, sub_sum[SUB_BLOCKS];
	double lev_db, lev_target_db, attack_coef, release_coef, release_s;

	/* limiter */
	unsigned d, hold_len, avg_len;
	float *delay[2];	/* d samples per channel */
	unsigned delay_pos;
	float fir_hist[2][2 * FIR_LEN];	/* a doubled ring: FIR_LEN contiguous samples */
	unsigned fir_pos;
	uint64_t t;		/* samples since activate(): the hold's clock */
	uint64_t *hold_t;	/* the minimum hold: a monotonic deque of (time, value) */
	int64_t *hold_v;
	unsigned hold_head, hold_n;
	int64_t *avg_ring, avg_sum;
	unsigned avg_pos;
	double lim_db, lim_release_coef;
};

/*
 * One step of a one-pole smoother from y towards x.  Within 1e-9 dB it lands on x, so a gain
 * settling at 0 dB never decays through the denormals.
 */
static double smooth(double y, double x, double coef)
{
	double d = y - x;

	return fabs(d) < 1e-9 ? x : x + coef * d;
}

/* The look-ahead in samples at rate: 6 ms, and at least LOOKAHEAD_MIN (see the header). */
static unsigned lookahead_samples(double rate)
{
#ifdef SOLNIX_LOUDNESS_TEST_LOOKAHEAD_5MS
	return (unsigned)lround(0.005 * rate);
#else
	unsigned d = (unsigned)lround(LOOKAHEAD_S * rate);

	return d < LOOKAHEAD_MIN ? LOOKAHEAD_MIN : d;
#endif
}

/* The one-pole coefficient for a 10%-to-90% rise time of seconds at rate. */
static double rise_coef(double seconds, double rate)
{
	return exp(-log(9.0) / (seconds * rate));
}

/*
 * Re-derive a BS.1770-5 pre-filter stage for the rate fs.  The table's 48 kHz biquad b[], a[]
 * is decomposed into the analogue prototype it came from: tan(pi f0 / 48000), Q, and the gains
 * at DC, at f0 and at Nyquist.  The bilinear transform, prewarped at f0, maps that prototype back
 * at fs.  At 48 kHz this returns the table.
 */
static void kw_design(struct biquad *f, const double b[3], const double a[3], double fs)
{
	double k48 = sqrt((1 + a[1] + a[2]) / (1 - a[1] + a[2]));
	double q = k48 / (2 * (1 - a[2]) / (1 - a[1] + a[2]));
	double v_dc = (b[0] + b[1] + b[2]) / (1 + a[1] + a[2]);
	double v_ny = (b[0] - b[1] + b[2]) / (1 - a[1] + a[2]);
	double v_band = (b[0] - b[2]) / (1 - a[2]);
	double k = tan(atan(k48) * 48000.0 / fs);
	double a0 = 1 + k / q + k * k;

	f->b0 = (v_ny + v_band * k / q + v_dc * k * k) / a0;
	f->b1 = 2 * (v_dc * k * k - v_ny) / a0;
	f->b2 = (v_ny - v_band * k / q + v_dc * k * k) / a0;
	f->a1 = 2 * (k * k - 1) / a0;
	f->a2 = (1 - k / q + k * k) / a0;
}

static double biquad_run(struct biquad *f, int ch, double x)
{
	double y = f->b0 * x + f->s1[ch];

	f->s1[ch] = f->b1 * x - f->a1 * y + f->s2[ch];
	f->s2[ch] = f->b2 * x - f->a2 * y;
	return y;
}

/* Clear filter state that went non-finite (a NaN in the input) or decayed into denormals. */
static void biquad_tidy(struct biquad *f)
{
	for (int ch = 0; ch < 2; ch++) {
		if (!isfinite(f->s1[ch]) || !isfinite(f->s2[ch]) ||
		    (fabs(f->s1[ch]) < 1e-30 && fabs(f->s2[ch]) < 1e-30))
			f->s1[ch] = f->s2[ch] = 0.0;
	}
}

static void loud_cleanup(LADSPA_Handle h)
{
	struct loud *s = h;

	free(s->delay[0]);
	free(s->delay[1]);
	free(s->hold_t);
	free(s->hold_v);
	free(s->avg_ring);
	free(s);
}

static LADSPA_Handle loud_instantiate(const LADSPA_Descriptor *desc, unsigned long rate)
{
	static const double s1b[3] = { 1.53512485958697, -2.69169618940638, 1.19839281085285 };
	static const double s1a[3] = { 1.0, -1.69065929318241, 0.73248077421585 };
	static const double s2b[3] = { 1.0, -2.0, 1.0 };
	static const double s2a[3] = { 1.0, -1.99004745483398, 0.99007225036621 };
	struct loud *s;

	(void)desc;
	/* Stage 1's shelf sits at 1.68 kHz, well under Nyquist only from 8 kHz up. */
	if (rate < 8000)
		return NULL;
	s = calloc(1, sizeof(*s));
	if (s == NULL)
		return NULL;
	s->rate = (double)rate;
	kw_design(&s->kw[0], s1b, s1a, s->rate);
	kw_design(&s->kw[1], s2b, s2a, s->rate);
	s->sub_len = (unsigned)lround(0.1 * s->rate);
	s->attack_coef = rise_coef(ATTACK_S, s->rate);
	s->lim_release_coef = rise_coef(LIM_RELEASE_S, s->rate);
	s->d = lookahead_samples(s->rate);
	s->hold_len = s->d + 2;
	s->avg_len = s->d - 12;
	s->delay[0] = calloc(s->d, sizeof(float));
	s->delay[1] = calloc(s->d, sizeof(float));
	s->hold_t = calloc(s->hold_len, sizeof(uint64_t));
	s->hold_v = calloc(s->hold_len, sizeof(int64_t));
	s->avg_ring = calloc(s->avg_len, sizeof(int64_t));
	if (!s->delay[0] || !s->delay[1] || !s->hold_t || !s->hold_v || !s->avg_ring) {
		loud_cleanup(s);
		return NULL;
	}
	return s;
}

static void loud_connect(LADSPA_Handle h, unsigned long port, LADSPA_Data *data)
{
	struct loud *s = h;

	if (port < N_PORTS)
		s->port[port] = data;
}

static void loud_activate(LADSPA_Handle h)
{
	struct loud *s = h;

	for (int i = 0; i < 2; i++) {
		memset(s->kw[i].s1, 0, sizeof(s->kw[i].s1));
		memset(s->kw[i].s2, 0, sizeof(s->kw[i].s2));
		memset(s->delay[i], 0, s->d * sizeof(float));
	}
	s->sub_pos = s->sub_idx = s->sub_seen = 0;
	s->sub_acc = 0.0;
	memset(s->sub_sum, 0, sizeof(s->sub_sum));
	s->lev_db = s->lev_target_db = 0.0;
	s->release_s = 0.0;
	s->delay_pos = s->fir_pos = 0;
	memset(s->fir_hist, 0, sizeof(s->fir_hist));
	s->t = 0;
	s->hold_head = s->hold_n = 0;
	memset(s->avg_ring, 0, s->avg_len * sizeof(int64_t));
	s->avg_sum = 0;
	s->avg_pos = 0;
	s->lim_db = 0.0;
	if (s->port[P_LATENCY] != NULL)
		*s->port[P_LATENCY] = (LADSPA_Data)s->d;
}

/* A control's value clamped to [lo, hi]; def when the host left the port unconnected. */
static float ctl(const struct loud *s, int port, float lo, float hi, float def)
{
	float v = s->port[port] != NULL ? *s->port[port] : def;

	if (!(v >= lo))		/* also catches NaN */
		return v > hi ? hi : lo;
	return v > hi ? hi : v;
}

/*
 * The momentary loudness of the last 400 ms (BS.1770-5 equation (2), both channels weighted 1),
 * in LUFS; -HUGE_VAL for digital silence.
 */
static double momentary_lufs(const struct loud *s)
{
	double z = 0.0;

	for (int i = 0; i < SUB_BLOCKS; i++)
		z += s->sub_sum[i];
	z /= (double)(SUB_BLOCKS * s->sub_len);
	return z > 0.0 ? -0.691 + 10.0 * log10(z) : -HUGE_VAL;
}

/*
 * One leveller sample: weight and accumulate the input's power, close a 100 ms sub-block when it
 * is full (which sets a new target unless the reading is under the gate), and move the gain one
 * step towards the target.  Returns the gain in dB for this sample.
 */
static double level_step(struct loud *s, float xl, float xr, double target, double max_boost)
{
	double wl = biquad_run(&s->kw[1], 0, biquad_run(&s->kw[0], 0, xl));
	double wr = biquad_run(&s->kw[1], 1, biquad_run(&s->kw[0], 1, xr));

	s->sub_acc += wl * wl + wr * wr;
	if (++s->sub_pos == s->sub_len) {
		double lufs;

		s->sub_sum[s->sub_idx] = s->sub_acc;
		s->sub_idx = (s->sub_idx + 1) % SUB_BLOCKS;
		s->sub_acc = 0.0;
		s->sub_pos = 0;
		if (s->sub_seen < SUB_BLOCKS)
			s->sub_seen++;
		lufs = momentary_lufs(s);
#ifndef SOLNIX_LOUDNESS_TEST_NO_GATE
		/* Hold until a full window is in, and while under the gate. */
		if (s->sub_seen < SUB_BLOCKS || !(lufs >= GATE_LUFS))
			s->lev_target_db = s->lev_db;
		else
#endif
		{
			double g = target - lufs;

			s->lev_target_db = fmin(fmax(g, MIN_GAIN_DB), max_boost);
		}
	}
	if (s->lev_target_db < s->lev_db)
		s->lev_db = smooth(s->lev_db, s->lev_target_db, s->attack_coef);
	else
		s->lev_db = smooth(s->lev_db, s->lev_target_db, s->release_coef);
	return s->lev_db;
}

/*
 * The true peak of the sample just written, over both channels: the four interpolator phases
 * between y[n - 6] and y[n - 5], and the sample y[n - 6] itself.
 */
static float true_peak(const struct loud *s)
{
	float peak = 0.0f;

	for (int ch = 0; ch < 2; ch++) {
		/* h[0] is the newest sample, h[k] the sample k ago */
		const float *h = &s->fir_hist[ch][s->fir_pos];
		float a = fabsf(h[6]);

		if (a > peak)
			peak = a;
		for (int p = 0; p < 4; p++) {
			float v = 0.0f;

			for (int k = 0; k < FIR_LEN; k++)
				v += tp_fir[k][p] * h[k];
			if (fabsf(v) > peak)
				peak = fabsf(v);
		}
	}
	return peak;
}

/*
 * One limiter sample: push the new levelled samples into the interpolator history, turn their
 * true peak into the gain (in Q_PER_DB units) that holds it at limit_lin, run that through the
 * minimum hold and the moving average, and move the output gain (down at once, up by the 50 ms
 * release).  Returns the gain in dB for the sample now leaving the delay line.
 */
static double limit_step(struct loud *s, float yl, float yr, float limit_lin)
{
	float peak;
	int64_t need = 0, held;
	double avg_db;
	unsigned tail;

	s->fir_pos = (s->fir_pos + 2 * FIR_LEN - 1) % FIR_LEN;
	s->fir_hist[0][s->fir_pos] = s->fir_hist[0][s->fir_pos + FIR_LEN] = yl;
	s->fir_hist[1][s->fir_pos] = s->fir_hist[1][s->fir_pos + FIR_LEN] = yr;
	peak = true_peak(s);
	if (peak > limit_lin) {
		double db = 20.0 * log10(limit_lin / peak);

		need = (int64_t)floor((db < -100.0 ? -100.0 : db) * Q_PER_DB);
	}

	/*
	 * The minimum over the last hold_len samples.  Drop the expired entry from the front, then
	 * every value not below the new one from the back, so the deque never outgrows hold_len.
	 */
	if (s->hold_n > 0 && s->hold_t[s->hold_head] + s->hold_len <= s->t) {
		s->hold_head = (s->hold_head + 1) % s->hold_len;
		s->hold_n--;
	}
	while (s->hold_n > 0) {
		tail = (s->hold_head + s->hold_n - 1) % s->hold_len;
		if (s->hold_v[tail] < need)
			break;
		s->hold_n--;
	}
	tail = (s->hold_head + s->hold_n) % s->hold_len;
	s->hold_t[tail] = s->t;
	s->hold_v[tail] = need;
	s->hold_n++;
	held = s->hold_v[s->hold_head];
	s->t++;

	s->avg_sum += held - s->avg_ring[s->avg_pos];
	s->avg_ring[s->avg_pos] = held;
	s->avg_pos = (s->avg_pos + 1) % s->avg_len;
	avg_db = (double)s->avg_sum / ((double)s->avg_len * Q_PER_DB);

#ifdef SOLNIX_LOUDNESS_TEST_NO_LIMITER
	(void)avg_db;
#else
	if (avg_db < s->lim_db)
		s->lim_db = avg_db;
	else
		s->lim_db = smooth(s->lim_db, avg_db, s->lim_release_coef);
#endif
	return s->lim_db;
}

static void loud_run(LADSPA_Handle h, unsigned long n)
{
	struct loud *s = h;
	const float *il = s->port[P_IN_L], *ir = s->port[P_IN_R];
	float *ol = s->port[P_OUT_L], *or = s->port[P_OUT_R];
	double target = ctl(s, P_TARGET, -32.0f, 0.0f, -16.0f);
	double max_boost = ctl(s, P_MAX_BOOST, 0.0f, 24.0f, 12.0f);
	double release = ctl(s, P_RELEASE, 0.5f, 7.5f, 4.0f);
	double ceiling = ctl(s, P_CEILING, -4.0f, 0.0f, -1.0f);
	int enable = ctl(s, P_ENABLE, 0.0f, 1.0f, 1.0f) >= 0.5f;
	float limit_lin = (float)pow(10.0, (ceiling - LIM_MARGIN_DB) / 20.0);

	if (release != s->release_s) {
		s->release_s = release;
		s->release_coef = rise_coef(release, s->rate);
	}
	for (unsigned long i = 0; i < n; i++) {
		float xl = il[i], xr = ir[i], yl = xl, yr = xr, g = 1.0f;
		double lev = level_step(s, xl, xr, target, max_boost);

		if (enable) {
			float lg = (float)pow(10.0, lev / 20.0);

			yl = xl * lg;
			yr = xr * lg;
		}
		double lim = limit_step(s, yl, yr, limit_lin);

		if (enable)
			g = (float)pow(10.0, lim / 20.0);
		ol[i] = s->delay[0][s->delay_pos] * g;
		or[i] = s->delay[1][s->delay_pos] * g;
		s->delay[0][s->delay_pos] = yl;
		s->delay[1][s->delay_pos] = yr;
		s->delay_pos = (s->delay_pos + 1) % s->d;
	}
	biquad_tidy(&s->kw[0]);
	biquad_tidy(&s->kw[1]);
	if (!isfinite(s->sub_acc))
		s->sub_acc = 0.0;
	if (s->port[P_LATENCY] != NULL)
		*s->port[P_LATENCY] = (LADSPA_Data)s->d;
}

static const LADSPA_PortDescriptor port_desc[N_PORTS] = {
	LADSPA_PORT_INPUT | LADSPA_PORT_AUDIO, LADSPA_PORT_INPUT | LADSPA_PORT_AUDIO,
	LADSPA_PORT_OUTPUT | LADSPA_PORT_AUDIO, LADSPA_PORT_OUTPUT | LADSPA_PORT_AUDIO,
	LADSPA_PORT_INPUT | LADSPA_PORT_CONTROL, LADSPA_PORT_INPUT | LADSPA_PORT_CONTROL,
	LADSPA_PORT_INPUT | LADSPA_PORT_CONTROL, LADSPA_PORT_INPUT | LADSPA_PORT_CONTROL,
	LADSPA_PORT_INPUT | LADSPA_PORT_CONTROL, LADSPA_PORT_OUTPUT | LADSPA_PORT_CONTROL,
};

/* filter-chain reads the output control named "latency" as the node's latency in samples. */
static const char *const port_names[N_PORTS] = {
	"In L", "In R", "Out L", "Out R",
	"target", "maxBoost", "release", "ceiling", "enable", "latency",
};

/*
 * The defaults sit where LADSPA's hints put them: target -16 (the middle of [-32, 0]), maxBoost
 * 12 (the middle of [0, 24]), release 4 (the middle of [0.5, 7.5]), ceiling -1 (the "high"
 * quarter of [-4, 0]).
 */
#define BOUNDED (LADSPA_HINT_BOUNDED_BELOW | LADSPA_HINT_BOUNDED_ABOVE)
static const LADSPA_PortRangeHint port_hints[N_PORTS] = {
	{ 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 },
	{ BOUNDED | LADSPA_HINT_DEFAULT_MIDDLE, -32.0f, 0.0f },
	{ BOUNDED | LADSPA_HINT_DEFAULT_MIDDLE, 0.0f, 24.0f },
	{ BOUNDED | LADSPA_HINT_DEFAULT_MIDDLE, 0.5f, 7.5f },
	{ BOUNDED | LADSPA_HINT_DEFAULT_HIGH, -4.0f, 0.0f },
	{ LADSPA_HINT_TOGGLED | LADSPA_HINT_DEFAULT_1, 0.0f, 0.0f },
	{ 0, 0, 0 },
};

static const LADSPA_Descriptor descriptor = {
	/* "SLN": LADSPA has no working ID registry, and filter-chain loads plugins by label. */
	.UniqueID = 0x534c4e,
	.Label = "solnix_loudness",
	.Properties = LADSPA_PROPERTY_HARD_RT_CAPABLE,
	.Name = "solnix loudness leveller and true-peak limiter",
	.Maker = "solnix",
	.Copyright = "MIT",
	.PortCount = N_PORTS,
	.PortDescriptors = port_desc,
	.PortNames = port_names,
	.PortRangeHints = port_hints,
	.instantiate = loud_instantiate,
	.connect_port = loud_connect,
	.activate = loud_activate,
	.run = loud_run,
	.cleanup = loud_cleanup,
};

const LADSPA_Descriptor *ladspa_descriptor(unsigned long index)
{
	return index == 0 ? &descriptor : NULL;
}
