#!/usr/bin/env python3
"""Hand C++ arm for solaris: one commented edit per site, after solaris-arm.py's widening.  Idempotent; run in src."""

import os
import re


def sub(path, old, new):
    s = open(path).read()
    if new in s:
        return
    assert old in s, (path, old[:60])
    open(path, "w").write(s.replace(old, new, 1))


# Perfetto: illumos rides the Linux paths as FreeBSD's block does, but is not a BSD.
P = "third_party/perfetto/include/perfetto/base/build_config.h"
s = open(P).read()
if "defined(__sun)" not in s:
    i = s.index("#elif defined(__FreeBSD__)\n")
    j = s.index("#elif defined(__OpenBSD__)\n")
    blk = s[i:j].replace("#elif defined(__FreeBSD__)", "#elif defined(__sun)")
    blk = blk.replace("PERFETTO_OS_FREEBSD() 1", "PERFETTO_OS_FREEBSD() 0").replace("PERFETTO_OS_BSD() 1", "PERFETTO_OS_BSD() 0")
    open(P, "w").write(s[:j] + blk + s[j:])

# Perfetto has its own OS flags.  Every block gets PERFETTO_OS_SOLARIS (an undefined flag is a compile error), 1 only
# in the __sun block.  FreeBSD's PERFETTO_OS_BSD exists only in its patches and marks generic not-real-Linux code, so
# each use takes Solaris too; a negative `!...FREEBSD` guard means "real Linux only", so it excludes Solaris as well.
# Positive FREEBSD/OPENBSD sites use that kernel's API and are hand-written below.
s = open(P).read()
if "PERFETTO_OS_SOLARIS()" not in s:
    s = re.sub(r"(#define PERFETTO_BUILDFLAG_DEFINE_PERFETTO_OS_WIN\(\) [01]\n)",
               r"\1#define PERFETTO_BUILDFLAG_DEFINE_PERFETTO_OS_SOLARIS() 0\n", s)
    i = s.index("#elif defined(__sun)\n")
    j = s.index("#elif defined(__OpenBSD__)\n")
    s = s[:i] + s[i:j].replace("PERFETTO_OS_SOLARIS() 0", "PERFETTO_OS_SOLARIS() 1") + s[j:]
    open(P, "w").write(s)
BSD = re.compile(r"(?<!\()PERFETTO_BUILDFLAG\(PERFETTO_OS_BSD\)")
NEGFB = re.compile(r"!PERFETTO_BUILDFLAG\(PERFETTO_OS_FREEBSD\)(?! && !PERFETTO_BUILDFLAG\(PERFETTO_OS_SOLARIS\))")
for root, _, files in os.walk("third_party/perfetto"):
    for f in files:
        if not f.endswith((".cc", ".h")) or f == "build_config.h":
            continue
        p = os.path.join(root, f)
        t = open(p).read()
        u = BSD.sub("(PERFETTO_BUILDFLAG(PERFETTO_OS_BSD) || PERFETTO_BUILDFLAG(PERFETTO_OS_SOLARIS))", t)
        u = NEGFB.sub("!PERFETTO_BUILDFLAG(PERFETTO_OS_FREEBSD) && !PERFETTO_BUILDFLAG(PERFETTO_OS_SOLARIS)", u)
        if u != t:
            open(p, "w").write(u)

# Perfetto, hand sites.  illumos has no CLOCK_BOOTTIME and no CLOCK_MONOTONIC_RAW; its CLOCK_MONOTONIC (gethrtime)
# is not slewed by NTP, which is what Linux's _RAW clock gives.  pthread_t is an integer (the LWP id), not a pointer.
T = "third_party/perfetto/include/perfetto/base/time.h"
sub(T, "    int res = clock_gettime(CLOCK_BOOTTIME, &ts);\n    return res == 0 ? CLOCK_BOOTTIME : kWallTimeClockSource;\n",
    "#if PERFETTO_BUILDFLAG(PERFETTO_OS_SOLARIS)\n    (void)ts;\n    return kWallTimeClockSource;\n#else\n"
    "    int res = clock_gettime(CLOCK_BOOTTIME, &ts);\n    return res == 0 ? CLOCK_BOOTTIME : kWallTimeClockSource;\n#endif\n")
