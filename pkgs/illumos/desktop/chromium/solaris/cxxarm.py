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
# illumos reserves swap for every private anonymous mapping, PROT_NONE included (Linux does not): a 64 GiB PROT_NONE
# map took 64 GiB of swap reservation (measured, kit/resv.c), so PartitionAlloc's pool reservations exhausted it once
# a few Chromium processes ran at once, and they died at partition_address_space.cc:83.  An inaccessible mapping
# (the pool reservation, and decommitted pages) takes MAP_NORESERVE, so swap is reserved page by page as it is
# touched, as on Linux (measured: +0 at map, +1 MB for 1 MB committed).
PAI = PA + "page_allocator_internals_posix.h"
sub(PAI, "  int map_flags = MAP_ANONYMOUS | MAP_PRIVATE;\n",
    "  int map_flags = MAP_ANONYMOUS | MAP_PRIVATE;\n#if PA_BUILDFLAG(IS_SOLARIS)\n"
    "  if (accessibility.permissions == PageAccessibilityConfiguration::kInaccessible) {\n"
    "    map_flags |= MAP_NORESERVE;\n  }\n#endif\n")
sub(PAI, "  void* ret = mmap(ptr, length, PROT_NONE,\n                   MAP_FIXED | MAP_ANONYMOUS | MAP_PRIVATE, fd, 0);\n",
    "  void* ret = mmap(ptr, length, PROT_NONE,\n                   MAP_FIXED | MAP_ANONYMOUS | MAP_PRIVATE\n"
    "#if PA_BUILDFLAG(IS_SOLARIS)\n                       | MAP_NORESERVE\n#endif\n                   , fd, 0);\n")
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

# BeingDebugged(): a /proc controller (mdb, truss, dbx) traces signals, faults or system calls through the process's
# trace sets, and ptrace(2) users set PR_PTRACE; /proc/self/status (a pstatus_t) shows both.  Measured on illumos:
# all four sets are empty when nothing is attached, truss sets all four, a stopped-and-continued mdb sets sig, flt and
# sysexit.  Like the Linux arm this only open(2)s and read(2)s, so it is async-signal safe.
DP = "base/debug/debugger_posix.cc"
sub(DP, "#if BUILDFLAG(IS_FREEBSD)\n#include <sys/user.h>\n#endif\n",
    "#if BUILDFLAG(IS_FREEBSD)\n#include <sys/user.h>\n#endif\n\n#if BUILDFLAG(IS_SOLARIS)\n#include <procfs.h>\n#endif\n")
SOLARIS_DEBUGGED = '''#elif BUILDFLAG(IS_SOLARIS)

namespace {

// True if any byte of the set is non-zero (premptyset() is a macro over the words of a fixed-size set).
template <typename T>
bool AnyTraced(const T& set) {
  const unsigned char* p = reinterpret_cast<const unsigned char*>(&set);
  for (size_t i = 0; i < sizeof(set); i++) {
    if (p[i] != 0) {
      return true;
    }
  }
  return false;
}

}  // namespace

bool BeingDebugged() {
  // NOTE: This code MUST be async-signal safe (it's used by in-process
  // stack dumping signal handler). NO malloc or stdio is allowed here.
  int fd = open("/proc/self/status", O_RDONLY);
  if (fd == -1) {
    return false;
  }
  pstatus_t status;
  ssize_t num_read = HANDLE_EINTR(read(fd, &status, sizeof(status)));
  IGNORE_EINTR(close(fd));
  if (num_read != static_cast<ssize_t>(sizeof(status))) {
    return false;
  }
  return (status.pr_flags & PR_PTRACE) || AnyTraced(status.pr_sigtrace) ||
         AnyTraced(status.pr_flttrace) || AnyTraced(status.pr_sysentry) ||
         AnyTraced(status.pr_sysexit);
}

void VerifyDebugger() {}

#else

bool BeingDebugged() {
  NOTIMPLEMENTED();
'''
sub(DP, "#else\n\nbool BeingDebugged() {\n  NOTIMPLEMENTED();\n", SOLARIS_DEBUGGED)

# CloseSuperfluousFds() closes every fd its directory lists.  illumos's /dev/fd lists every slot below the highest open
# fd, closed ones included (measured: fds 0-3 open, /dev/fd shows 0-6), so close() fails with EBADF and the DPCHECK
# kills the child.  /proc/self/fd lists only the open ones, as on Linux.
sub("base/process/launch_posix.cc", '#elif BUILDFLAG(IS_SOLARIS)\nstatic const char kFDDir[] = "/dev/fd";\n',
    '#elif BUILDFLAG(IS_SOLARIS)\nstatic const char kFDDir[] = "/proc/self/fd";\n')

# Thread types: illumos sets them per LWP with priocntl(2) (new/base/threading/platform_thread_solaris.cc, in place
# of FreeBSD's stubs), so the generic POSIX paths that the BSDs skip apply: CanChangeThreadType, the effective-type
# query, and setting the requested type on every new thread.
TI = "base/threading/platform_thread_internal_posix.cc"
sub(TI, "int GetCurrentThreadNiceValue() {\n#if " + BSDS + "\n",
    "int GetCurrentThreadNiceValue() {\n#if BUILDFLAG(IS_SOLARIS)\n  return GetSolarisThreadNice(PlatformThread::CurrentId());\n"
    "#elif BUILDFLAG(IS_BSD)\n")
sub(TI, "int GetThreadNiceValue(PlatformThreadId id) {\n#if " + BSDS + "\n",
    "int GetThreadNiceValue(PlatformThreadId id) {\n#if BUILDFLAG(IS_SOLARIS)\n  return GetSolarisThreadNice(id);\n"
    "#elif BUILDFLAG(IS_BSD)\n")
sub(TI, "bool SetThreadNiceFromType(PlatformThreadId thread_id, ThreadType thread_type) {\n#if " + BSDS + "\n",
    "bool SetThreadNiceFromType(PlatformThreadId thread_id, ThreadType thread_type) {\n#if BUILDFLAG(IS_SOLARIS)\n"
    "  return SetSolarisThreadNice(thread_id, ThreadTypeToNiceValue(thread_type));\n#elif BUILDFLAG(IS_BSD)\n")
sub("base/threading/platform_thread_internal_posix.h",
    "bool SetThreadNiceFromType(PlatformThreadId thread_id, ThreadType thread_type);\n",
    "bool SetThreadNiceFromType(PlatformThreadId thread_id, ThreadType thread_type);\n\n#if BUILDFLAG(IS_SOLARIS)\n"
    "// platform_thread_solaris.cc: the calling class's user priority as a nice value, and back.\n"
    "int GetSolarisThreadNice(PlatformThreadId id);\nbool SetSolarisThreadNice(PlatformThreadId id, int nice_value);\n"
    "#endif\n")
TP = "base/threading/platform_thread_posix.cc"
sub(TP, "#if !(" + BSDS + ")\n#if PA_BUILDFLAG(USE_PARTITION_ALLOC_AS_MALLOC)\n",
    "#if !BUILDFLAG(IS_BSD)\n#if PA_BUILDFLAG(USE_PARTITION_ALLOC_AS_MALLOC)\n")
sub(TP, "bool PlatformThreadBase::CanChangeThreadType(ThreadType from, ThreadType to) {\n#if " + BSDS + "\n",
    "bool PlatformThreadBase::CanChangeThreadType(ThreadType from, ThreadType to) {\n#if BUILDFLAG(IS_BSD)\n")
