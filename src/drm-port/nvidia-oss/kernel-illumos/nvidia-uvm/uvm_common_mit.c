/*
 * SPDX-License-Identifier: MIT
 *
 * Copyright (c) 2026 solnix contributors
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense,
 * and/or sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 * DEALINGS IN THE SOFTWARE.
 */

/*
 * The out-of-line parts of kernel-open/nvidia-uvm/uvm_common.h: the module
 * parameters that the header declares, the errno and NV_STATUS conversions,
 * the spin-loop helper, the UUID formatter, the stale process and thread
 * ids, and the assert hooks.  This is a clean-room implementation written
 * from the header and its callers only; nvidia-uvm/CLEAN-ROOM.md records
 * the inputs and every choice made here.
 *
 * It builds like the kernel-open sources (the Linux compatibility headers,
 * with uvm_illumos_kpi.h included first), because module_param() comes from
 * those headers and is how uvm_illumos_params.c finds each tunable.
 */

#include "uvm_common.h"

/*
 * Module parameters.  Each one is also listed, with its type, in
 * lkpi/uvm_kpi_params.h, which lets nvidia_uvm.conf set it.
 */

/*
 * UVM_ERR_PRINT() and UVM_DBG_PRINT() print only while this is non-zero.
 * Debug builds print by default; release builds stay quiet unless asked,
 * since the always-on messages use UVM_ERR_PRINT_ALWAYS() and
 * UVM_INFO_PRINT() instead.
 */
static int uvm_debug_prints = UVM_IS_DEBUG();
module_param(uvm_debug_prints, int, S_IRUGO);
MODULE_PARM_DESC(uvm_debug_prints, "Enable UVM error and debug prints.");

/*
 * The builtin test ioctls and test flags.  Off by default: they expose
 * kernel state, and the illumos glue requires sys_config while they are on.
 */
int uvm_enable_builtin_tests = 0;
module_param(uvm_enable_builtin_tests, int, S_IRUGO);
MODULE_PARM_DESC(uvm_enable_builtin_tests,
    "Enable the UVM built-in tests. (This is a security risk.)");

/*
 * UVM_ASSERT_RELEASE() checks run in every build and are skipped at run
 * time only when this is 0, so they default to on.  Dumping the stack and
 * turning a failed check into a global fatal error are the cautious extras,
 * and default to off.
 */
int uvm_release_asserts = 1;
module_param(uvm_release_asserts, int, S_IRUGO);
MODULE_PARM_DESC(uvm_release_asserts, "Enable UVM release asserts.");

int uvm_release_asserts_dump_stack = 0;
module_param(uvm_release_asserts_dump_stack, int, S_IRUGO);
MODULE_PARM_DESC(uvm_release_asserts_dump_stack,
    "Dump the stack when a UVM release assert fails.");

int uvm_release_asserts_set_global_error = 0;
module_param(uvm_release_asserts_set_global_error, int, S_IRUGO);
MODULE_PARM_DESC(uvm_release_asserts_set_global_error,
    "Set the UVM global fatal error when a UVM release assert fails.");

/* Set only by tests, around code that trips a release assert on purpose. */
bool uvm_release_asserts_set_global_error_for_tests = false;

bool uvm_debug_prints_enabled(void)
{
    return uvm_debug_prints != 0;
}

/*
 * Breakpoint hooks.  The assert and test-check macros call these after
 * printing, so that a debugger can stop on any failure.  They do nothing.
 */
void on_uvm_test_fail(void)
{
}

void on_uvm_assert(void)
{
}

/*
 * The errno and NV_STATUS pairs, scanned in order by both conversions, so
 * the first entry for an errno or a status is the one each direction uses.
 * The canonical pairs come first and convert both ways; the entries after
 * them are aliases that only convert one way.
 */
typedef struct {
    int errno_code;
    NV_STATUS status;
} uvm_errno_status_t;

static const uvm_errno_status_t uvm_errno_status_map[] = {
    { ENOMEM,       NV_ERR_NO_MEMORY },
    { EINVAL,       NV_ERR_INVALID_ARGUMENT },
    { EFAULT,       NV_ERR_INVALID_ADDRESS },
    { EPERM,        NV_ERR_INSUFFICIENT_PERMISSIONS },
    { EACCES,       NV_ERR_INVALID_ACCESS_TYPE },
    { EAGAIN,       NV_ERR_BUSY_RETRY },
    { EBUSY,        NV_ERR_IN_USE },
    { EINTR,        NV_ERR_SIGNAL_PENDING },
    { ENOTSUP,      NV_ERR_NOT_SUPPORTED },
    { ENODEV,       NV_ERR_INVALID_DEVICE },
    { ETIMEDOUT,    NV_ERR_TIMEOUT },
    { ENOENT,       NV_ERR_OBJECT_NOT_FOUND },
    { ESRCH,        NV_ERR_PID_NOT_FOUND },
    { ERANGE,       NV_ERR_OUT_OF_RANGE },
    { EIO,          NV_ERR_OPERATING_SYSTEM },

    /* One way only. */
    { EOPNOTSUPP,   NV_ERR_NOT_SUPPORTED },
    { ENXIO,        NV_ERR_INVALID_DEVICE },
    { EINVAL,       NV_ERR_INVALID_PARAMETER },
    { EBUSY,        NV_ERR_UVM_ADDRESS_IN_USE },
};

