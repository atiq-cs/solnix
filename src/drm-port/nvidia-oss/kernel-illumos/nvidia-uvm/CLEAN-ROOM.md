# uvm_common_mit.c: clean-room record

`uvm_common_mit.c` replaces NVIDIA's `kernel-open/nvidia-uvm/uvm_common.c`,
the one GPL-2.0-only file in nvidia-uvm.  Its licence is MIT (SPDX header,
"Copyright (c) 2026 solnix contributors").  The author never saw
`uvm_common.c`, in any version.  The only tree the author read was a
checkout with that file deleted.  The author didn't read git history or
objects, the nix store, the upstream repository, the web, or other agents'
notes on the file.

The inputs were all MIT-licensed:

- `kernel-open/nvidia-uvm/uvm_common.h`: the declarations, macros, and
  comments.
- The callers in `kernel-open/nvidia-uvm/*.c` and `kernel-illumos/nvidia-uvm/`.
- `kernel-open/common/inc/nvstatuscodes.h`, `nvstatus.h`, `nvCpuUuid.h`, and
  `nvgputypes.h`.
- The illumos glue's `lkpi/uvm_kpi_params.h`, `lkpi/kpi/uvm_kpi_file.h`,
  `lkpi/kpi/uvm_kpi_base.h`, `lkpi/kpi/uvm_kpi_sync.h`,
  `uvm_illumos_params.c`, `uvm_illumos_kpi.c`, and `uvm_illumos.c`.
- POSIX and illumos errno meanings.

Where this file had to choose something, the choice comes from those
inputs, and this record gives the reason.  Matching the hidden file's
behaviour wasn't a goal.  Matching what the callers rely on was.

## Which symbols

No illumos headers were available on the build host, so a real link
wasn't possible.  The list comes from a textual link check instead: take
every function or `extern` that the nvidia-uvm and glue headers declare
and some `.c` file uses, then remove the ones defined in a `.c` file or
inline in a header.  Apart from RM's `nvUvmInterface*` (from nvidia.kmod)
and the `Uvm*` user-API names in comments, these remained:

- Functions: `uvm_uuid_string`, `uvm_debug_prints_enabled`, `on_uvm_test_fail`,
  `on_uvm_assert`, `uvm_spin_loop`, `errno_to_nv_status`, `nv_status_to_errno`,
  `uvm_get_stale_process_id`, and `uvm_get_stale_thread_id`.
- Variables: `uvm_enable_builtin_tests` (used by kopen, and by `uvm_illumos.c`,
  which names `uvm_common.c` as its home), `uvm_release_asserts`,
  `uvm_release_asserts_dump_stack`, `uvm_release_asserts_set_global_error`,
  and `uvm_release_asserts_set_global_error_for_tests`.
- Glue-side symbols: `uvm_illumos_params.c` references
  `nv_uvm_param_<name>` for every row of `UVM_PARAMS`.  Five rows have no
  `module_param()` in the remaining sources: `uvm_debug_prints`,
  `uvm_enable_builtin_tests`, `uvm_release_asserts`,
  `uvm_release_asserts_dump_stack`, and `uvm_release_asserts_set_global_error`.
  This file must therefore supply those five `nv_uvm_param_*` descriptors.
  It does so with the glue's own `module_param()`, which also checks each
  variable's type against the table at compile time.

The `uvm_debug_prints` name and its `int` type come from `uvm_kpi_params.h`.
The header declares only `uvm_debug_prints_enabled()`.

`nv-illumos.h` has its own `static inline nv_status_to_errno()`.  It belongs
to the nvidia module, and no nvidia-uvm source includes it, so it doesn't
clash.

## Building

The file has to be compiled like the kernel-open sources, with
`NVIDIA_UVM_KOPEN_CFLAGS`, which means `-include uvm_illumos_kpi.h` and the
lkpi shadow headers.  In the illumos Makefile that means listing it in
`NVIDIA_UVM_KPI_SRCS`, and taking `uvm_common.c` out of
`NVIDIA_UVM_KOPEN_SRCS`.  The wiring belongs to the other lane.

## Per symbol

### Tunables

The inputs were the names and types in `uvm_kpi_params.h`, the declarations
and comments in `uvm_common.h`, how the callers use each tunable, and the
README section on builtin tests.  Each tunable is a driver property in
`nvidia_uvm.conf`, read by `uvm_illumos_params.c`, like every other UVM
parameter.

| Name | Type | Default | Why |
| --- | --- | --- | --- |
| `uvm_debug_prints` | `int`, static | `UVM_IS_DEBUG()` | The header says `UVM_ERR_PRINT`/`UVM_DBG_PRINT` print only when enabled.  It keeps `UVM_ERR_PRINT_ALWAYS` and `UVM_INFO_PRINT` for messages every build needs.  So debug builds print and release builds stay quiet. |
| `uvm_enable_builtin_tests` | `int` | 0 | The tests are a security risk.  The callers' messages say "Did you mean to insmod with uvm_enable_builtin_tests=1?", and the README says not to enable them in production. |
| `uvm_release_asserts` | `int` | 1 | The header says release asserts "are always included in the build ... skipped at runtime if uvm_release_asserts is 0".  Defaulting to 0 would make them dead code. |
| `uvm_release_asserts_dump_stack` | `int` | 0 | The header says "we need to be more cautious ... only dump the stack if a module param is enabled". |
| `uvm_release_asserts_set_global_error` | `int` | 0 | Setting the global error makes the whole driver refuse work.  That is opt-in, the cautious side for a check that runs in release builds. |
| `uvm_release_asserts_set_global_error_for_tests` | `bool` | false | It isn't a module parameter.  Tests set it to true around code that deliberately trips an assert, then set it back to false. |