sub(TP, "ThreadType PlatformThreadBase::GetCurrentEffectiveThreadTypeForTest() {\n#if " + BSDS + "\n",
    "ThreadType PlatformThreadBase::GetCurrentEffectiveThreadTypeForTest() {\n#if BUILDFLAG(IS_BSD)\n")

# ThreadTicks: illumos has CLOCK_THREAD_CPUTIME_ID (the LWP's user plus system time) but leaves
# _POSIX_THREAD_CPUTIME undefined in <unistd.h> (sysconf(_SC_THREAD_CPUTIME) answers), so base's and
# PartitionAlloc's compile-time test sends the clock to NOTREACHED.
for path, flag in (("base/time/time.h", "BUILDFLAG"), ("base/time/time_now_posix.cc", "BUILDFLAG"),
                   ("base/allocator/partition_allocator/src/partition_alloc/partition_alloc_base/time/time.h",
                    "PA_BUILDFLAG"),
                   ("base/allocator/partition_allocator/src/partition_alloc/partition_alloc_base/time/"
                    "time_now_posix.cc", "PA_BUILDFLAG")):
    t = open(path).read()
    if flag + "(IS_SOLARIS) ||" not in t:
        old = "#if (defined(_POSIX_THREAD_CPUTIME) && (_POSIX_THREAD_CPUTIME >= 0)) || \\\n"
        assert t.count(old) == 1, path
        t = t.replace(old, old + "    " + flag + "(IS_SOLARIS) || \\\n")
        open(path, "w").write(t)

# uname(2) returns a non-negative value on success: illumos returns 1, POSIX promises only "not -1".
sub("base/system/sys_info_posix.cc", "  CHECK_EQ(uname(&info), 0);\n", "  CHECK_GE(uname(&info), 0);\n")

# Peer pid for UnixDomainSocket::RecvMsgWithPid().  illumos sends a sender's ucred with SCM_UCRED only on
# datagram sockets (SO_RECVUCRED is EINVAL on stream and seqpacket, measured); getpeerucred() gives the peer
# that made the connection, like the Apple branch's LOCAL_PEERPID.  NB: for a socketpair that is the process
# that called socketpair(), not a child that inherited the other end (measured).  As on Linux, EOF reports no
# pid.
US = "base/posix/unix_domain_socket.cc"
sub(US, "#include \"build/build_config.h\"\n", "#include \"build/build_config.h\"\n\n#if BUILDFLAG(IS_SOLARIS)\n#include <ucred.h>\n#endif\n")
sub(US, "#elif BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n    NOTIMPLEMENTED();\n    pid = -1;\n",
    "#elif BUILDFLAG(IS_SOLARIS)\n    ucred_t* peer = nullptr;\n    pid = -1;\n"
    "    if ((r > 0 || msg_hdr.msg_controllen > 0) && getpeerucred(fd, &peer) == 0) {\n"
    "      pid = ucred_getpid(peer);\n      ucred_free(peer);\n    }\n"
    "#elif BUILDFLAG(IS_BSD)\n    NOTIMPLEMENTED();\n    pid = -1;\n")

# ReadProcMaps(): illumos has no /proc/self/maps text.  It has /proc/self/map, an array of prmap_t
# (proc(5)), which this renders in the Linux format so ParseProcMaps() and its callers work unchanged.
# shortcut: the in-process stack-trace symbolizer still skips the memory-region cache on illumos, as on the
# BSDs (stack_trace_posix.cc); wiring it to ReadProcMaps() is a separate change.  Device and inode are 0; the
# name is the mapping's object name under /proc/self/object, or [heap]/[stack].
PM = "base/debug/proc_maps_linux.cc"
sub(PM, "#include \"build/build_config.h\"\n", "#include \"build/build_config.h\"\n\n#if BUILDFLAG(IS_SOLARIS)\n"
    "#include <procfs.h>\n\n#include \"base/strings/stringprintf.h\"\n#endif\n")
sub(PM, "bool ReadProcMaps(std::string* proc_maps) {\n", '''bool ReadProcMaps(std::string* proc_maps) {
#if BUILDFLAG(IS_SOLARIS)
  base::ScopedFD fd(HANDLE_EINTR(open("/proc/self/map", O_RDONLY)));
  if (!fd.is_valid()) {
    DPLOG(ERROR) << "Couldn't open /proc/self/map";
    return false;
  }
  // The map can grow between reads (this thread allocates too), so read it whole into a buffer
  // with room to spare and retry with a bigger one when it filled.
  std::vector<prmap_t> maps(256);
  ssize_t bytes_read;
  for (;;) {
    bytes_read = HANDLE_EINTR(pread(fd.get(), maps.data(), maps.size() * sizeof(prmap_t), 0));
    if (bytes_read < 0) {
      DPLOG(ERROR) << "Couldn't read /proc/self/map";
      return false;
    }
    if (static_cast<size_t>(bytes_read) < maps.size() * sizeof(prmap_t)) {
      break;
    }
    maps.resize(maps.size() * 2);
  }
  proc_maps->clear();
  for (size_t i = 0; i < static_cast<size_t>(bytes_read) / sizeof(prmap_t); ++i) {
    const prmap_t& m = maps[i];
    const char* name = m.pr_mflags & MA_STACK ? "[stack]" : m.pr_mflags & MA_BREAK ? "[heap]" : m.pr_mapname;
    base::StringAppendF(proc_maps, "%lx-%lx %c%c%c%c %08llx 00:00 0 %s\\n",
                        static_cast<unsigned long>(m.pr_vaddr),
                        static_cast<unsigned long>(m.pr_vaddr + m.pr_size),
                        m.pr_mflags & MA_READ ? 'r' : '-', m.pr_mflags & MA_WRITE ? 'w' : '-',
                        m.pr_mflags & MA_EXEC ? 'x' : '-', m.pr_mflags & MA_SHARED ? 's' : 'p',
                        static_cast<unsigned long long>(m.pr_offset), name);
  }
  return true;
#else
''')
sub(PM, '''    if (ContainsGateVMA(proc_maps, pos)) {
      break;
    }
  }

  return true;
}
''', '''    if (ContainsGateVMA(proc_maps, pos)) {
      break;
    }
  }

  return true;
#endif  // BUILDFLAG(IS_SOLARIS)
}
''')

# CountResidentBytes(): illumos has mincore(2) (caddr_t, size_t, char *), bit 0 meaning resident.
MD = "base/trace_event/process_memory_dump.cc"
sub(MD, "#elif BUILDFLAG(IS_FUCHSIA) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n    // TODO(crbug.com/42050620)",
    "#elif BUILDFLAG(IS_FUCHSIA) || BUILDFLAG(IS_BSD)\n    // TODO(crbug.com/42050620)")
sub(MD, "#if BUILDFLAG(IS_AIX)\n          mincore(reinterpret_cast<char*>(chunk_start), chunk_size,\n",
    "#if BUILDFLAG(IS_AIX) || BUILDFLAG(IS_SOLARIS)\n          mincore(reinterpret_cast<char*>(chunk_start), chunk_size,\n")

# Perfetto's AlignedAlloc(): illumos posix_memalign() succeeds with a NULL pointer for size 0 (measured), and
# the trace processor asks for empty slabs; allocate a byte so PERFETTO_CHECK(res) holds, as on glibc.
sub("third_party/perfetto/src/base/utils.cc", "  ignore_result(posix_memalign(&res, alignment, size));\n",
    "  ignore_result(posix_memalign(&res, alignment, size ? size : 1));\n")

