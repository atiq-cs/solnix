// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The illumos SandboxLinux, in the slot sandbox_freebsd.h and
// sandbox_openbsd.h take.  It keeps the API content/ calls (GetInstance,
// InitializeSandbox, StopThread, GetStatus, ...) and engages the policy in
// solaris_sandbox.h: privileges(7), a session per child, secflags and
// resource limits.  The child's session and inheritable secflags are set by
// the launcher between fork and exec (SolarisChildPreExec below).

#ifndef SANDBOX_POLICY_SOLARIS_SANDBOX_SOLARIS_H_
#define SANDBOX_POLICY_SOLARIS_SANDBOX_SOLARIS_H_

#include <vector>

#include "base/functional/callback.h"
#include "base/process/launch.h"
#include "sandbox/policy/export.h"
#include "sandbox/policy/linux/sandbox_seccomp_bpf_linux.h"
#include "sandbox/policy/mojom/sandbox.mojom.h"

namespace base {
template <typename T>
struct DefaultSingletonTraits;
class Thread;
}  // namespace base

namespace sandbox {
namespace policy {

class SANDBOX_POLICY_EXPORT SandboxLinux {
 public:
  // The values of these must match Linux's: content/ passes them around.
  enum LinuxSandboxIPCMethods {
    DEPRECATED_METHOD_GET_FALLBACK_FONT_FOR_CHAR = 64,
    DEPRECATED_METHOD_GET_CHILD_WITH_INODE,
    DEPRECATED_METHOD_GET_STYLE_FOR_STRIKE,
    METHOD_MAKE_SHARED_MEMORY_SEGMENT,
    DEPRECATED_METHOD_MATCH_WITH_FALLBACK,
  };

  // Linux's status bits, which chrome://sandbox and the status checks read.
  // illumos sets none of them: it has no setuid helper, namespaces or
  // seccomp.  kPrivileges is the illumos layer.
  enum Status {
    kSUID = 1 << 0,
    kPIDNS = 1 << 1,
    kNetNS = 1 << 2,
    kSeccompBPF = 1 << 3,
    kYama = 1 << 4,
    kSeccompTSYNC = 1 << 5,
    kUserNS = 1 << 6,
    kPrivileges = 1 << 16,
    kInvalid = 1 << 31,
  };

  struct Options : public SandboxSeccompBPF::Options {
    bool engage_namespace_sandbox = false;
    bool allow_threads_during_sandbox_init = false;
    bool check_for_open_directories = true;
  };

  using PreSandboxHook = base::OnceCallback<bool(Options)>;

  static SandboxLinux* GetInstance();

  SandboxLinux(const SandboxLinux&) = delete;
  SandboxLinux& operator=(const SandboxLinux&) = delete;

  // Warms up what the process needs before the drop (system info caches).  Runs
  // once; InitializeSandbox() calls it if the caller didn't.
  void PreinitializeSandbox(sandbox::mojom::Sandbox sandbox_type);

  // Runs `hook` (the per-type pre-sandbox hook, which opens what the type
  // needs), then engages the type's profile.  CHECK-fails if a sandboxed
  // type has no profile or the profile doesn't fully apply: a child must not
  // go on to run untrusted code half-sandboxed.  Returns true when the
  // process ends up as sandboxed as its type requires (including
  // --no-sandbox and unsandboxed types, which it leaves alone).
  bool InitializeSandbox(sandbox::mojom::Sandbox sandbox_type,
                         PreSandboxHook hook,
                         const Options& options);

  void StopThread(base::Thread* thread);

  // kPrivileges once the profile is engaged, else 0.
  int GetStatus();

  bool seccomp_bpf_started() const { return false; }

 private:
  friend struct base::DefaultSingletonTraits<SandboxLinux>;

  SandboxLinux();
  ~SandboxLinux();

  bool pre_initialized_ = false;
  bool initialize_sandbox_ran_ = false;
  int sandbox_status_flags_ = 0;
};

// The launcher's half: runs in the forked child, before exec, for every
// sandboxed child type.  Starts a new session and makes the security flags
// inheritable.  Async-signal-safe, as PreExecDelegate requires.
class SANDBOX_POLICY_EXPORT SolarisChildPreExec
    : public base::LaunchOptions::PreExecDelegate {
 public:
  SolarisChildPreExec() = default;
  void RunAsyncSafe() override;
};

}  // namespace policy
}  // namespace sandbox

#endif  // SANDBOX_POLICY_SOLARIS_SANDBOX_SOLARIS_H_
