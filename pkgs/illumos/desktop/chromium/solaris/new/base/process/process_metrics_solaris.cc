// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: per-process metrics from the binary /proc/<pid>/psinfo and the
// /proc/<pid>/fd directory (proc(5)), system memory from sysconf(3C).  Linux
// parses /proc text files here and FreeBSD calls sysctl and libkvm.

#include "base/process/process_metrics.h"

#include <dirent.h>
#include <fcntl.h>
#include <procfs.h>
#include <sys/resource.h>
#include <unistd.h>

#include <memory>

#include "base/files/scoped_file.h"
#include "base/memory/ptr_util.h"
#include "base/notimplemented.h"
#include "base/posix/eintr_wrapper.h"
#include "base/strings/stringprintf.h"

namespace base {

namespace {

// Reads /proc/<pid>/psinfo.  Returns false if the process is gone or not
// readable, and for kNullProcessHandle: pid 0 is a real process on illumos
// (sched), not "no process".
bool ReadPsinfo(ProcessHandle process, psinfo_t* info) {
  if (process == kNullProcessHandle) {
    return false;
  }
  const std::string path = StringPrintf("/proc/%d/psinfo", process);
  ScopedFD fd(HANDLE_EINTR(open(path.c_str(), O_RDONLY | O_CLOEXEC)));
  if (!fd.is_valid()) {
    return false;
  }
  return HANDLE_EINTR(pread(fd.get(), info, sizeof(*info), 0)) ==
         static_cast<ssize_t>(sizeof(*info));
}

}  // namespace

ProcessMetrics::ProcessMetrics(ProcessHandle process) : process_(process) {}

// static
std::unique_ptr<ProcessMetrics> ProcessMetrics::CreateProcessMetrics(
    ProcessHandle process) {
  return WrapUnique(new ProcessMetrics(process));
}

base::expected<ProcessMemoryInfo, ProcessUsageError>
ProcessMetrics::GetMemoryInfo() const {
  psinfo_t info;
  if (!ReadPsinfo(process_, &info)) {
    return base::unexpected(ProcessUsageError::kProcessNotFound);
  }
  ProcessMemoryInfo memory_info;
  // pr_rssize is in KiB.
  memory_info.resident_set_bytes = static_cast<uint64_t>(info.pr_rssize) * 1024;
  return memory_info;
}

base::expected<TimeDelta, ProcessCPUUsageError>
ProcessMetrics::GetCumulativeCPUUsage() {
  psinfo_t info;
  if (!ReadPsinfo(process_, &info)) {
    return base::unexpected(ProcessCPUUsageError::kProcessNotFound);
  }
  // pr_time is user + system time of all LWPs, live and exited.
  return base::ok(TimeDelta::FromTimeSpec(info.pr_time));
}

size_t GetSystemCommitCharge() {
  SystemMemoryInfo meminfo;
  if (!GetSystemMemoryInfo(&meminfo)) {
    return 0;
  }
  return static_cast<size_t>((meminfo.total - meminfo.free).InKiB());
}

int64_t GetNumberOfThreads(ProcessHandle process) {
  psinfo_t info;
  if (!ReadPsinfo(process, &info)) {
    return 0;
  }
  return info.pr_nlwp;
}

// shortcut: no swap figures (swapctl(2) can't be used with
// _FILE_OFFSET_BITS=64; the vminfo kstat has them), and `free` is freemem,
// which doesn't count the reclaimable ZFS ARC.  Read the arcstats and vminfo
// kstats when a caller needs either.
bool GetSystemMemoryInfo(SystemMemoryInfo* meminfo) {
  const long page_size = sysconf(_SC_PAGESIZE);
  const long phys_pages = sysconf(_SC_PHYS_PAGES);
  const long avail_pages = sysconf(_SC_AVPHYS_PAGES);
  if (page_size <= 0 || phys_pages <= 0 || avail_pages < 0) {
    return false;
  }
  meminfo->total = ByteSize(static_cast<uint64_t>(phys_pages) *
                            static_cast<uint64_t>(page_size));
  meminfo->free = ByteSize(static_cast<uint64_t>(avail_pages) *
                           static_cast<uint64_t>(page_size));
  return true;
}

ByteSize SystemMemoryInfo::GetAvailablePhysicalMemory() const {
  return free;
}

int ProcessMetrics::GetOpenFdCount() const {
  const std::string path = StringPrintf("/proc/%d/fd", process_);
  DIR* dir = opendir(path.c_str());
  if (!dir) {
    return -1;
  }
  int count = 0;
  while (const dirent* entry = readdir(dir)) {
    if (entry->d_name[0] != '.') {
      ++count;
    }
  }
  closedir(dir);
  return count;
}

int ProcessMetrics::GetOpenFdSoftLimit() const {
  // shortcut: only the calling process.  Another process's RLIMIT_NOFILE is
  // its process.max-file-descriptor rctl, readable with getrctl(2) on a
  // grabbed process (libproc); add that when a caller asks for one.
  if (process_ != getpid()) {
    NOTIMPLEMENTED();
    return -1;
  }
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) != 0) {
    return -1;
  }
  return static_cast<int>(limit.rlim_cur);
}

int ProcessMetrics::GetIdleWakeupsPerSecond() {
  NOTIMPLEMENTED();
  return 0;
}

bool GetSystemDiskInfo(SystemDiskInfo* diskinfo) {
  NOTIMPLEMENTED();
  return false;
}

bool GetVmStatInfo(VmStatInfo* vmstat) {
  NOTIMPLEMENTED();
  return false;
}

SystemDiskInfo::SystemDiskInfo() {
  reads = 0;
  reads_merged = 0;
  sectors_read = 0;
  read_time = 0;
  writes = 0;
  writes_merged = 0;
  sectors_written = 0;
  write_time = 0;
  io = 0;
  io_time = 0;
  weighted_io_time = 0;
}

SystemDiskInfo::SystemDiskInfo(const SystemDiskInfo&) = default;

SystemDiskInfo& SystemDiskInfo::operator=(const SystemDiskInfo&) = default;

}  // namespace base