# Tests whose platform lists predate the BSD ports, where illumos takes the code path the list now covers:
# CancelableEvent's sem_t implementation (cancelable_event.h already selects it for Solaris), the hang
# watcher's GPU default (FreeBSD's patch enables it for the BSDs and Solaris), and DIR_USER_DESKTOP (an XDG
# path that needn't exist, as on Linux).
sub("base/synchronization/cancelable_event_unittest.cc",
    "#if BUILDFLAG(IS_WIN) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_LINUX) || \\\n    BUILDFLAG(IS_ANDROID)\n",
    "#if BUILDFLAG(IS_WIN) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_LINUX) || \\\n    BUILDFLAG(IS_ANDROID) || "
    "BUILDFLAG(IS_SOLARIS)\n")
sub("base/threading/hang_watcher_unittest.cc",
    "#if BUILDFLAG(IS_WIN) || BUILDFLAG(IS_MAC) || BUILDFLAG(IS_CHROMEOS) || \\\n    BUILDFLAG(IS_LINUX)\n"
    "  EXPECT_TRUE(hang_watcher.IsEnabled());\n",
    "#if BUILDFLAG(IS_WIN) || BUILDFLAG(IS_MAC) || BUILDFLAG(IS_CHROMEOS) || \\\n    BUILDFLAG(IS_LINUX) || "
    "BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n  EXPECT_TRUE(hang_watcher.IsEnabled());\n")
sub("base/path_service_unittest.cc",
    "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS)\n  // On the linux try-bots: a path is returned",
    "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_SOLARIS)\n  // On the linux try-bots: a path is returned")

# CHECK_OP prints pointers with %p, which glibc and the BSDs render as 0x...; illumos prints bare hex digits.
sub("base/check_op.cc", '  snprintf(buf, sizeof(buf), "%p", v);\n',
    '#if BUILDFLAG(IS_SOLARIS)\n  snprintf(buf, sizeof(buf), "0x%" PRIxPTR, reinterpret_cast<uintptr_t>(v));\n#else\n'
    '  snprintf(buf, sizeof(buf), "%p", v);\n#endif\n')
sub("base/check_op.cc", "#include \"base/strings/strcat.h\"\n",
    "#include \"base/strings/strcat.h\"\n#include \"build/build_config.h\"\n")
sub("base/check_op.cc", "#include <string.h>\n", "#include <inttypes.h>\n#include <string.h>\n")

# TakeOrFail() runs the same descriptor checks on illumos as on Linux (FreeBSD's patch widened them), so a
# Writable region taken as Unsafe fails with kUnexpectedReadOnlyFd and an Unsafe one taken as Writable with
# kFcntlFailed, as the Linux expectations say.
SM = "base/memory/platform_shared_memory_region_unittest.cc"
t = open(SM).read()
old = "#if BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_LINUX)\n    EXPECT_THAT("
if t.count(old) == 2:
    open(SM, "w").write(t.replace(old, "#if BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_SOLARIS)\n"
                                       "    EXPECT_THAT("))

# The test maps anonymous memory with fd 0; illumos (as POSIX) wants -1 with MAP_ANON and fails otherwise.
sub("base/trace_event/process_memory_dump_unittest.cc",
    "  void* ptr = ::mmap(nullptr, size, PROT_READ | PROT_WRITE,\n                     MAP_PRIVATE | MAP_ANON, 0, 0);\n",
    "  void* ptr = ::mmap(nullptr, size, PROT_READ | PROT_WRITE,\n                     MAP_PRIVATE | MAP_ANON, -1, 0);\n")

# The illumos SandboxLinux (sandbox/policy/solaris/sandbox_solaris.h), chosen where the BSDs choose theirs.
sub("sandbox/policy/sandbox.h", '#elif BUILDFLAG(IS_FREEBSD)\n#include "sandbox/policy/freebsd/sandbox_freebsd.h"\n',
    '#elif BUILDFLAG(IS_FREEBSD)\n#include "sandbox/policy/freebsd/sandbox_freebsd.h"\n#elif BUILDFLAG(IS_SOLARIS)\n'
    '#include "sandbox/policy/solaris/sandbox_solaris.h"\n')
# Every sandboxed child starts in its own session with the security flags inheritable, set between fork and exec;
# the child engages the rest of its profile itself (SandboxLinux::InitializeSandbox).
L = "content/browser/child_process_launcher_helper_linux.cc"
sub(L, '#include "sandbox/policy/linux/sandbox_linux.h"\n',
    '#if BUILDFLAG(IS_SOLARIS)\n#include "base/no_destructor.h"\n#include "sandbox/policy/sandbox.h"\n'
    '#include "sandbox/policy/sandbox_type.h"\n#else\n#include "sandbox/policy/linux/sandbox_linux.h"\n#endif\n')
sub(L, "    options->environment = delegate_->GetEnvironment();\n",
    "    options->environment = delegate_->GetEnvironment();\n#if BUILDFLAG(IS_SOLARIS)\n"
    "    if (!sandbox::policy::IsUnsandboxedSandboxType(delegate_->GetSandboxType())) {\n"
    "      static base::NoDestructor<sandbox::policy::SolarisChildPreExec> pre_exec;\n"
    "      options->pre_exec_delegate = pre_exec.get();\n    }\n#endif\n")

# Peer credentials of a Unix socket: illumos has neither SO_PEERCRED nor getpeereid(); getpeerucred(3C) gives all
# three ids (measured on a socketpair, see the RecvPid note above).
U = "mojo/public/cpp/platform/socket_utils_posix.cc"
sub(U, "#include <sys/uio.h>\n", "#include <sys/uio.h>\n#if BUILDFLAG(IS_SOLARIS)\n#include <ucred.h>\n#endif\n")
sub(U, "  *peer_euid = socket_euid;\n  return true;\n#else\n  struct ucred cred;\n",
    "  *peer_euid = socket_euid;\n  return true;\n#elif BUILDFLAG(IS_SOLARIS)\n  ucred_t* cred = nullptr;\n"
    "  if (getpeerucred(fd, &cred) < 0) {\n    PLOG(ERROR) << \"getpeerucred \" << fd;\n    return false;\n  }\n"
    "  *peer_euid = ucred_geteuid(cred);\n  ucred_free(cred);\n  return true;\n#else\n  struct ucred cred;\n")
N = "net/socket/unix_domain_server_socket_posix.cc"
sub(N, "#include <unistd.h>\n", "#include <unistd.h>\n#if BUILDFLAG(IS_SOLARIS)\n#include <ucred.h>\n#endif\n")
sub(N, "  credentials->group_id = user_cred.gid;\n  return true;\n#else\n",
    "  credentials->group_id = user_cred.gid;\n  return true;\n#elif BUILDFLAG(IS_SOLARIS)\n  ucred_t* cred = nullptr;\n"
    "  if (getpeerucred(socket, &cred) < 0)\n    return false;\n"
    "  credentials->user_id = ucred_geteuid(cred);\n  credentials->group_id = ucred_getegid(cred);\n"
    "  ucred_free(cred);\n  return true;\n#else\n")

# named_mojo_ipc_server reads the peer's pid through SO_PEERCRED; on illumos getpeerucred(3C) gives it, and
# ConnectionInfo keeps no credentials member there (only enterprise_companion, not built, reads one).
M = "components/named_mojo_ipc_server/named_mojo_server_endpoint_connector_linux.cc"
sub(M, "#include <sys/types.h>\n", "#include <sys/types.h>\n#if BUILDFLAG(IS_SOLARIS)\n#include <ucred.h>\n#endif\n")
sub(M, "  auto info = std::make_unique<ConnectionInfo>();\n  socklen_t len = sizeof(info->credentials);\n",
    "  auto info = std::make_unique<ConnectionInfo>();\n#if BUILDFLAG(IS_SOLARIS)\n  ucred_t* cred = nullptr;\n"
    "  if (getpeerucred(connection_fd.get(), &cred) != 0) {\n    PLOG(ERROR) << \"getpeerucred failed.\";\n"
    "    return;\n  }\n  info->pid = ucred_getpid(cred);\n  ucred_free(cred);\n#else\n"
    "  socklen_t len = sizeof(info->credentials);\n")
