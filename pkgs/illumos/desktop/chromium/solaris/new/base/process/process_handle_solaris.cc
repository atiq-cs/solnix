// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: process handle queries through /proc/<pid>/psinfo and the
// /proc/<pid>/path/a.out link (proc(5)), where Linux reads /proc/<pid>/stat
// and /proc/<pid>/exe and the BSDs use sysctl(KERN_PROC).

#include "base/process/process_handle.h"

#include <fcntl.h>
#include <procfs.h>
#include <unistd.h>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/files/scoped_file.h"
#include "base/posix/eintr_wrapper.h"
#include "base/strings/stringprintf.h"

namespace base {

ProcessId GetParentProcessId(ProcessHandle process) {
  const std::string path = StringPrintf("/proc/%d/psinfo", process);
  ScopedFD fd(HANDLE_EINTR(open(path.c_str(), O_RDONLY | O_CLOEXEC)));
  if (!fd.is_valid()) {
    return -1;
  }
  psinfo_t info;
  if (HANDLE_EINTR(pread(fd.get(), &info, sizeof(info), 0)) !=
      static_cast<ssize_t>(sizeof(info))) {
    return -1;
  }
  return info.pr_ppid;
}

FilePath GetProcessExecutablePath(ProcessHandle process) {
  FilePath path;
  if (!ReadSymbolicLink(FilePath(StringPrintf("/proc/%d/path/a.out", process)),
                        &path)) {
    return FilePath();
  }
  return path;
}

}  // namespace base
