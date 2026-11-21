/*
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 solnix contributors
 *
 * Userland stand-in for uvm_linux.h and the illumos compatibility headers,
 * enough to compile uvm_common.h and uvm_common_mit.c on a host.  The clock,
 * schedule() and the interrupt-context checks are under the test's control.
 * module_param() makes the same type checks as lkpi/kpi/uvm_kpi_file.h,
 * against the real lkpi/uvm_kpi_params.h, and defines nv_uvm_param_<name>
 * the same way, so the test can find each parameter as uvm_illumos_params.c
 * does.
 */
#ifndef _TEST_UVM_LINUX_H_
#define _TEST_UVM_LINUX_H_

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define unlikely(x)             __builtin_expect(!!(x), 0)
#define likely(x)               __builtin_expect(!!(x), 1)
#define ARRAY_SIZE(a)           (sizeof (a) / sizeof ((a)[0]))
#define BUILD_BUG_ON(cond)      _Static_assert(!(cond), "BUILD_BUG_ON(" #cond ")")
#define __same_type(a, b)       __builtin_types_compatible_p(typeof(a), typeof(b))

#ifndef ENOTSUPP
#define ENOTSUPP                ENOTSUP
#endif

#define KERN_ERR                ""
#define KERN_DEBUG              ""
#define KERN_INFO               ""
#define NVIDIA_UVM_PRETTY_PRINTING_PREFIX "nvidia-uvm: "

#define printk                  printf
#define printk_ratelimited      printf
#define panic(...)              abort()
#define dump_stack()            ((void)0)
#define __FUNCTION__            __func__

static inline __attribute__((format(printf, 1, 2)))
int no_printk(const char *fmt, ...)
{
    return 0;
}

static inline const char *kbasename(const char *path)
{
    const char *tail = strrchr(path, '/');

    return (tail != NULL) ? tail + 1 : path;
}

#define is_power_of_2(n)        ((n) != 0 && (((n) & ((n) - 1)) == 0))
#define ilog2(n)                (63 - __builtin_clzll(n))
#define fls64(x)                ((x) == 0 ? 0 : 64 - __builtin_clzll(x))
#define TASK_SIZE               (1ULL << 47)

struct kmem_cache;
static inline void kmem_cache_destroy(struct kmem_cache *c) { (void)c; }
struct file_operations;
struct file;
struct vm_area_struct;
struct module;
struct cdev { struct module *owner; const struct file_operations *ops; };
#define THIS_MODULE             ((struct module *)NULL)
static inline void cdev_init(struct cdev *c, const struct file_operations *f)
{
    c->ops = f;
}

/* The current task, as the compatibility layer fills it in. */
struct task_struct {
    int pid;                    /* thread id */
    int tgid;                   /* process id */
};
extern struct task_struct test_current_task;
#define current                 (&test_current_task)
static inline int task_pid_vnr(struct task_struct *t) { return t->pid; }
static inline int task_tgid_vnr(struct task_struct *t) { return t->tgid; }

/* Context and scheduling, controlled by the test. */
extern NvU64 test_clock_ns;
extern int test_in_interrupt;
extern unsigned test_schedule_calls;
extern unsigned test_cpu_relax_calls;
#define in_interrupt()          (test_in_interrupt != 0)
#define in_atomic()             0
#define irqs_disabled()         0
#define schedule()              ((void)test_schedule_calls++)
#define cpu_relax()             ((void)test_cpu_relax_calls++)
static inline NvU64 NV_GETTIME(void) { return test_clock_ns; }

/* Used only inside macros the test does not expand. */
const char *nvstatusToString(NV_STATUS status);
#define uvm_global_set_fatal_error(e) ((void)(e))

#include "uvm_kpi_params.h"

#define S_IRUGO                 0444
#define LINUX_PARAM_TYPEOF(name, type, lo, hi)                              \
    LINUX_PARAM_TYPEOF_##name = LINUX_PARAM_TYPE_##type,
enum { UVM_PARAMS(LINUX_PARAM_TYPEOF) };

#define LINUX_PARAM_FITS_int(v)     (sizeof (v) == sizeof (int))
#define LINUX_PARAM_FITS_uint(v)    (sizeof (v) == sizeof (unsigned int))
#define LINUX_PARAM_FITS_ulong(v)   (sizeof (v) == sizeof (unsigned long))
#define LINUX_PARAM_FITS_bool(v)    __same_type(v, bool)
#define LINUX_PARAM_FITS_charp(v)   __same_type(v, char *)

#define module_param(name, type, perm)                                      \
    _Static_assert((int)LINUX_PARAM_TYPEOF_##name == LINUX_PARAM_TYPE_##type, \
        "module_param " #name " is not in uvm_kpi_params.h as " #type);    \
    _Static_assert(LINUX_PARAM_FITS_##type(name),                           \
        "module_param " #name " does not have type " #type);               \
    const struct linux_param_var nv_uvm_param_##name = { (void *)&(name) }
#define MODULE_PARM_DESC(name, desc)

#endif