/*
 * Converts an errno into the NV_STATUS that means the same thing.  Callers
 * pass Linux-style negative values (a failed ret or PTR_ERR()) and plain
 * positive ones alike, so the sign is ignored.  0 is NV_OK, and an errno
 * with no closer match is NV_ERR_OPERATING_SYSTEM, never NV_OK.
 */
NV_STATUS errno_to_nv_status(int errnoCode)
{
    size_t i;

    if (errnoCode == 0)
        return NV_OK;

    /* -INT32_MIN does not exist; it is no errno anyway. */
    if (errnoCode == INT32_MIN)
        return NV_ERR_OPERATING_SYSTEM;

    if (errnoCode < 0)
        errnoCode = -errnoCode;

    for (i = 0; i < ARRAY_SIZE(uvm_errno_status_map); i++) {
        if (uvm_errno_status_map[i].errno_code == errnoCode)
            return uvm_errno_status_map[i].status;
    }

    return NV_ERR_OPERATING_SYSTEM;
}

/*
 * Converts an NV_STATUS into a positive errno, which callers negate for a
 * Linux file operation.  NV_OK is 0.  Every other status, warnings included,
 * is non-zero: a caller converts only a failure, and must not report success
 * for it.  A status with no closer match is EIO, since most of them (the
 * global fatal error in particular) report a device or driver failure.
 */
int nv_status_to_errno(NV_STATUS status)
{
    size_t i;

    if (status == NV_OK)
        return 0;

    for (i = 0; i < ARRAY_SIZE(uvm_errno_status_map); i++) {
        if (uvm_errno_status_map[i].status == status)
            return uvm_errno_status_map[i].errno_code;
    }

    return EIO;
}

/*
 * The spin-loop policy.  A short wait spins, and so does a caller that must
 * not sleep.  Once a loop has run for UVM_SPIN_LOOP_YIELD_NS, each call
 * yields the CPU, so that RM and the other threads the loop waits on get to
 * run.  schedule() on illumos sleeps for a clock tick (10 ms at the default
 * hz), so yielding sooner would stretch every short wait to a tick; after
 * 10 ms of spinning, a yield at most doubles a wait.  Every
 * UVM_SPIN_LOOP_PRINT_NS the caller is told to warn that it is stuck; one
 * caller (root chunk eviction) gives up at the first warning, so the period
 * stays well above any wait that is merely slow.
 */
#define UVM_SPIN_LOOP_YIELD_NS  (10ULL * 1000 * 1000)
#define UVM_SPIN_LOOP_PRINT_NS  (10ULL * 1000 * 1000 * 1000)

NV_STATUS uvm_spin_loop(uvm_spin_loop_t *spin)
{
    NvU64 curr = NV_GETTIME();

    if (curr - spin->start_time_ns < UVM_SPIN_LOOP_YIELD_NS ||
        in_interrupt() || in_atomic() || irqs_disabled())
        cpu_relax();
    else
        schedule();

    if (curr - spin->print_time_ns >= UVM_SPIN_LOOP_PRINT_NS) {
        spin->print_time_ns = curr;
        return NV_ERR_TIMEOUT_RETRY;
    }

    return NV_OK;
}

/*
 * Formats a UUID as 8-4-4-4-12 lowercase hex digits, its bytes in array
 * order, the canonical form that nvgputypes.h names for GPU UUIDs and that
 * nvidia-smi prints after "GPU-".  Writes exactly UVM_UUID_STRING_LENGTH
 * bytes, the terminating NUL included.
 */
void uvm_uuid_string(char *buffer, const NvProcessorUuid *uuid)
{
    static const char hex[] = "0123456789abcdef";
    char *p = buffer;
    int i;

    BUILD_BUG_ON(UVM_UUID_STRING_LENGTH != 2 * NV_UUID_LEN + 4 + 1);

    for (i = 0; i < NV_UUID_LEN; i++) {
        if (i == 4 || i == 6 || i == 8 || i == 10)
            *p++ = '-';
        *p++ = hex[uuid->uuid[i] >> 4];
        *p++ = hex[uuid->uuid[i] & 0xf];
    }
    *p = '\0';
}

/*
 * The ids of the current process and thread, for tool events.  "Stale"
 * because nothing keeps them valid: by the time a tool reads the event the
 * thread may be gone and its id reused.  Linux's tgid is the process id and
 * its pid is the thread id, as the compatibility task keeps them.
 */
unsigned uvm_get_stale_process_id(void)
{
    return (unsigned)task_tgid_vnr(current);
}

unsigned uvm_get_stale_thread_id(void)
{
    return (unsigned)task_pid_vnr(current);
}
