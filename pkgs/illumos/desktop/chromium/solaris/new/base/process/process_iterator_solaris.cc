// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: walks /proc as Linux does, but reads each process from its binary
// psinfo_t (proc(5)) rather than Linux's /proc/<pid>/stat text.  The argument
// list comes from pr_psargs, which the kernel truncates to PRARGSZ (80) bytes
// and joins with spaces; it is the same view ps(1) gives, and it is enough
// for ProcessFilter and NamedProcessIterator, which match on the executable.

#include "base/process/process_iterator.h"

#include <fcntl.h>
#include <procfs.h>
#include <unistd.h>

#include <cstring>
#include <string>

#include "base/files/file_path.h"
#include "base/files/scoped_file.h"
#include "base/logging.h"
#include "base/posix/eintr_wrapper.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_split.h"
#include "base/strings/stringprintf.h"
#include "base/threading/thread_restrictions.h"

namespace base {

class ScopedAllowBlockingForProc : public ScopedAllowBlocking {};

namespace {

// Reads /proc/<pid>/psinfo.  Returns false if the process went away.
bool ReadPsinfo(ProcessId pid, psinfo_t* info) {
  const std::string path = StringPrintf("/proc/%d/psinfo", pid);
  ScopedFD fd(HANDLE_EINTR(open(path.c_str(), O_RDONLY | O_CLOEXEC)));
  if (!fd.is_valid()) {
    return false;
  }
  return HANDLE_EINTR(pread(fd.get(), info, sizeof(*info), 0)) ==
         static_cast<ssize_t>(sizeof(*info));
}

}  // namespace

ProcessIterator::ProcessIterator(const ProcessFilter* filter)
    : procfs_dir_(opendir("/proc")), filter_(filter) {
  if (!procfs_dir_) {
    PLOG(ERROR) << "opendir /proc";
  }
}

ProcessIterator::~ProcessIterator() = default;

bool ProcessIterator::CheckForNextProcess() {
  if (!procfs_dir_) {
    return false;
  }
  ScopedAllowBlockingForProc allow_blocking;

  // Step 1: the next /proc entry that names a live, non-zombie process.
  // Zombies (no LWPs left) are skipped, as on Linux, where their stat reads
  // as 'Z' and the caller would see a process that no longer runs.
  ProcessId pid = 0;
  psinfo_t info;
  while (true) {
    dirent* const slot = readdir(procfs_dir_.get());
    if (!slot) {
      return false;
    }
    int value = 0;
    if (!StringToInt(slot->d_name, &value) || value <= 0) {
      continue;
    }
    pid = value;
    if (ReadPsinfo(pid, &info) && info.pr_nlwp > 0) {
      break;
    }
  }

  // Step 2: fill the entry.  pr_fname is the executable's base name, at most
  // PRFNSZ - 1 characters; the full path comes from the a.out link when it
  // is readable (it is not for other users' processes).
  entry_.pid_ = pid;
  entry_.ppid_ = info.pr_ppid;
  entry_.gid_ = info.pr_pgid;
  info.pr_psargs[PRARGSZ - 1] = '\0';
  entry_.cmd_line_args_ = SplitString(info.pr_psargs, " ", KEEP_WHITESPACE,
                                      SPLIT_WANT_NONEMPTY);
  const FilePath exe = GetProcessExecutablePath(pid);
  if (!exe.empty()) {
    entry_.exe_file_ = exe.BaseName().value();
  } else {
    info.pr_fname[PRFNSZ - 1] = '\0';
    entry_.exe_file_ = info.pr_fname;
  }
  return true;
}

bool NamedProcessIterator::IncludeEntry() {
  if (executable_name_ != entry().exe_file()) {
    return false;
  }
  return ProcessIterator::IncludeEntry();
}

}  // namespace base