sub(T, "#if (PERFETTO_BUILDFLAG(PERFETTO_OS_FREEBSD) || PERFETTO_BUILDFLAG(PERFETTO_OS_OPENBSD))\n  // Note: CLOCK_MONOTONIC_RAW",
    "#if (PERFETTO_BUILDFLAG(PERFETTO_OS_FREEBSD) || PERFETTO_BUILDFLAG(PERFETTO_OS_OPENBSD) || \\\n"
    "     PERFETTO_BUILDFLAG(PERFETTO_OS_SOLARIS))\n  // Note: CLOCK_MONOTONIC_RAW")
TU = "third_party/perfetto/include/perfetto/base/thread_utils.h"
sub(TU, "  return reinterpret_cast<uint64_t>(pthread_self());\n}\n",
    "#if PERFETTO_BUILDFLAG(PERFETTO_OS_SOLARIS)\n  return static_cast<uint64_t>(pthread_self());\n#else\n"
    "  return reinterpret_cast<uint64_t>(pthread_self());\n#endif\n}\n")
PT = "third_party/perfetto/src/base/periodic_task.cc"
sub(PT, "      timerfd_create(CLOCK_BOOTTIME, TFD_CLOEXEC | TFD_NONBLOCK));\n",
    "#if PERFETTO_BUILDFLAG(PERFETTO_OS_SOLARIS)\n      timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK));\n#else\n"
    "      timerfd_create(CLOCK_BOOTTIME, TFD_CLOEXEC | TFD_NONBLOCK));\n#endif\n")

# PartitionAlloc.  illumos has FreeBSD's pthread_attr_get_np(), declared in <pthread.h> (no <pthread_np.h>).
PA = "base/allocator/partition_allocator/src/partition_alloc/"
sub(PA + "stack/stack.cc", "#if PA_BUILDFLAG(IS_BSD) || PA_BUILDFLAG(IS_SOLARIS)\n#include <pthread_np.h>\n",
    "#if PA_BUILDFLAG(IS_BSD)\n#include <pthread_np.h>\n")
sub(PA + "stack/stack.cc", "#elif PA_BUILDFLAG(IS_FREEBSD)\n\nuintptr_t GetStackTop() {",
    "#elif PA_BUILDFLAG(IS_FREEBSD) || PA_BUILDFLAG(IS_SOLARIS)\n\nuintptr_t GetStackTop() {")
# illumos dladdr() takes a non-const void *.
sub(PA + "partition_alloc_base/debug/stack_trace_posix.cc",
    "dladdr(PA_UNSAFE_TODO(trace[i]), &dl_info)",
    "dladdr(const_cast<void*>(PA_UNSAFE_TODO(trace[i])), &dl_info)")
# The thread cache embeds a Lock; without a futex it is a pthread_mutex_t, 24 bytes on illumos (a 4-byte futex word on
# Linux, a pointer on FreeBSD), so the in-TLS storage takes 16 bytes more there.
sub(PA + "partition_tls.h", "constexpr inline size_t kThreadCacheStorageSize =\n    1512 + ",
    "constexpr inline size_t kThreadCacheStorageSize =\n    1512 + (PA_BUILDFLAG(IS_SOLARIS) ? 16 : 0) + ")

# ---------------------------------------------------------------------------------------------------------------
# base/.  FreeBSD's patches open these sites with IS_BSD, which solaris-arm.py widened; where the BSD branch uses a
# BSD kernel API (kqueue, sysctl, pthread_np.h) illumos takes its own branch here.
# ---------------------------------------------------------------------------------------------------------------
BSDS = "BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)"


