// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The illumos sandbox engine: the per-process-type policy table and the calls
// that apply it.  It plays the part pledge(2) and unveil(2) play on OpenBSD,
// with these illumos mechanisms:
//
//  - privileges(7): the child shrinks its permitted, inheritable and limit
//    sets to the privileges its profile keeps.  The limit set bounds every
//    later exec, so nothing gets a dropped privilege back.
//  - a new session per child (setsid(2)): without proc_session a process can
//    neither signal nor open /proc of a process in another session.
//  - security flags, secflags(7): aslr and noexecstack in the
//    inheritable set before exec (they take effect at exec), then in the
//    lower set after it, so the child can't turn them off.
//  - resource controls: process-scope rlimits (process.max-data-size, as
//    Linux's RLIMIT_DATA, and process.max-file-descriptor) with the hard
//    limit lowered too, so the child can't raise them.
//  - an fd broker: the browser opens the files a child may use and passes the
//    descriptors over a Unix socket (SCM_RIGHTS), which keeps working after
//    the drop.
//
// This file depends on libc only, so the same code serves Chromium's
// SandboxLinux (sandbox_solaris.cc) and the standalone sandbox gate.

#ifndef SANDBOX_POLICY_SOLARIS_SOLARIS_SANDBOX_H_
#define SANDBOX_POLICY_SOLARIS_SOLARIS_SANDBOX_H_

#include <stdint.h>

#include <string>

namespace sandbox {
namespace solaris {

// One row of the policy table: what a process type keeps after the drop.
// NB: the table in solaris_sandbox.cc is the only place a process type's
// policy is written down.  When illumos gains a syscall filter (stage S7),
// the per-type syscall allow-list becomes a member here.
struct Profile {
  const char* name;
  // The privileges the process keeps, a nullptr-terminated list of
  // privileges(7) names.  Everything else, basic privileges included, goes.
  const char* const* privileges;
  // process.max-data-size in bytes (RLIMIT_DATA), soft and hard.  An address
  // space cap (RLIMIT_AS) would break V8's and PartitionAlloc's reservations,
  // which is why Linux caps the data size instead.
  // NB: on illumos RLIMIT_DATA bounds only the brk heap (libc malloc), not
  // anonymous mmap (measured), so unlike Linux it doesn't bound
  // PartitionAlloc.  A heap cap that does is a stage S7 gap.
  uint64_t max_data_size;
  // process.max-file-descriptor (RLIMIT_NOFILE), soft and hard.
  uint64_t max_fds;
};

// Returns the profile called `name` ("renderer", "gpu", "network",
// "audio", "utility"), or nullptr if there is none.
const Profile* FindProfile(const char* name);

// Runs in the forked child just before it execs the new image: starts a new
// session and puts aslr and noexecstack into the inheritable
// security flags, so the exec'd image runs with them.  Async-signal-safe.
// Returns 0, or the errno of the step that failed.
int PrepareChildForExec();

// Applies `profile` to the calling process: lowers the resource limits, locks
// the security flags on, and shrinks the permitted, inheritable and limit
// privilege sets to the profile's list.  Then reads every set back and checks
// it.  Call it after the pre-sandbox hook has opened what the process needs.
// Returns false, with the failing step in `error`, if anything didn't apply;
// the caller must then not run untrusted code (Chromium CHECK-fails).
bool EngageSandbox(const Profile& profile, std::string* error);

// The fd broker, child side: asks the browser on `sock` to open `path`
// read-only.  Returns the received descriptor, or -1 with errno set (EACCES
// when the browser refused the path).
int BrokerOpen(int sock, const char* path);

// The fd broker, browser side: answers one BrokerOpen() request on `sock`.
// Opens the path only if it is exactly one of `allowed` (nullptr-terminated).
// Returns false when the peer has gone or the request was malformed.
bool BrokerServeOne(int sock, const char* const* allowed);

}  // namespace solaris
}  // namespace sandbox

#endif  // SANDBOX_POLICY_SOLARIS_SOLARIS_SANDBOX_H_