`uvm_debug_prints` is `static` because the header exposes only the
accessor.  The others are `extern` in the header.

### `uvm_debug_prints_enabled()`

Returns `uvm_debug_prints != 0`.  The inputs were the header comment and
`UVM_PRINT_FUNC_PREFIX_CHECK`.

### `on_uvm_test_fail()` and `on_uvm_assert()`

Both do nothing.  The header calls them "NO-OP" functions that exist only
for setting a breakpoint.  They are ordinary global functions, so a
debugger or DTrace fbt can stop on them.

### `errno_to_nv_status(int)`

The inputs were the 30 call sites, the NV_STATUS comments in
`nvstatuscodes.h`, POSIX errno meanings, and the illumos glue's return
values.  The callers set the requirements:

- Most pass a Linux negative errno (`ret`, `PTR_ERR()`), but some pass a
  positive one: `uvm_ats_sva.c` passes `ENODEV`, and `uvm_populate_illumos.c`
  passes `-ret` of a positive errno.  `nv_kthread_q_init()` returns 0 or a
  negative errno.  So the sign is ignored.
- 0 must map to `NV_OK`.  `errno_to_nv_status(nv_kthread_q_init(...))` and
  `set_cpus_allowed_ptr()` return 0 on success.
- A non-zero errno must never map to `NV_OK`.  Unknown errnos give
  `NV_ERR_OPERATING_SYSTEM`, which the codes header describes as "Generic
  operating system error".  `INT32_MIN`, which has no negation, gets the
  same answer.
- `-ENOMEM` from `vm_insert_page()` must give `NV_ERR_NO_MEMORY`.  The
  callers assert that it's the only error, and `uvm_populate_pageable.h`
  promises `NV_ERR_NO_MEMORY`.

The pairs come from matching each errno's meaning to the closest status
string.  Here are the errnos with the statuses they convert to and from:

