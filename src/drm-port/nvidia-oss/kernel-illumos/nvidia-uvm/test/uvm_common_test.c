/*
 * SPDX-License-Identifier: MIT
 * Copyright (c) 2026 solnix contributors
 *
 * Userland checks of uvm_common_mit.c against what its callers in
 * kernel-open/nvidia-uvm and kernel-illumos/nvidia-uvm rely on.  The
 * file under test is included, so its static parts are visible too.
 */

#include "../uvm_common_mit.c"

#include <regex.h>

struct task_struct test_current_task = { .pid = 4242, .tgid = 17 };
NvU64 test_clock_ns;
int test_in_interrupt;
unsigned test_schedule_calls;
unsigned test_cpu_relax_calls;

const char *nvstatusToString(NV_STATUS status)
{
    (void)status;
    return "?";
}

static int failures;

#define CHECK(cond, ...)                                                    \
    do {                                                                    \
        if (!(cond)) {                                                      \
            failures++;                                                     \
            printf("FAIL %s:%d: %s: ", __FILE__, __LINE__, #cond);          \
            printf(__VA_ARGS__);                                            \
            printf("\n");                                                   \
        }                                                                   \
    } while (0)

#define NS_PER_S    (1000ULL * 1000 * 1000)

/* Every errno a caller passes, with or without the Linux minus sign. */
static void test_errno_to_status(void)
{
    static const int seen[] = {
        ENOMEM, EINVAL, EFAULT, EACCES, EINTR, EBUSY, ENODEV, EDEADLK,
        EAGAIN, EPERM, ENOTSUP, EOPNOTSUPP, ENXIO, EIO, ENOENT,
    };
    size_t i;

    CHECK(errno_to_nv_status(0) == NV_OK, "0 must be NV_OK");

    for (i = 0; i < ARRAY_SIZE(seen); i++) {
        NV_STATUS pos = errno_to_nv_status(seen[i]);
        NV_STATUS neg = errno_to_nv_status(-seen[i]);

        CHECK(pos != NV_OK, "errno %d gave NV_OK", seen[i]);
        CHECK(pos == neg, "errno %d: sign changes the status", seen[i]);
    }

    /*
     * uvm_mem.c and uvm_va_block.c pass only -ENOMEM from vm_insert_page(),
     * and uvm_populate_pageable.h promises NV_ERR_NO_MEMORY for a page that
     * could not be populated.
     */
    CHECK(errno_to_nv_status(-ENOMEM) == NV_ERR_NO_MEMORY, "ENOMEM");
    CHECK(errno_to_nv_status(-EFAULT) == NV_ERR_INVALID_ADDRESS, "EFAULT");
    CHECK(errno_to_nv_status(-EINVAL) == NV_ERR_INVALID_ARGUMENT, "EINVAL");
    CHECK(errno_to_nv_status(-EINTR) == NV_ERR_SIGNAL_PENDING, "EINTR");
    CHECK(errno_to_nv_status(-EOPNOTSUPP) == NV_ERR_NOT_SUPPORTED, "EOPNOTSUPP");

    /* Unknown, and the one int with no negation. */
    CHECK(errno_to_nv_status(-EDEADLK) == NV_ERR_OPERATING_SYSTEM, "EDEADLK");
    CHECK(errno_to_nv_status(4095) == NV_ERR_OPERATING_SYSTEM, "4095");
    CHECK(errno_to_nv_status(INT32_MIN) == NV_ERR_OPERATING_SYSTEM, "INT32_MIN");
}

/*
 * Statuses that reach nv_status_to_errno(): the global fatal error (from
 * uvm_global_set_fatal_error() callers: ECC, invalid state, channel and
 * decryption errors) and uvm_mmap() failures.
 */
static void test_status_to_errno(void)
{
    static const NV_STATUS seen[] = {
        NV_ERR_NO_MEMORY, NV_ERR_INVALID_ADDRESS, NV_ERR_INVALID_ARGUMENT,
        NV_ERR_INVALID_PARAMETER, NV_ERR_NOT_SUPPORTED, NV_ERR_INVALID_DEVICE,
        NV_ERR_OUT_OF_RANGE, NV_ERR_UVM_ADDRESS_IN_USE, NV_ERR_ECC_ERROR,
        NV_ERR_INVALID_STATE, NV_ERR_RC_ERROR, NV_ERR_FATAL_ERROR,
        NV_ERR_GPU_IS_LOST, NV_ERR_TIMEOUT, NV_ERR_GENERIC,
        NV_ERR_INSUFFICIENT_PERMISSIONS, NV_ERR_BUSY_RETRY, NV_ERR_IN_USE,
        NV_ERR_SIGNAL_PENDING, NV_ERR_OPERATING_SYSTEM, NV_ERR_OBJECT_NOT_FOUND,
        NV_ERR_PID_NOT_FOUND, NV_ERR_INVALID_ACCESS_TYPE,
        NV_WARN_MORE_PROCESSING_REQUIRED, NV_WARN_NOTHING_TO_DO,
    };
    size_t i;

    /* uvm_tools_open() and _release() return -nv_status_to_errno(NV_OK). */
    CHECK(nv_status_to_errno(NV_OK) == 0, "NV_OK must be 0");

    /* uvm_illumos.c passes -rc on, and treats only 1..MAX_ERRNO as errno. */
    for (i = 0; i < ARRAY_SIZE(seen); i++) {
        int e = nv_status_to_errno(seen[i]);

        CHECK(e > 0 && e <= 4095, "status 0x%x gave errno %d", seen[i], e);
    }

    CHECK(nv_status_to_errno(NV_ERR_NO_MEMORY) == ENOMEM, "NO_MEMORY");
    CHECK(nv_status_to_errno(NV_ERR_INVALID_ARGUMENT) == EINVAL, "INVALID_ARGUMENT");
    CHECK(nv_status_to_errno(NV_ERR_INVALID_ADDRESS) == EFAULT, "INVALID_ADDRESS");
    CHECK(nv_status_to_errno(NV_ERR_NOT_SUPPORTED) == ENOTSUP, "NOT_SUPPORTED");
    CHECK(nv_status_to_errno(NV_ERR_ECC_ERROR) == EIO, "ECC_ERROR");
}

/* The canonical pairs convert both ways; the aliases only one way. */
static void test_round_trip(void)
{
    size_t i;

    for (i = 0; i < ARRAY_SIZE(uvm_errno_status_map); i++) {
        int e = uvm_errno_status_map[i].errno_code;
        NV_STATUS s = uvm_errno_status_map[i].status;

        CHECK(errno_to_nv_status(nv_status_to_errno(errno_to_nv_status(e))) ==
            errno_to_nv_status(e), "errno %d does not round-trip", e);
        CHECK(nv_status_to_errno(errno_to_nv_status(nv_status_to_errno(s))) ==
            nv_status_to_errno(s), "status 0x%x does not round-trip", s);
    }

    /* Any status, mapped or not, survives errno and back as a failure. */
    for (i = 0; i < 0x80; i++) {
        if (i == NV_OK)
            continue;
        CHECK(errno_to_nv_status(nv_status_to_errno((NV_STATUS)i)) != NV_OK,
            "status 0x%zx became NV_OK", i);
    }
}

static void test_uuid_string(void)
{
    NvProcessorUuid uuid;
    char buf[UVM_UUID_STRING_LENGTH + 8];
    char prefixed[sizeof("GPU-") - 1 + UVM_UUID_STRING_LENGTH];
    unsigned int a, b, c, d;
    unsigned long long e;
    regex_t re;
    int i;

    for (i = 0; i < NV_UUID_LEN; i++)
        uuid.uuid[i] = (NvU8)(0x10 * i + 0x0f - i);

    memset(buf, 'X', sizeof(buf));
    uvm_uuid_string(buf, &uuid);

    CHECK(strcmp(buf, "0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0") == 0, "got %s", buf);
    CHECK(strlen(buf) == UVM_UUID_STRING_LENGTH - 1, "length %zu", strlen(buf));
    CHECK(buf[UVM_UUID_STRING_LENGTH] == 'X', "wrote past UVM_UUID_STRING_LENGTH");

    regcomp(&re, "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
        REG_EXTENDED | REG_NOSUB);
    CHECK(regexec(&re, buf, 0, NULL, 0) == 0, "%s is not 8-4-4-4-12 hex", buf);
    regfree(&re);

    /* uvm_gpu.c: the prefix, then the UUID in a buffer sized for both. */
    memcpy(prefixed, "GPU-", 4);
    uvm_uuid_string(prefixed + 4, &uuid);
    CHECK(sscanf(prefixed, "GPU-%08x-%04x-%04x-%04x-%012llx", &a, &b, &c, &d, &e) == 5,
        "%s does not parse as nvgputypes.h's format", prefixed);
    CHECK(a == 0x0f1e2d3c && b == 0x4b5a && c == 0x6978 && d == 0x8796 &&
        e == 0xa5b4c3d2e1f0ULL, "parse gave other bytes");

    memset(&uuid, 0, sizeof(uuid));
    uvm_uuid_string(buf, &uuid);
    CHECK(strcmp(buf, "00000000-0000-0000-0000-000000000000") == 0, "zero: %s", buf);
    memset(&uuid, 0xff, sizeof(uuid));
    uvm_uuid_string(buf, &uuid);
    CHECK(strcmp(buf, "ffffffff-ffff-ffff-ffff-ffffffffffff") == 0, "ones: %s", buf);
}

/* Runs one UVM_SPIN_LOOP() step at time now_ns; returns its status. */
static NV_STATUS spin_at(uvm_spin_loop_t *spin, NvU64 now_ns)
{
    test_clock_ns = now_ns;
    return uvm_spin_loop(spin);
}

static void test_spin_loop(void)
{
    const NvU64 t0 = 1000 * NS_PER_S;
    uvm_spin_loop_t spin;
    unsigned retries = 0;
    NvU64 t;

    test_clock_ns = t0;
    uvm_spin_loop_init(&spin);

    /* A short wait spins without sleeping and never warns. */
    test_schedule_calls = test_cpu_relax_calls = 0;
    CHECK(spin_at(&spin, t0) == NV_OK, "first call");
    CHECK(spin_at(&spin, t0 + 1000) == NV_OK, "1 us");
    CHECK(test_schedule_calls == 0 && test_cpu_relax_calls == 2, "short wait slept");

    /* A long one yields. */
    CHECK(spin_at(&spin, t0 + NS_PER_S) == NV_OK, "1 s");
    CHECK(test_schedule_calls == 1, "long wait did not yield");

    /*
     * The pmm eviction caller gives up at the first NV_ERR_TIMEOUT_RETRY, so
     * it must not come early; then once per period, not on every call.
     */
    CHECK(spin_at(&spin, t0 + 9 * NS_PER_S) == NV_OK, "warned before 10 s");
    CHECK(spin_at(&spin, t0 + 10 * NS_PER_S) == NV_ERR_TIMEOUT_RETRY, "no warning at 10 s");
    CHECK(spin_at(&spin, t0 + 10 * NS_PER_S + 1) == NV_OK, "warned twice in a row");
    for (t = t0 + 10 * NS_PER_S; t <= t0 + 60 * NS_PER_S; t += NS_PER_S / 10) {
        if (spin_at(&spin, t) == NV_ERR_TIMEOUT_RETRY)
            retries++;
    }
    CHECK(retries == 5, "%u warnings in 50 s, want 5", retries);

    /* The elapsed time that UVM_SPIN_LOOP() prints counts from init. */
    test_clock_ns = t0 + 42 * NS_PER_S;
    CHECK(uvm_spin_loop_elapsed(&spin) / NS_PER_S == 42, "elapsed");

    /* In interrupt context, never sleep, however long the wait. */
    test_in_interrupt = 1;
    test_schedule_calls = 0;
    test_clock_ns = t0;
    uvm_spin_loop_init(&spin);
    CHECK(spin_at(&spin, t0 + 11 * NS_PER_S) == NV_ERR_TIMEOUT_RETRY, "interrupt warning");
    CHECK(test_schedule_calls == 0, "slept in interrupt context");
    test_in_interrupt = 0;
}

/*
 * The tunables, found as uvm_illumos_params.c finds them, with the
 * defaults in CLEAN-ROOM.md.
 */
static void test_params(void)
{
    CHECK(nv_uvm_param_uvm_debug_prints.lpv_addr == &uvm_debug_prints, "debug_prints");
    CHECK(nv_uvm_param_uvm_enable_builtin_tests.lpv_addr == &uvm_enable_builtin_tests,
        "builtin_tests");
    CHECK(nv_uvm_param_uvm_release_asserts.lpv_addr == &uvm_release_asserts, "ra");
    CHECK(nv_uvm_param_uvm_release_asserts_dump_stack.lpv_addr ==
        &uvm_release_asserts_dump_stack, "ra_dump_stack");
    CHECK(nv_uvm_param_uvm_release_asserts_set_global_error.lpv_addr ==
        &uvm_release_asserts_set_global_error, "ra_set_global_error");

    CHECK(uvm_debug_prints_enabled() == UVM_IS_DEBUG(), "debug prints default");
    CHECK(uvm_enable_builtin_tests == 0, "builtin tests default");
    CHECK(uvm_release_asserts == 1, "release asserts default");
    CHECK(uvm_release_asserts_dump_stack == 0, "dump stack default");
    CHECK(uvm_release_asserts_set_global_error == 0, "set global error default");
    CHECK(!uvm_release_asserts_set_global_error_for_tests, "for tests default");

    uvm_debug_prints = 1;
    CHECK(uvm_debug_prints_enabled(), "debug prints on");
    uvm_debug_prints = 0;
    CHECK(!uvm_debug_prints_enabled(), "debug prints off");
}

static void test_ids_and_hooks(void)
{
    CHECK(uvm_get_stale_process_id() == 17, "process id is the tgid");
    CHECK(uvm_get_stale_thread_id() == 4242, "thread id is the pid");
    on_uvm_test_fail();
    on_uvm_assert();
}

int main(void)
{
    test_errno_to_status();
    test_status_to_errno();
    test_round_trip();
    test_uuid_string();
    test_spin_loop();
    test_params();
    test_ids_and_hooks();

    if (failures != 0) {
        printf("uvm_common_test: %d FAILED\n", failures);
        return 1;
    }
    printf("uvm_common_test: all passed\n");
    return 0;
}