def narrow(path, old_line, new_line):
    """Replace one exact line (e.g., drop Solaris from a widened #if whose branch is BSD-only)."""
    sub(path, old_line + "\n", new_line + "\n")


# base_paths_posix.cc: <sys/sysctl.h> is BSD-only; the Solaris branch below already uses getexecname().
narrow("base/base_paths_posix.cc", "#if " + BSDS, "#if BUILDFLAG(IS_BSD)")

# elf_reader.cc: illumos declares Elf64_Dyn and the DT_* tags in <sys/link.h>, not <elf.h>.
sub("base/debug/elf_reader.cc", "#include <elf.h>\n", "#include <elf.h>\n#if BUILDFLAG(IS_SOLARIS)\n#include <sys/link.h>\n#endif\n")

# dir_reader_linux.h: illumos getdents() takes a struct dirent *.
sub("base/files/dir_reader_linux.h",
    "    const int r = getdents(fd_, reinterpret_cast<char *>(buf_.data()), buf_.size());\n",
    "#if BUILDFLAG(IS_SOLARIS)\n"
    "    const int r = getdents(fd_, reinterpret_cast<struct dirent*>(buf_.data()), buf_.size());\n#else\n"
    "    const int r = getdents(fd_, reinterpret_cast<char *>(buf_.data()), buf_.size());\n#endif\n")

# protected_memory_posix.cc probes a page with a syscall that writes an rlimit into it; illumos has no RLIMIT_NPROC.
sub("base/memory/protected_memory_posix.cc", "      getrlimit(RLIMIT_NPROC, reinterpret_cast<struct rlimit*>(page_start));\n",
    "#if BUILDFLAG(IS_SOLARIS)\n      getrlimit(RLIMIT_NOFILE, reinterpret_cast<struct rlimit*>(page_start));\n#else\n"
    "      getrlimit(RLIMIT_NPROC, reinterpret_cast<struct rlimit*>(page_start));\n#endif\n")

# module_cache_posix.cc: illumos dladdr() takes a non-const void *.
sub("base/profiler/module_cache_posix.cc", "  if (!dladdr(reinterpret_cast<const void*>(address), &info)) {\n",
    "  if (!dladdr(reinterpret_cast<void*>(address), &info)) {\n")

# pthread_np.h is FreeBSD's; illumos declares pthread_attr_get_np() in <pthread.h>, and takes FreeBSD's branch for it.
narrow("base/profiler/stack_base_address_posix.cc", "#if " + BSDS, "#if BUILDFLAG(IS_BSD)")
sub("base/profiler/stack_base_address_posix.cc", "#if BUILDFLAG(IS_FREEBSD)\n  int result;\n",
    "#if BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)\n  int result;\n")
sub("base/threading/platform_thread_posix.cc", "#if " + BSDS + "\n#include <pthread_np.h>\n",
    "#if BUILDFLAG(IS_BSD)\n#include <pthread_np.h>\n")

# CLOCK_BOOTTIME: illumos has none, and its CLOCK_MONOTONIC (gethrtime) keeps counting across suspend, which is the
# property Linux's CLOCK_BOOTTIME adds over CLOCK_MONOTONIC.
sub("base/tracing/trace_time.cc", "#if BUILDFLAG(IS_FREEBSD)\n#define CLOCK_BOOTTIME CLOCK_UPTIME\n",
    "#if BUILDFLAG(IS_FREEBSD)\n#define CLOCK_BOOTTIME CLOCK_UPTIME\n#elif BUILDFLAG(IS_SOLARIS)\n"
    "#define CLOCK_BOOTTIME CLOCK_MONOTONIC\n")
sub("base/time/time_now_posix.cc", "  return time_internal::RealTicks() + Microseconds(ClockNow(CLOCK_BOOTTIME));\n",
    "#if BUILDFLAG(IS_SOLARIS)\n  return time_internal::RealTicks() + Microseconds(ClockNow(CLOCK_MONOTONIC));\n#else\n"
    "  return time_internal::RealTicks() + Microseconds(ClockNow(CLOCK_BOOTTIME));\n#endif\n")