| errno | NV_STATUS | Meaning matched |
| --- | --- | --- |
| ENOMEM | NV_ERR_NO_MEMORY | "Out of memory" |
| EINVAL | NV_ERR_INVALID_ARGUMENT | "Invalid argument to call" |
| EFAULT | NV_ERR_INVALID_ADDRESS | "Address not valid" |
| EPERM | NV_ERR_INSUFFICIENT_PERMISSIONS | "does not have sufficient permissions" |
| EACCES | NV_ERR_INVALID_ACCESS_TYPE | "This type of access is not allowed" (uvm_seg's protection fault) |
| EAGAIN | NV_ERR_BUSY_RETRY | "System is busy, retry later" |
| EBUSY | NV_ERR_IN_USE | "Generic busy error" |
| EINTR | NV_ERR_SIGNAL_PENDING | "Signal pending" (uvm_seg returns EINTR on a signal; ERESTARTSYS is EINTR in the glue) |
| ENOTSUP | NV_ERR_NOT_SUPPORTED | "Call not supported" |
| ENODEV | NV_ERR_INVALID_DEVICE | "Current device is not valid" |
| ETIMEDOUT | NV_ERR_TIMEOUT | "Call timed out" |
| ENOENT | NV_ERR_OBJECT_NOT_FOUND | "Requested object not found" |
| ESRCH | NV_ERR_PID_NOT_FOUND | "Process-Id not found" |
| ERANGE | NV_ERR_OUT_OF_RANGE | "value is out of bounds" |
| EIO | NV_ERR_OPERATING_SYSTEM | the generic OS error, and the fallback for the reverse direction |

Some pairs convert only one way, either because illumos has a second
errno for the same meaning or because a second status means the same
thing as the first:

- EOPNOTSUPP to NOT_SUPPORTED.  The two errnos differ on illumos, and
  uvm.c returns `-EOPNOTSUPP`.
- ENXIO to INVALID_DEVICE.
- INVALID_PARAMETER to EINVAL.
- UVM_ADDRESS_IN_USE to EBUSY.

### `nv_status_to_errno(NV_STATUS)`

The inputs were the four call sites, `uvm_illumos.c`, and the
`uvm_global_set_fatal_error()` callers.  The callers write
`return -nv_status_to_errno(status)` from Linux file operations, so the
function returns a positive errno.  The illumos glue takes `-rc` for a
negative `rc` and falls back to `EIO` otherwise, and its ioctl path accepts
only values from 1 to `MAX_ERRNO`.

- `NV_OK` gives 0.  `uvm_tools_open()` and `uvm_tools_release()` return
  `-nv_status_to_errno(uvm_global_get_status())` unconditionally.
- Every other status gives a non-zero errno, warnings included, because the
  callers convert only failures.  It uses the same table, and the first
  entry for a status wins.
- An unmapped status gives `EIO`.  The statuses that reach this function in
  practice are the global fatal error (ECC, invalid state, channel, RC, and
  decryption failures) and mmap failures.  For a device or driver failure,
  the POSIX meaning is "I/O error".

A round trip through both functions keeps the meaning of every canonical
pair, and no failure ever comes back as success.

### `uvm_spin_loop(uvm_spin_loop_t *)`

The inputs were the header comment ("Periodically yields the CPU when not
called from interrupt context.  Returns NV_ERR_TIMEOUT_RETRY if the caller
should print a warning that we've been waiting too long"), the
`uvm_spin_loop_t` fields and `uvm_spin_loop_init()`, `UVM_SPIN_LOOP()`
(which prints the elapsed seconds), the 15 callers, `uvm_tracker.h`'s
remark that schedule() breaks a deadlock between RM and UVM,
`uvm_channel.c`'s remark that `UVM_SPIN_LOOP` can call schedule(), and the
glue's schedule() (`delay(1)`, one tick) and context checks.

These are the choices:

- The loop keeps spinning with `cpu_relax()` until it has run for 10 ms.
  After that, each call yields with `schedule()`.  On illumos, schedule()
  sleeps for a whole tick (10 ms at the default hz), so yielding from the
  start would stretch every short GPU wait to a tick.  After 10 ms of
  spinning, a yield can at most double a wait.  The yield is what lets RM
  threads run, which is what the tracker comment needs.
- The loop never yields in interrupt context, and never yields when
  `in_atomic()` or `irqs_disabled()` holds, because those callers can't
  sleep.  The header's "when not called from interrupt context" covers the
  first case; the glue defines all three checks.
- The function returns `NV_ERR_TIMEOUT_RETRY` once every 10 s and resets
  `print_time_ns` each time, so the warning repeats once per period rather
  than on every call.  `UVM_SPIN_LOOP()` prints the elapsed time in whole
  seconds, which suggests a period measured in seconds.
  `uvm_pmm_gpu.c` gives up on root chunk eviction at the first
  `NV_ERR_TIMEOUT_RETRY` and returns `NV_ERR_NO_MEMORY`, so the first warning
  must not come early.  10 s is long for any healthy wait and short enough
  to report a hang.  _This period is a guess at a reasonable value, not a
  derived one._
- The function never returns any other status.

### `uvm_uuid_string(char *, const NvProcessorUuid *)`

The inputs were the header (`UVM_UUID_STRING_LENGTH`, its comment
"xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx", and "Writes UVM_UUID_STRING_LENGTH
characters into buffer, including a terminating NULL"), `nvgputypes.h`
("GPU-%08x-%04x-%04x-%04x-%012x (the canonical format of a UUID)"),
`nvCpuUuid.h` (16 bytes), and `uvm_gpu.c`, which prepends `GPU-` or `GI-`
into a buffer sized for exactly the prefix plus `UVM_UUID_STRING_LENGTH`.

The function writes 32 hex digits for the bytes in array order, with
hyphens after bytes 4, 6, 8, and 10, then a NUL.  That is exactly
`UVM_UUID_STRING_LENGTH` bytes.  The digits are lowercase, as in the
canonical UUID text form and the `%x` in nvgputypes.h.

### `uvm_get_stale_process_id()` and `uvm_get_stale_thread_id()`

The inputs were `uvm_tools.c` (`info->pid` and `info->threadId` of a CPU
fault event, commented "assume that current owns va_space"), the Linux
task convention in the glue's `struct task_struct` (`pid` is the thread id,
`tgid` the process id), and `linux_current()`, which fills them from
`t_did` and `p_pid`.

The process id is `task_tgid_vnr(current)` and the thread id is
`task_pid_vnr(current)`.  "Stale" means nothing keeps the id valid after
the call.

## Test

`test/` compiles this file with the host compiler, against the real
`uvm_common.h`, the real NVIDIA status headers, and the real
`uvm_kpi_params.h`, with stubs for the Linux and illumos layers.  It
checks the following:

- Every errno and status the callers pass, both signs, the fallbacks, and
  round trips.
- The UUID format, including a re-parse with nvgputypes.h's format and a
  check for writes past the buffer.
- The spin-loop timing, interrupt context, and the elapsed-time print.
- That each tunable is reachable through `nv_uvm_param_<name>`, as
  `uvm_illumos_params.c` reaches it, and has the documented default.

Run it with `make check` in `test/`.  Ten sabotages of the implementation
each turn the test red: UUID nibble order, print period, period reset,
errno sign, the no-success fallback, sleeping in interrupt context, the
tests default, process/thread swap, a wrong tunable type, and a missing
NUL.  Dropping a `module_param()` also breaks the test build.

## Not verified

No illumos kernel compile was done.  The build host has no illumos headers,
and the other lane owns that check.  The spin-loop constants are judgment
calls, recorded above.  Nothing in the inputs fixes them.