sub(M, "#elif !BUILDFLAG(IS_OPENBSD)\n  info->pid = info->credentials.pid;\n#endif\n",
    "#elif !BUILDFLAG(IS_OPENBSD)\n  info->pid = info->credentials.pid;\n#endif\n#endif  // BUILDFLAG(IS_SOLARIS)\n")

# The audio-backend flag's description names each BSD's default; illumos's is FreeBSD's (enumerate the backends).
sub("chrome/browser/flag_descriptions.h",
    "#elif BUILDFLAG(IS_FREEBSD)\n    \"Select the desired audio backend to use. The default will automatically \"\n",
    "#elif BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)\n"
    "    \"Select the desired audio backend to use. The default will automatically \"\n")

# Notification icons travel to the portal as a sealed memfd; illumos has no memfd_create() or file seals, so, as on
# OpenBSD, only the icon's file path goes.
sub("chrome/browser/notifications/notification_platform_bridge_linux.cc",
    "  // XXX\n#if !BUILDFLAG(IS_OPENBSD)\n  if (result.has_icon) {\n",
    "  // XXX\n#if !BUILDFLAG(IS_OPENBSD) && !BUILDFLAG(IS_SOLARIS)\n  if (result.has_icon) {\n")

# first_run_internal_linux.cc defines IsOrganicFirstRun() for every is_linux build, illumos included; the generic copy
# must stay out as it does on the BSDs.
sub("chrome/browser/first_run/first_run.cc",
    "#if !BUILDFLAG(IS_LINUX) && !BUILDFLAG(IS_CHROMEOS) && !BUILDFLAG(IS_BSD)\nbool IsOrganicFirstRun() {",
    "#if !BUILDFLAG(IS_LINUX) && !BUILDFLAG(IS_CHROMEOS) && !BUILDFLAG(IS_BSD) && !BUILDFLAG(IS_SOLARIS)\n"
    "bool IsOrganicFirstRun() {")

# illumos's in6_addr is a union of differently sized members, so it has no unique object representation and
# byte_span_from_ref() refuses it; copy into its byte array instead.
sub("net/base/ip_address_util.cc",
    "  in6_addr ret;\n  // This CHECKs size the span's size and the size of an in6_addr aren't the\n  // same.\n"
    "  base::byte_span_from_ref(ret).copy_from(span);\n",
    "  in6_addr ret;\n  // This CHECKs size the span's size and the size of an in6_addr aren't the\n  // same.\n"
    "#if BUILDFLAG(IS_SOLARIS)\n  base::span(ret.s6_addr).copy_from(span);\n#else\n"
    "  base::byte_span_from_ref(ret).copy_from(span);\n#endif\n")

# UDP: FreeBSD's patch gives the BSDs Linux's recvmmsg()/UDP_GRO reads and SO_REUSEPORT; illumos has none of the
# three, so it takes the RecvFrom() path the other platforms use and no SO_REUSEPORT.
for F in ("net/socket/udp_socket_posix.cc", "net/socket/udp_socket_posix.h"):
    t = open(F).read()
    u = t.replace("BUILDFLAG(IS_ANDROID) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)",
                  "BUILDFLAG(IS_ANDROID) || BUILDFLAG(IS_BSD)")
    if u != t:
        open(F, "w").write(u)
UDP = "net/socket/udp_socket_posix.cc"
sub(UDP, "#if BUILDFLAG(IS_APPLE) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n  // SO_REUSEPORT on OSX",
    "#if BUILDFLAG(IS_APPLE) || BUILDFLAG(IS_BSD)\n  // SO_REUSEPORT on OSX")
# IPv4 multicast: illumos has no ip_mreqn.  Group membership by interface index goes through the protocol-independent
# MCAST_JOIN_GROUP/MCAST_LEAVE_GROUP (group_req), which illumos has.  IP_MULTICAST_IF takes only an address there.
# shortcut: choosing an IPv4 multicast interface by index fails (ENOTSUP); map the index to the
# interface's address when something needs it (mDNS on a multi-homed host).
sub(UDP, "        ip_mreqn mreq = {};\n        mreq.imr_ifindex = multicast_interface_;\n"
         "        mreq.imr_address.s_addr = htonl(INADDR_ANY);\n"
         "        int rv = setsockopt(socket_, IPPROTO_IP, IP_MULTICAST_IF,\n"
         "                            reinterpret_cast<const char*>(&mreq), sizeof(mreq));\n",
    "#if BUILDFLAG(IS_SOLARIS)\n        int rv = -1;\n        errno = ENOTSUP;\n#else\n"
    "        ip_mreqn mreq = {};\n        mreq.imr_ifindex = multicast_interface_;\n"
    "        mreq.imr_address.s_addr = htonl(INADDR_ANY);\n"
    "        int rv = setsockopt(socket_, IPPROTO_IP, IP_MULTICAST_IF,\n"
    "                            reinterpret_cast<const char*>(&mreq), sizeof(mreq));\n#endif\n")
for opt, mcast, any_ in (("IP_ADD_MEMBERSHIP", "MCAST_JOIN_GROUP", "htonl(INADDR_ANY)"),
                         ("IP_DROP_MEMBERSHIP", "MCAST_LEAVE_GROUP", "INADDR_ANY")):
    sub(UDP, "      ip_mreqn mreq = {};\n      mreq.imr_ifindex = multicast_interface_;\n"
             "      mreq.imr_address.s_addr = " + any_ + ";\n      mreq.imr_multiaddr = ToInAddr(group_address);\n"
             "      int rv = setsockopt(socket_, IPPROTO_IP, " + opt + ",\n",
        "#if BUILDFLAG(IS_SOLARIS)\n      group_req mreq = {};\n      mreq.gr_interface = multicast_interface_;\n"
        "      auto* group = reinterpret_cast<sockaddr_in*>(&mreq.gr_group);\n      group->sin_family = AF_INET;\n"
        "      group->sin_addr = ToInAddr(group_address);\n"
        "      int rv = setsockopt(socket_, IPPROTO_IP, " + mcast + ",\n#else\n"
        "      ip_mreqn mreq = {};\n      mreq.imr_ifindex = multicast_interface_;\n"
        "      mreq.imr_address.s_addr = " + any_ + ";\n      mreq.imr_multiaddr = ToInAddr(group_address);\n"
        "      int rv = setsockopt(socket_, IPPROTO_IP, " + opt + ",\n#endif\n")

# Dawn: illumos takes the Linux desktop paths as FreeBSD does (dlopen DynamicLib, POSIX allocators); BSD marks only
# the Vulkan loader name, which illumos shares with the BSDs.
sub("third_party/dawn/src/utils/platform.h", "#elif defined(__OpenBSD__) || defined(__FreeBSD__)\n",
    "#elif defined(__OpenBSD__) || defined(__FreeBSD__) || defined(__sun)\n")

# nasm (a host build tool): FreeBSD's config-linux.h names <sys/endian.h> and <machine/endian.h>; illumos has
# neither, but its <endian.h> is the Linux one.
NC = "third_party/nasm/config/config-linux.h"
sub(NC, "/* Define to 1 if you have the <machine/endian.h> header file. */\n#define HAVE_MACHINE_ENDIAN_H 1\n",
    "/* Define to 1 if you have the <machine/endian.h> header file. */\n#ifdef __sun\n#define HAVE_ENDIAN_H 1\n"
    "#else\n#define HAVE_MACHINE_ENDIAN_H 1\n#endif\n")
