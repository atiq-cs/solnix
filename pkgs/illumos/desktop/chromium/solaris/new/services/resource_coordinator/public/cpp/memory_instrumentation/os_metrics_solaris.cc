// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: a process's memory footprint from the binary /proc/<pid>/psinfo, in
// the slot os_metrics_bsd.cc's sysctl(KERN_PROC) takes.  Like the BSD file it
// reports the resident set only: no anonymous/file split and no swap figure.

#include <fcntl.h>
#include <procfs.h>
#include <unistd.h>

#include <string>
#include <vector>

#include "base/notimplemented.h"
#include "base/posix/eintr_wrapper.h"
#include "base/process/process_handle.h"
#include "base/strings/stringprintf.h"
#include "services/resource_coordinator/public/cpp/memory_instrumentation/os_metrics.h"

namespace memory_instrumentation {

// static
bool OSMetrics::FillOSMemoryDump(base::ProcessId pid,
                                 const MemDumpFlagSet& flags,
                                 mojom::RawOSMemDump* dump) {
  // Read the whole psinfo_t; a short read means the process is gone.
  const base::ProcessId target =
      pid == base::kNullProcessId ? base::GetCurrentProcId() : pid;
  const std::string path = base::StringPrintf("/proc/%d/psinfo", target);
  const int fd = HANDLE_EINTR(open(path.c_str(), O_RDONLY | O_CLOEXEC));
  if (fd < 0) {
    return false;
  }
  psinfo_t info;
  const ssize_t n = HANDLE_EINTR(read(fd, &info, sizeof(info)));
  IGNORE_EINTR(close(fd));
  if (n != static_cast<ssize_t>(sizeof(info))) {
    return false;
  }

  // pr_rssize is in kilobytes.
  dump->resident_set_kb = static_cast<uint32_t>(info.pr_rssize);
  dump->platform_private_footprint->rss_anon_bytes =
      static_cast<uint64_t>(info.pr_rssize) * 1024;
  dump->platform_private_footprint->vm_swap_bytes = 0;
  return true;
}

// static
std::vector<mojom::VmRegionPtr> OSMetrics::GetProcessMemoryMaps(
    base::ProcessId) {
  NOTIMPLEMENTED();
  return std::vector<mojom::VmRegionPtr>();
}

}  // namespace memory_instrumentation