# process_posix.cc: kqueue's EVFILT_PROC and sysctl's kinfo_proc are BSD-only.  illumos reads /proc/<pid>/psinfo:
# the process start time (pr_start), and whether a non-child has exited (gone, or a zombie with no LWPs left).
PP = "base/process/process_posix.cc"
sub(PP, "#if BUILDFLAG(IS_MAC) || " + BSDS + "\n#include <sys/event.h>\n#endif\n\n#if " + BSDS
    + "\n#include <sys/types.h>\n",
    "#if BUILDFLAG(IS_MAC) || BUILDFLAG(IS_BSD)\n#include <sys/event.h>\n#endif\n\n#if BUILDFLAG(IS_SOLARIS)\n"
    "#include <fcntl.h>\n#include <procfs.h>\n#include <time.h>\n#include <unistd.h>\n\n"
    "#include \"base/strings/stringprintf.h\"\n#endif\n\n#if BUILDFLAG(IS_BSD)\n#include <sys/types.h>\n")
sub(PP, "#if BUILDFLAG(IS_MAC) || " + BSDS + "\n// Using kqueue on Mac",
    "#if BUILDFLAG(IS_MAC) || BUILDFLAG(IS_BSD)\n// Using kqueue on Mac")
SOLARIS_WAIT = r'''#endif  // BUILDFLAG(IS_MAC)

#if BUILDFLAG(IS_SOLARIS)
// Reads /proc/<pid>/psinfo.  Returns false if the process is gone.
bool ReadPsinfo(base::ProcessHandle handle, psinfo_t* info) {
  const std::string path = base::StringPrintf("/proc/%d/psinfo", handle);
  base::ScopedFD fd(HANDLE_EINTR(open(path.c_str(), O_RDONLY | O_CLOEXEC)));
  if (!fd.is_valid()) {
    return false;
  }
  return HANDLE_EINTR(pread(fd.get(), info, sizeof(*info), 0)) ==
         static_cast<ssize_t>(sizeof(*info));
}

// illumos has no kqueue and no process event source for event ports, and a
// non-child can't be waited for, so poll its psinfo: it has exited once the
// entry is gone or it is a zombie (no LWPs left).
bool WaitForSingleNonChildProcess(base::ProcessHandle handle,
                                  base::TimeDelta wait) {
  DCHECK_GT(handle, 0);
  DCHECK_GE(wait, base::TimeDelta());

  const base::TimeTicks deadline = base::TimeTicks::Now() + wait;
  constexpr base::TimeDelta kPollInterval = base::Milliseconds(10);
  while (true) {
    psinfo_t info;
    if (!ReadPsinfo(handle, &info) || info.pr_nlwp == 0) {
      return true;
    }
    const base::TimeDelta remaining = deadline - base::TimeTicks::Now();
    if (remaining <= base::TimeDelta()) {
      return false;
    }
    const struct timespec ts =
        std::min(remaining, kPollInterval).ToTimeSpec();
    nanosleep(&ts, nullptr);
  }
}
#endif  // BUILDFLAG(IS_SOLARIS)
'''
sub(PP, "#endif  // BUILDFLAG(IS_MAC)\n", SOLARIS_WAIT)
sub(PP, "  Time ct = Time();\n",
    "  Time ct = Time();\n\n#if BUILDFLAG(IS_SOLARIS)\n  psinfo_t info;\n  if (ReadPsinfo(process_, &info)) {\n"
    "    ct = Time::FromTimeSpec(info.pr_start);\n  }\n#endif\n")

# A thread id on illumos is its pthread_t, the LWP id (an unsigned int), not a BSD 64-bit id.
narrow("base/threading/platform_thread.h", "#elif " + BSDS, "#elif BUILDFLAG(IS_SOLARIS)\n  using UnderlyingType = pthread_t;\n#elif BUILDFLAG(IS_BSD)")

