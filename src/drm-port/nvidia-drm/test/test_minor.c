/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * test_minor.c -- userland self-check of nvidia_drm_minor.h (D2.2a): the
 * minors nvidia-drm gives its nodes must resolve to their own /dev/dri
 * names under both userland mappers. Exit 0 = every expectation held.
 * nvidia-drm-driver.nix runs it, and the -DNVD_MINOR_SABOTAGE build (the
 * old instance field, g without the base) must fail.
 *
 * The two mappers, transcribed:
 *   libdrm  drm_minor()   patches/libdrm-2.4.120-illumos-device.patch:13-20
 *   drm-rs  illumos_node_dev()  pkgs/illumos/graphics/cosmic-comp-vendor-fixup.sh:111
 * Both take the instance field as the N of cardN / renderD(128+N), then
 * stat that name and require its st_rdev to be this device (clone 0).
 * The /dev/dri namespace is lixi's: i915 card0/renderD128 on one major,
 * nvidia-drm card1/renderD129 (drm-card-base 1, GPU 0) on another.
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include "../../i915/i915_drmioc.h"
#include "../nvidia_drm_minor.h"

#define	MAJ_I915	300u
#define	MAJ_NVDRM	301u
#define	NO_NODE		0xffffu

static int fails;

#define	EXPECT(c, what) do {						\
	int ok_ = (c);							\
	printf("%s %s\n", ok_ ? "PASS" : "FAIL", what);			\
	fails += !ok_;							\
} while (0)

/* One /dev/dri entry: its name and the (major, clone-0 minor) it links to. */
struct node { const char *name; uint32_t maj, min; };
static struct node dri[4];

static const struct node *
dri_stat(const char *name)
{
	for (unsigned i = 0; i < sizeof (dri) / sizeof (dri[0]); i++)
		if (dri[i].name != NULL && strcmp(dri[i].name, name) == 0)
			return (&dri[i]);
	return (NULL);
}

/* libdrm drm_minor(): the Linux drm minor the name uses, or 0xffff. */
static uint32_t
libdrm_minor(uint32_t m)
{
	uint32_t kind = m & 0xff, inst = (m >> 8) & 0xff;

	if (kind == 0)
		return (inst);
	return (kind == 128 ? 128 + inst : NO_NODE);
}

/* libdrm drmNodeIsDRM(): the name of this minor exists with this major+minor. */
static int
libdrm_is_drm(uint32_t maj, uint32_t m)
{
	char path[32];
	uint32_t dm = libdrm_minor(m);
	const struct node *n;

	(void) snprintf(path, sizeof (path), dm < 128 ? "card%u" : "renderD%u",
	    dm);
	n = dri_stat(path);
	return (n != NULL && n->maj == maj && libdrm_minor(n->min) == dm);
}

/* drm-rs illumos_node_dev(): the node it names, or NULL if that is not us. */
static const struct node *
drmrs_node(uint32_t maj, uint32_t m)
{
	char path[32];
	const struct node *n;
	uint32_t id;

	m &= 0xffff;
	if ((m & 0xff) != 0 && (m & 0xff) != 128)
		return (NULL);
	id = ((m >> 8) & 0xff) + (m & 0xff);
	(void) snprintf(path, sizeof (path), (m & 0xff) == 128 ?
	    "renderD%u" : "card%u", id);
	n = dri_stat(path);
	return (n != NULL && n->maj == maj && n->min == m ? n : NULL);
}

/* Both mappers, the clone-0 minor and an open's clone minor, name `want`. */
static void
check(const char *want, uint32_t maj, uint32_t m)
{
	char what[96];
	const struct node *n0 = drmrs_node(maj, m);
	const struct node *n7 = drmrs_node(maj, m | (7u << 16));

	(void) snprintf(what, sizeof (what), "%s: drm-rs resolves it", want);
	EXPECT(n0 != NULL && strcmp(n0->name, want) == 0 && n7 == n0, what);
	(void) snprintf(what, sizeof (what), "%s: libdrm drmNodeIsDRM", want);
	EXPECT(libdrm_is_drm(maj, m) && libdrm_is_drm(maj, m | (7u << 16)),
	    what);
}

int
main(void)
{
	int base = 1;

	dri[0] = (struct node){ "card0", MAJ_I915,
	    I915_IL_MINOR(0, I915_IL_CARD, 0) };
	dri[1] = (struct node){ "renderD128", MAJ_I915,
	    I915_IL_MINOR(0, I915_IL_RENDER, 0) };
	dri[2] = (struct node){ "card1", MAJ_NVDRM,
	    nvd_minor(base, 0, I915_IL_CARD) };
	dri[3] = (struct node){ "renderD129", MAJ_NVDRM,
	    nvd_minor(base, 0, I915_IL_RENDER) };

	/* i915, the control: its minors were always right. */
	check("card0", MAJ_I915, dri[0].min);
	check("renderD128", MAJ_I915, dri[1].min);
	/* nvidia-drm: GPU 0 is card1/renderD129. */
	check("card1", MAJ_NVDRM, dri[2].min);
	check("renderD129", MAJ_NVDRM, dri[3].min);
	EXPECT(dri[2].min == 0x100 && dri[3].min == 0x180,
	    "nvidia-drm minors: card1 0x100, renderD129 0x180");

	/* The shell's lookup: every node and clone maps back to GPU 0. */
	EXPECT(nvd_minor_gpu(dri[2].min, base) == 0 &&
	    nvd_minor_gpu(dri[3].min | (5u << 16), base) == 0,
	    "nvd_minor_gpu: card1, a renderD129 clone -> GPU 0");
	EXPECT(nvd_minor_gpu(0xffu, base) == -1,
	    "nvd_minor_gpu: the ctl minor (inst 0) is no GPU");
	EXPECT(nvd_minor(base, 1, I915_IL_CARD) == 0x200 &&
	    nvd_minor_gpu(0x280, base) == 1,
	    "a second GPU: card2 0x200, renderD130 -> GPU 1");

	printf("%s: %d failure(s)\n", fails ? "FAIL" : "PASS", fails);
	return (fails != 0);
}
