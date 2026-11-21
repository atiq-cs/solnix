// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: a thread's CPU time is its LWP's user plus system time, from
// /proc/self/lwp/<lwpid>/lwpstatus (proc(5)), where Linux reads
// /proc/<tid>/stat.  A thread id here is the LWP id (pthread_t).

#include <fcntl.h>
#include <procfs.h>
#include <unistd.h>

#include <optional>
#include <string>

#include "base/posix/eintr_wrapper.h"
#include "base/strings/string_number_conversions.h"
#include "base/threading/platform_thread_metrics.h"
#include "base/time/time.h"
#include "base/trace_event/trace_event.h"

namespace base {

std::optional<TimeDelta> PlatformThreadMetrics::GetCumulativeCPUUsage() {
  TRACE_EVENT("base", "Thread::GetCumulativeCPUUsage");
  const std::string path =
      "/proc/self/lwp/" + NumberToString(tid_.raw()) + "/lwpstatus";
  const int fd = HANDLE_EINTR(open(path.c_str(), O_RDONLY));
  if (fd < 0) {
    return std::nullopt;
  }
  lwpstatus_t status;
  const ssize_t n = HANDLE_EINTR(read(fd, &status, sizeof(status)));
  IGNORE_EINTR(close(fd));
  if (n != static_cast<ssize_t>(sizeof(status))) {
    return std::nullopt;
  }
  return TimeDelta::FromTimeSpec(status.pr_utime) +
         TimeDelta::FromTimeSpec(status.pr_stime);
}

}  // namespace base