# message_pump_glib.cc: illumos's pthread_main_np() is thr_main() (<thread.h>): 1 on the main thread.
MG = "base/message_loop/message_pump_glib.cc"
sub(MG, "#if " + BSDS + "\n#include <pthread.h>\n#include <pthread_np.h>\n#endif\n",
    "#if BUILDFLAG(IS_BSD)\n#include <pthread.h>\n#include <pthread_np.h>\n#elif BUILDFLAG(IS_SOLARIS)\n"
    "#include <thread.h>\n#endif\n")
sub(MG, "#if " + BSDS + "\n  return pthread_main_np();\n",
    "#if BUILDFLAG(IS_SOLARIS)\n  return thr_main() == 1;\n#elif BUILDFLAG(IS_BSD)\n  return pthread_main_np();\n")

# Bundled fontconfig's meson-config.h was generated on Linux.  illumos: no statfs (fstatvfs has f_basetype), no
# d_type in struct dirent, the POSIX strerror_r, and alloca() only from <alloca.h>.
FC = "third_party/fontconfig/include/meson-config.h"
s = open(FC).read()
if "__sun" not in s:
    open(FC, "w").write(s + "\n#if defined(__sun)\n#undef HAVE_FSTATFS\n#undef HAVE_STRUCT_STATFS_F_FLAGS\n"
                        "#undef HAVE_SYS_MOUNT_H\n#undef HAVE_STRUCT_DIRENT_D_TYPE\n#undef HAVE_GNU_STRERROR_R\n"
                        "#define HAVE_STRUCT_STATVFS_F_BASETYPE 1\n#endif\n")

# illumos has epoll natively (<sys/epoll.h>); epoll-shim is a BSD library.
sub("base/BUILD.gn", "  # *BSD needs epoll-shim\n  if (is_bsd || is_solaris) {\n", "  # *BSD needs epoll-shim\n  if (is_bsd) {\n")
sub("third_party/wayland/BUILD.gn", "    if (is_bsd || is_solaris) {\n      include_dirs += [ \"/usr/local/include/libepoll-shim\" ]\n",
    "    if (is_bsd) {\n      include_dirs += [ \"/usr/local/include/libepoll-shim\" ]\n")

# alloca(): glibc and the BSDs declare it in <stdlib.h>; illumos only in <alloca.h>.
SP = "base/profiler/stack_sampling_profiler_test_util.cc"
narrow(SP, "#elif !(" + BSDS + ")", "#elif !BUILDFLAG(IS_BSD)")

# illumos's int8_t is plain char (sys/int_types.h, _CHAR_IS_SIGNED), so diplomat's I8 and String span converters
# name the same type.  Where they coincide the String one stands for both.
DR = "third_party/rust/chromium_crates_io/vendor/icu_capi-v2/bindings/cpp/icu4x/diplomat_runtime.hpp"
sub(DR, "MAKE_SLICE_CONVERTERS(I8, int8_t)\n",
    "#if !defined(__sun)\nMAKE_SLICE_CONVERTERS(I8, int8_t)\n#endif\n")

# Tests.  illumos names the gregs (REG_RIP, ...) in <sys/regset.h>, which <ucontext.h> doesn't include.
sub("base/logging_unittest.cc", "#include <ucontext.h>\n#endif\n",
    "#include <ucontext.h>\n#elif BUILDFLAG(IS_SOLARIS)\n#include <sys/regset.h>\n#include <ucontext.h>\n#endif\n")
sub("base/threading/platform_thread_unittest.cc",
    "  return PlatformThread::CurrentId().raw() == reinterpret_cast<int64_t>(pthread_self());\n",
    "#if BUILDFLAG(IS_SOLARIS)\n  return PlatformThread::CurrentId().raw() == pthread_self();\n#else\n"
    "  return PlatformThread::CurrentId().raw() == reinterpret_cast<int64_t>(pthread_self());\n#endif\n")
