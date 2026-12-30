/* SPDX-License-Identifier: MIT */
/*
 * <linux/mmu_notifier.h> for nouveau: struct mmu_notifier (embedded in
 * struct nouveau_svmm) and mmu_notifier_synchronize().  SVM is not built
 * (no CONFIG_DRM_NOUVEAU_SVM), so no notifier is ever registered and there
 * is nothing for synchronize to wait for.
 */
#ifndef _NVK2_LINUX_MMU_NOTIFIER_H
#define _NVK2_LINUX_MMU_NOTIFIER_H
#include_next <linux/mmu_notifier.h>

struct mmu_notifier {
	const void	*ops;
	void		*mm;
};
#define mmu_notifier_synchronize()	do { } while (0)
#endif