sub(NC, "/* Define to 1 if you have the <sys/endian.h> header file. */\n#define HAVE_SYS_ENDIAN_H 1\n",
    "/* Define to 1 if you have the <sys/endian.h> header file. */\n#ifndef __sun\n#define HAVE_SYS_ENDIAN_H 1\n#endif\n")

# WebRTC: solaris shares WEBRTC_BSD (gnarm), but its byte-order header is Linux's <endian.h>.
sub("third_party/webrtc/rtc_base/byte_order.h", "#elif defined(WEBRTC_BSD)\n#include <sys/endian.h>\n",
    "#elif defined(WEBRTC_BSD) && !defined(__sun)\n#include <sys/endian.h>\n")

# Crashpad's time zone snapshot reads tm_gmtoff, which illumos's struct tm lacks; illumos keeps the standard and
# daylight offsets in the timezone and altzone globals (seconds west of UTC), set by tzset().
CT = "third_party/crashpad/crashpad/snapshot/posix/timezone.cc"
s = open(CT).read()
if "GmtOff(" not in s:
    s = s.replace("namespace crashpad {\nnamespace internal {\n",
                  "namespace crashpad {\nnamespace internal {\n\n#if BUILDFLAG(IS_SOLARIS)\n"
                  "static long GmtOff(const tm& t) { return -(t.tm_isdst > 0 ? altzone : timezone); }\n"
                  "#else\nstatic long GmtOff(const tm& t) { return t.tm_gmtoff; }\n#endif\n", 1)
    s = re.sub(r"\b(local|probe_tm)\.tm_gmtoff\b", r"GmtOff(\1)", s)
    open(CT, "w").write(s)

# marl (SwiftShader's fiber library): illumos has the same mmap/sysconf page API as the listed POSIX systems.
sub("third_party/swiftshader/third_party/marl/src/memory.cpp",
    "#if defined(__linux__) || defined(__FreeBSD__) || defined(__APPLE__) || defined(__EMSCRIPTEN__) || defined(__OpenBSD__)\n",
    "#if defined(__linux__) || defined(__FreeBSD__) || defined(__APPLE__) || defined(__EMSCRIPTEN__) || defined(__OpenBSD__) || defined(__sun)\n")

# SwiftShader's LLVM-subzero: illumos's <endian.h> is the Linux one (its <machine/endian.h> doesn't exist).
sub("third_party/swiftshader/third_party/llvm-subzero/include/llvm/Support/Host.h",
    "#if defined(__linux__) || defined(__GNU__) || defined(__HAIKU__)\n#include <endian.h>\n",
    "#if defined(__linux__) || defined(__GNU__) || defined(__HAIKU__) || defined(__sun)\n#include <endian.h>\n")

# iamf_tools: illumos's int8_t is plain char (sys/int_types.h, _CHAR_IS_SIGNED), and absl::StrCat rejects char.
sub("third_party/iamf_tools/src/iamf/obu/audio_frame.cc",
    '" encoded_uleb128_size=", encoded_uleb128_size));',
    '" encoded_uleb128_size=", static_cast<int>(encoded_uleb128_size)));')
sub("third_party/iamf_tools/src/iamf/common/leb_generator.cc",
    '        " have a fixed size of ", val.coded_size);',
    '        " have a fixed size of ", static_cast<int>(val.coded_size));')

# V8 platform-posix.cc: illumos's <sys/mman.h> declares madvise(void *, ...) itself, so the old Solaris
# declaration conflicts; and platform-solaris.cc defines ObtainCurrentThreadStackReservedLimit() (with
# pthread_attr_get_np), so the generic one (pthread_getattr_np, which illumos lacks) stays out.
PP = "v8/src/base/platform/platform-posix.cc"
sub(PP, "#if defined(V8_OS_SOLARIS)\n#if (defined(_POSIX_C_SOURCE) && _POSIX_C_SOURCE > 2) || defined(__EXTENSIONS__)\n"
    "extern \"C\" int madvise(caddr_t, size_t, int);\n#else\nextern int madvise(caddr_t, size_t, int);\n#endif\n#endif\n",
    "// illumos's <sys/mman.h> declares madvise().\n")
sub(PP, "Stack::StackSlot Stack::ObtainCurrentThreadStackReservedLimit() {\n#if V8_OS_ZOS\n",
    "#if !defined(V8_OS_SOLARIS)  // platform-solaris.cc has its own\n"
    "Stack::StackSlot Stack::ObtainCurrentThreadStackReservedLimit() {\n#if V8_OS_ZOS\n")
sub(PP, "  return base;\n#endif  // V8_OS_ZOS\n}\n\n\n// static\nvoid Stack::SetCurrentThreadStackBounds",
    "  return base;\n#endif  // V8_OS_ZOS\n}\n#endif  // !defined(V8_OS_SOLARIS)\n\n\n// static\n"
    "void Stack::SetCurrentThreadStackBounds")

# libc_interceptor: illumos's struct tm has no tm_gmtoff or tm_zone (localtime callers use the timezone and altzone
# globals).  The pickle keeps its Linux layout; illumos writes 0 and "" for the two fields and ignores them on read.
LI = "sandbox/linux/services/libc_interceptor.cc"
sub(LI, "  output->tm_gmtoff = result;\n", "#if !defined(__sun)\n  output->tm_gmtoff = result;\n#endif\n")
sub(LI, "    output->tm_zone = timezone_out;\n", "#if !defined(__sun)\n    output->tm_zone = timezone_out;\n#endif\n")
sub(LI, "    output->tm_zone = (char *)ret_pair.first->c_str();\n",
    "#if !defined(__sun)\n    output->tm_zone = (char *)ret_pair.first->c_str();\n#else\n    (void)ret_pair;\n#endif\n")
sub(LI, "  pickle->WriteInt(time.tm_gmtoff);\n  pickle->WriteString(time.tm_zone);\n",
    "#if !defined(__sun)\n  pickle->WriteInt(time.tm_gmtoff);\n  pickle->WriteString(time.tm_zone);\n#else\n"
    "  pickle->WriteInt(0);\n  pickle->WriteString(\"\");\n#endif\n")

# proc_util: illumos's struct dirent has no d_type; lstat the entry for the stale-symlink check instead.
sub("sandbox/linux/services/proc_util.cc", "if (stat_res == -1 && errno == ESTALE && de->d_type == DT_LNK) {",
    "#if defined(__sun)\n    struct stat ls;\n    if (stat_res == -1 && errno == ESTALE &&\n"
    "        fstatat(proc_self_fd, de->d_name, &ls, AT_SYMLINK_NOFOLLOW) == 0 && S_ISLNK(ls.st_mode)) {\n"
    "#else\n    if (stat_res == -1 && errno == ESTALE && de->d_type == DT_LNK) {\n#endif")

# illumos's in6_addr is a union (has_unique_object_representations is false), so byte_span_from_ref() refuses it;
# copy into its s6_addr bytes.
sub("components/webrtc/net_address_utils.cc", "    base::byte_span_from_ref(address).copy_from(ip_address.bytes().span());\n",
    "    base::span(address.s6_addr).copy_from(ip_address.bytes().span());\n")

# WebRTC CurrentThreadId(): solaris shares WEBRTC_BSD, but pthread_t is an integer LWP id there; return it as is.
sub("third_party/webrtc/rtc_base/platform_thread_types.cc",
    "#elif defined(WEBRTC_BSD)\n  return reinterpret_cast<uint64_t>(pthread_self());\n",
    "#elif defined(WEBRTC_BSD) && defined(__sun)\n  return pthread_self();\n"
    "#elif defined(WEBRTC_BSD)\n  return reinterpret_cast<uint64_t>(pthread_self());\n")

