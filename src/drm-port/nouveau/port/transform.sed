# SPDX-License-Identifier: MIT
# transform.sed -- the mechanical part of porting Linux nouveau onto OpenBSD's drm layer.
#
# OpenBSD's linux compat maps Linux's struct mutex onto its sleeping rwlock and
# Linux's spinlock_t onto its spinning struct mutex (include/linux/mutex.h,
# spinlock_types.h), so a Linux driver cannot keep the Linux names: OpenBSD edits
# each driver it ports (i915: mutex_init -> rw_init, spin_lock_init -> mtx_init,
# msleep -> drm_msleep, struct mutex -> struct rwlock).  This script makes the
# same edits to a copy of linux/ at build time, so linux/ stays verbatim upstream.
#
# The init calls are renamed, not rewritten: nouveau_prelude.h supplies the
# bodies.  A plain mutex_init macro is impossible because obsd_kern.h's mtx_init
# expands to illumos' four-argument mutex_init().
s/\<struct mutex\>/struct rwlock/g
s/\<mutex_init(/nouveau_mutex_init(/g
s/\<spin_lock_init(/nouveau_spin_lock_init(/g
s/\<rwlock_init(/nouveau_spin_lock_init(/g
s/\<msleep(/drm_msleep(/g
# sys/queue.h owns LIST_HEAD(name, type); OpenBSD's linux compat spells the Linux one DRM_LIST_HEAD.
s/\<LIST_HEAD(\([A-Za-z0-9_]*\));/DRM_LIST_HEAD(\1);/g
# OpenBSD's struct i2c_algo_bit_data wraps its own bit-bang controller; nouveau fills in Linux's
# fields.  nouveau gets its own type (nouveau_prelude.h) and always takes its internal bit-bang path.
s/\<i2c_algo_bit_data\>/nouveau_i2c_algo_bit_data/g
s/\<i2c_bit_add_bus(/nouveau_i2c_bit_add_bus(/g