# Host names: illumos's <limits.h> has no HOST_NAME_MAX; MAXHOSTNAMELEN (<netdb.h>) is its limit.
sub("components/policy/core/common/cloud/cloud_policy_util.cc",
    "std::string GetMachineName() {\n#if BUILDFLAG(IS_LINUX)",
    "#if BUILDFLAG(IS_SOLARIS) && !defined(HOST_NAME_MAX)\n#include <netdb.h>\n#define HOST_NAME_MAX MAXHOSTNAMELEN\n#endif\n\n"
    "std::string GetMachineName() {\n#if BUILDFLAG(IS_LINUX)")

# FreeBSD's port defines HOST_NAME_MAX from MAXHOSTNAMELEN (<sys/param.h>) for FreeBSD; illumos keeps it in <netdb.h>.
# The file includes no buildflag header, so the arm tests __sun as FreeBSD's tests __FreeBSD__.
sub("components/sync_device_info/local_device_info_util_linux.cc",
    "#if defined(__FreeBSD__)\n#include <sys/param.h>\n#define HOST_NAME_MAX MAXHOSTNAMELEN\n#endif\n",
    "#if defined(__FreeBSD__)\n#include <sys/param.h>\n#define HOST_NAME_MAX MAXHOSTNAMELEN\n#endif\n"
    "#if defined(__sun) && !defined(HOST_NAME_MAX)\n#include <netdb.h>\n#define HOST_NAME_MAX MAXHOSTNAMELEN\n#endif\n")

# OS names for update queries and minidumps.
sub("components/update_client/update_query_params.cc", "#elif defined(OS_FREEBSD)\n    \"freebsd\";\n#else\n",
    "#elif defined(OS_FREEBSD)\n    \"freebsd\";\n#elif BUILDFLAG(IS_SOLARIS)\n    \"solaris\";\n#else\n")
sub("third_party/crashpad/crashpad/minidump/minidump_misc_info_writer.cc",
    "#elif defined(OS_FREEBSD)\n  static constexpr char kOS[] = \"freebsd\";\n#else\n",
    "#elif defined(OS_FREEBSD)\n  static constexpr char kOS[] = \"freebsd\";\n#elif defined(OS_SOLARIS)\n"
    "  static constexpr char kOS[] = \"solaris\";\n#else\n")
# chrome.runtime.getPlatformInfo() maps that name onto runtime.json's PlatformOs enum, and NOTREACHED()s on a name it
# doesn't know, which aborted the browser as soon as an extension's service worker asked.  FreeBSD's port reports
# both BSDs as linux, the value extension code already handles; illumos does the same.
sub("chrome/browser/extensions/api/runtime/chrome_runtime_api_delegate.cc",
    "  } else if (os == \"freebsd\") {\n    info->os = extensions::api::runtime::PlatformOs::kLinux;\n",
    "  } else if (os == \"freebsd\") {\n    info->os = extensions::api::runtime::PlatformOs::kLinux;\n"
    "  } else if (os == \"solaris\") {\n    info->os = extensions::api::runtime::PlatformOs::kLinux;\n")

# LiteRT: with int8_t = char (illumos), absl::StrCat rejects numeric_limits<char>; unary + promotes to int.
sub("third_party/litert/src/litert/cc/litert_any.h",
    "                      std::numeric_limits<T>::lowest(), \" <= \", value,\n"
    "                      \" <= \", std::numeric_limits<T>::max());\n",
    "                      +std::numeric_limits<T>::lowest(), \" <= \", value,\n"
    "                      \" <= \", +std::numeric_limits<T>::max());\n")

# ThreadHelpers counts threads by the link count of /proc/self/task (2 + one per thread).  illumos's
# /proc/<pid>/lwp/ has the same shape, one entry per LWP named by its id, and pthread_self() is that id
# (base's PlatformThread::CurrentId() on Solaris), so only the directory name differs.  The GPU process's
# StopThreadAndWatchProcFS() and the sandbox test harness's thread count go through these.
TH = "sandbox/linux/services/thread_helpers.cc"
sub(TH, "#include \"sandbox/linux/services/proc_util.h\"\n",
    "#include \"sandbox/linux/services/proc_util.h\"\n\n"
    "#if defined(__sun)\n#define SANDBOX_PROC_SELF_TASK \"self/lwp/\"\n#else\n"
    "#define SANDBOX_PROC_SELF_TASK \"self/task/\"\n#endif\n")
sub(TH, "fstatat(proc_fd, \"self/task/\", &task_stat, 0);", "fstatat(proc_fd, SANDBOX_PROC_SELF_TASK, &task_stat, 0);")
sub(TH, "      \"self/task/\" + base::NumberToString(thread_id.raw()) + \"/\";",
    "      SANDBOX_PROC_SELF_TASK + base::NumberToString(thread_id.raw()) + \"/\";")
sub("sandbox/linux/tests/unit_tests.cc", "  int task_d = stat(\"/proc/self/task\", &task_stat);",
    "#if defined(__sun)\n  int task_d = stat(\"/proc/self/lwp\", &task_stat);\n#else\n"
    "  int task_d = stat(\"/proc/self/task\", &task_stat);\n#endif")

# ANGLE: ANGLE_PLATFORM_BSD marks the Linux-like platforms that aren't Linux (EGL display, getprogname,
# IsLinux()); illumos joins that group instead of the bare POSIX one.
sub("third_party/angle/src/common/platform.h",
    "#elif defined(__NetBSD__) ||              \\\n    defined(__DragonFly__) || defined(__sun) ||",
    "#elif defined(__sun)\n#    define ANGLE_PLATFORM_SOLARIS 1\n#    define ANGLE_PLATFORM_POSIX 1\n"
    "#    define ANGLE_PLATFORM_BSD 1\n#elif defined(__NetBSD__) ||              \\\n    defined(__DragonFly__) ||")

# Khronos GLbyte (khronos_int8_t) is signed char, but Chromium passes int8_t buffers as GLbyte; illumos's int8_t is
# plain char (sys/int_types.h, _CHAR_IS_SIGNED), so make GLbyte the same type, as it is wherever int8_t is
# signed char.
for KHR in ("third_party/khronos/KHR/khrplatform.h", "third_party/angle/include/KHR/khrplatform.h"):
    s = open(KHR).read()
    old = re.search(r"typedef signed   char          khronos_int8_t;\n", s).group(0)
    sub(KHR, old, "#if defined(__sun)\n#include <sys/int_types.h>\ntypedef int8_t                 khronos_int8_t;\n"
        "#else\n" + old + "#endif\n")

# dma-buf ioctl numbers: nothing defines _IOW/_IOWR here on illumos, so they parse as calls.
# illumos has no dma-buf (the ioctls fail with ENOTTY on any fd), so define Linux's encoding for the constants.
sub("ui/gfx/linux/dmabuf_uapi.h", "#include <sys/types.h>\n",
    "#include <sys/types.h>\n\n#if defined(__sun)\n"
    "#define _IOW(t, n, s) ((1UL << 30) | (sizeof(s) << 16) | ((t) << 8) | (n))\n"
    "#define _IOWR(t, n, s) ((3UL << 30) | (sizeof(s) << 16) | ((t) << 8) | (n))\n#endif\n")

# Audio backend default: sndio and PulseAudio are off on solnix; auto as on FreeBSD.
sub("media/base/media_switches.cc", "#elif BUILDFLAG(IS_FREEBSD)\n        AudioBackend::kAuto,\n#endif\n",
    "#elif BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)\n        AudioBackend::kAuto,\n#endif\n")

# EvdevCodeToDomCode() and the xkb keycode mapping: Linux and FreeBSD have them (evdev codes); so does illumos.
for KC in ("ui/events/keycodes/dom/keycode_converter.h", "ui/events/keycodes/dom/keycode_converter.cc"):
    s = open(KC).read()
    if "IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)" not in s:
        s = s.replace("BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_FREEBSD)\n",
                      "BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)\n")
        open(KC, "w").write(s)
# (usb_service_fake.h declares an empty UsbServiceImpl, which Create() already returns for IS_SOLARIS.)
sub("services/device/usb/usb_service.cc", "#elif BUILDFLAG(IS_FREEBSD)\n#include \"services/device/usb/usb_service_fake.h\"\n",
    "#elif BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)\n#include \"services/device/usb/usb_service_fake.h\"\n")

# Blink's stack bounds: illumos has FreeBSD's pthread_attr_get_np() (not glibc's pthread_getattr_np()) and no
# <pthread_np.h> (it's in <pthread.h>), so it takes the FreeBSD arm.
ST = "third_party/blink/renderer/platform/wtf/stack_util.cc"
s = open(ST).read()
if "IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)" not in s:
    s = s.replace("#if BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n#include <sys/signal.h>\n#include <pthread_np.h>\n",
                  "#if BUILDFLAG(IS_BSD)\n#include <sys/signal.h>\n#include <pthread_np.h>\n")
    s = s.replace("    BUILDFLAG(IS_ANDROID) || BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_FUCHSIA)\n",
                  "    BUILDFLAG(IS_ANDROID) || BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_FUCHSIA) || BUILDFLAG(IS_SOLARIS)\n")
    s = s.replace("    BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_FUCHSIA)\n",
                  "    BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_FUCHSIA) || BUILDFLAG(IS_SOLARIS)\n")
    s = s.replace("#if BUILDFLAG(IS_FREEBSD)\n", "#if BUILDFLAG(IS_FREEBSD) || BUILDFLAG(IS_SOLARIS)\n")
    open(ST, "w").write(s)

# Video capture: the Linux factory is V4L2 (<linux/videodev2.h>), which illumos lacks.  shortcut: no cameras on
# illumos; the platform factory is the fake one (as on iOS), until a USB video class backend exists.
CF = "media/capture/video/create_video_capture_device_factory.cc"
sub(CF, "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n#include \"media/capture/video/linux/",
    "#if BUILDFLAG(IS_SOLARIS)\n// No camera backend (see CreatePlatformSpecificVideoCaptureDeviceFactory()).\n"
    "#elif BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_BSD)\n#include \"media/capture/video/linux/")
sub(CF, "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n  return std::make_unique<VideoCaptureDeviceFactoryLinux>",
    "#if BUILDFLAG(IS_SOLARIS)\n  return CreateFakeVideoCaptureDeviceFactory();\n"
    "#elif BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_BSD)\n  return std::make_unique<VideoCaptureDeviceFactoryLinux>")

# The renderer process limit: illumos has no RLIMIT_NPROC (process counts are rctls); report it unknown, as
# platforms without one do.
sub("content/browser/renderer_host/render_process_host_impl.cc",
    "size_t GetPlatformProcessLimit() {\n#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)\n",
    "size_t GetPlatformProcessLimit() {\n#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_BSD)\n")

# chrome_crashpad_handler: FreeBSD's port builds it as a stub that returns -1 (no crashpad handler on the BSDs);
# illumos has none either.
sub("components/crash/core/app/chrome_crashpad_handler.cc", "#if defined(__OpenBSD__) || defined(__FreeBSD__)\n",
    "#if defined(__OpenBSD__) || defined(__FreeBSD__) || defined(__sun)\n")
# gpu/'s own GL typedefs repeat GLbyte as signed char; match the khrplatform change above.
sub("gpu/command_buffer/common/gl2_types.h", "typedef signed char GLbyte;\n",
    "#if defined(__sun)\ntypedef int8_t GLbyte;  // illumos's int8_t is char (khrplatform.h)\n#else\n"
    "typedef signed char GLbyte;\n#endif\n")

# OzoneImageBacking without dawn_ozone_image_representation (gnarm.py: dma-buf into Vulkan).
OB = "gpu/command_buffer/service/shared_image/ozone_image_backing.cc"
sub(OB, "#include \"gpu/command_buffer/service/shared_image/dawn_ozone_image_representation.h\"\n",
    "#if !BUILDFLAG(IS_SOLARIS)\n#include \"gpu/command_buffer/service/shared_image/dawn_ozone_image_representation.h\"\n#endif\n")
sub(OB, "  CHECK(!(usage().Has(SHARED_IMAGE_USAGE_CPU_ONLY_READ_WRITE)));\n\n#if BUILDFLAG(USE_DAWN)\n"
        "  wgpu::TextureFormat webgpu_format = ToDawnFormat(format());",
    "  CHECK(!(usage().Has(SHARED_IMAGE_USAGE_CPU_ONLY_READ_WRITE)));\n\n#if BUILDFLAG(USE_DAWN) && !BUILDFLAG(IS_SOLARIS)\n"
    "  wgpu::TextureFormat webgpu_format = ToDawnFormat(format());")

# The network service's pre-sandbox hook: FreeBSD's port takes sandbox/policy/sandbox.h on the named BSDs (the .cc
# already tests IS_SOLARIS); illumos's SandboxLinux comes from there too, not from policy/linux.
sub("services/network/network_sandbox_hook_linux.h", "#if defined(__OpenBSD__) || defined(__FreeBSD__)\n",
    "#if defined(__OpenBSD__) || defined(__FreeBSD__) || defined(__sun)\n")
sub("content/services/isolated_xr_device/xr_sandbox_hook_linux.h", "#if defined(__OpenBSD__) || defined(__FreeBSD__)\n",
    "#if defined(__OpenBSD__) || defined(__FreeBSD__) || defined(__sun)\n")

# SQLite seeds its PRNG in unixRandomness() by opening /dev/urandom, which a sandboxed child can't do without
# file_read (the GPU process's persistent shader cache gets there on its first write), and then falls back to time
# and pid.  FreeBSD's port's sqlite3.c patch takes arc4random_buf() on OpenBSD here; illumos libc has it too.
# SQLite has no compile-time switch for it, and Chromium's sandboxed VFS only serves renderers.
sub("third_party/sqlite/src/amalgamation/sqlite3.c", "#if defined(__OpenBSD__)\n  {\n    arc4random_buf(zBuf, nBuf);",
    "#if defined(__OpenBSD__) || defined(__sun)\n  {\n    arc4random_buf(zBuf, nBuf);")

# headless: no crash reporter on the BSDs or illumos (crashpad_linux.cc isn't built; InitializeCrashpad() is already
# skipped just above), so no first-chance handler to install either, as chrome_main_delegate.cc does.
sub("headless/lib/headless_content_main_delegate.cc",
    "#if BUILDFLAG(IS_POSIX) && !BUILDFLAG(IS_MAC) && !BUILDFLAG(IS_ANDROID)\n    crash_reporter::SetFirstChanceExceptionHandler(",
    "#if BUILDFLAG(IS_POSIX) && !BUILDFLAG(IS_MAC) && !BUILDFLAG(IS_ANDROID) && !(BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS))\n"
    "    crash_reporter::SetFirstChanceExceptionHandler(")
# ... and with video/linux out of the build, no V4L2 GPU-buffer tracker: GPU buffers fall to the nullptr arm.
VT = "media/capture/video/video_capture_buffer_tracker_factory_impl.cc"
s = open(VT).read()
if "IS_LINUX) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)" in s:
    open(VT, "w").write(s.replace("IS_LINUX) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)", "IS_LINUX) || BUILDFLAG(IS_BSD)"))

# MessagePumpForIO and MessagePumpForUI (when glib is off) are MessagePumpEventPort on illumos (gnarm.py says why).
# IS_LINUX holds on illumos, so the epoll-only feature setup and the fd-watch test's epoll parameter skip it.
FIO = "base/message_loop/message_pump_for_io.h"
sub(FIO, "#elif BUILDFLAG(IS_FUCHSIA)\n#include \"base/message_loop/message_pump_fuchsia.h\"\n#elif BUILDFLAG(IS_POSIX)\n"
         "#include \"base/message_loop/message_pump_epoll.h\"\n",
    "#elif BUILDFLAG(IS_FUCHSIA)\n#include \"base/message_loop/message_pump_fuchsia.h\"\n#elif BUILDFLAG(IS_SOLARIS)\n"
    "#include \"base/message_loop/message_pump_event_port.h\"\n#elif BUILDFLAG(IS_POSIX)\n"
    "#include \"base/message_loop/message_pump_epoll.h\"\n")
sub(FIO, "#elif BUILDFLAG(IS_POSIX)\nusing MessagePumpForIO = MessagePumpEpoll;\n",
    "#elif BUILDFLAG(IS_SOLARIS)\nusing MessagePumpForIO = MessagePumpEventPort;\n"
    "#elif BUILDFLAG(IS_POSIX)\nusing MessagePumpForIO = MessagePumpEpoll;\n")
FUI = "base/message_loop/message_pump_for_ui.h"
sub(FUI, "#elif BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_BSD)\n#include \"base/message_loop/message_pump_epoll.h\"\n",
    "#elif BUILDFLAG(IS_SOLARIS)\n#include \"base/message_loop/message_pump_event_port.h\"\n"
    "#elif BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_BSD)\n#include \"base/message_loop/message_pump_epoll.h\"\n")
sub(FUI, "#elif BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_BSD)\nusing MessagePumpForUI = MessagePumpEpoll;\n",
    "#elif BUILDFLAG(IS_SOLARIS)\nusing MessagePumpForUI = MessagePumpEventPort;\n"
    "#elif BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_BSD)\nusing MessagePumpForUI = MessagePumpEpoll;\n")
for EP in ("base/features.cc", "base/message_loop/fd_watch_controller_posix_unittest.cc"):
    s = open(EP).read()
    old = "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_ANDROID)\n"
    new = "#if (BUILDFLAG(IS_LINUX) && !BUILDFLAG(IS_SOLARIS)) || BUILDFLAG(IS_CHROMEOS) || BUILDFLAG(IS_ANDROID)\n"
    if old in s:
        open(EP, "w").write(s.replace(old, new))

# message_pump_event_port_unittest.cc: MessagePumpEpoll's own tests, run against MessagePumpEventPort.  The test
# file is derived from the epoll one so the two keep asserting the same behaviour: the class names change, and the
# two hooks into pump internals map to the event-port pump's (HandleEvent() on a controller becomes RunCallbacks() on it; one non-blocking epoll_wait() becomes one non-blocking port_getn()).
EU = open("base/message_loop/message_pump_epoll_unittest.cc").read()
EU = EU.replace("pump->HandleEvent(0, /*can_read=*/true, /*can_write=*/true, controller);",
                "pump->RunCallbacks(controller, controller->fd_, /*can_read=*/true, /*can_write=*/true);")
EU = EU.replace("pump->WaitForEpollEvents(TimeDelta())", "pump->WaitForEvents(TimeDelta())")
EU = EU.replace("#include \"base/message_loop/message_pump_epoll.h\"\n",
                "#include \"base/message_loop/message_pump_event_port.h\"\n\n#include <poll.h>\n")
EU = EU.replace("MessagePumpEpoll", "MessagePumpEventPort")
EV = "base/message_loop/message_pump_event_port_unittest.cc"
if not os.path.exists(EV) or open(EV).read() != EU:
    open(EV, "w").write(EU)

# headless forces the network service out of its sandbox on every platform (crbug.com/364362654, about headful
# mode).  On illumos the network process takes its privileges(7) profile like every other child: follow the
# platform's kNetworkServiceSandbox default (enabled on the BSDs and illumos), as chrome does.
HC = "headless/lib/browser/headless_content_browser_client.cc"
sub(HC, "bool HeadlessContentBrowserClient::ShouldSandboxNetworkService() {\n  return false;\n}\n",
    "bool HeadlessContentBrowserClient::ShouldSandboxNetworkService() {\n#if BUILDFLAG(IS_SOLARIS)\n"
    "  return sandbox::policy::features::IsNetworkSandboxEnabled();\n#else\n  return false;\n#endif\n}\n")
sub(HC, "#include \"sandbox/policy/switches.h\"\n",
    "#include \"sandbox/policy/switches.h\"\n#if BUILDFLAG(IS_SOLARIS)\n#include \"sandbox/policy/features.h\"\n#endif\n")

# sandbox/linux/tests/unit_tests.h: kMMapNr (Linux syscall numbers) serves only the seccomp-BPF tests, which
# solaris doesn't build.
sub("sandbox/linux/tests/unit_tests.h", "#ifdef __NR_mmap2\nconst int kMMapNr = __NR_mmap2;\n#else\nconst int kMMapNr = __NR_mmap;\n#endif\n",
    "#if defined(__sun)\n// No kMMapNr: the seccomp-BPF tests that use it aren't built on illumos.\n#elif defined(__NR_mmap2)\n"
    "const int kMMapNr = __NR_mmap2;\n#else\nconst int kMMapNr = __NR_mmap;\n#endif\n")

# The HID service: FreeBSD's patch adds IS_OPENBSD (HidServiceFido) and IS_FREEBSD (HidServiceFreeBSD) arms to the
# per-OS ladder in HidService::Create() and its include block, but names those BSDs specifically, so solaris-arm.py
# does not widen them.  illumos then fell through to the ladder's `#else return nullptr;`, and HidManagerImpl's
# constructor CHECKs the service pointer, so the browser aborted the first time a page or extension bound the HID
# manager (the 1Password extension's security-key probe during sign-in).  Route illumos to HidServiceSolaris
# (solaris/new/services/device/hid/), a no-device stub: WebHID then reports zero devices instead of aborting.
HS = "services/device/hid/hid_service.cc"
sub(HS, "#elif BUILDFLAG(IS_FREEBSD)\n#include \"services/device/hid/hid_service_freebsd.h\"\n#elif BUILDFLAG(IS_MAC)\n",
    "#elif BUILDFLAG(IS_FREEBSD)\n#include \"services/device/hid/hid_service_freebsd.h\"\n"
    "#elif BUILDFLAG(IS_SOLARIS)\n#include \"services/device/hid/hid_service_solaris.h\"\n#elif BUILDFLAG(IS_MAC)\n")
sub(HS, "#elif BUILDFLAG(IS_FREEBSD)\n  return std::make_unique<HidServiceFreeBSD>();\n#elif BUILDFLAG(IS_MAC)\n",
    "#elif BUILDFLAG(IS_FREEBSD)\n  return std::make_unique<HidServiceFreeBSD>();\n"
    "#elif BUILDFLAG(IS_SOLARIS)\n  return std::make_unique<HidServiceSolaris>();\n#elif BUILDFLAG(IS_MAC)\n")
