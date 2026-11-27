// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "sandbox/policy/solaris/sandbox_solaris.h"

#include <unistd.h>

#include <string>

#include "base/command_line.h"
#include "base/logging.h"
#include "base/memory/singleton.h"
#include "base/system/sys_info.h"
#include "base/threading/thread.h"
#include "build/build_config.h"
#include "sandbox/policy/sandbox_type.h"
#include "sandbox/policy/solaris/solaris_sandbox.h"
#include "sandbox/policy/switches.h"

namespace sandbox {
namespace policy {

namespace {

// Maps a Chromium sandbox type to its row in the policy table
// (solaris_sandbox.cc), or nullptr for a type that has no row yet.
// NB: a sandboxed type without a row CHECK-fails at InitializeSandbox(), so
// a new type can't silently run unsandboxed.
const char* ProfileName(sandbox::mojom::Sandbox type) {
  switch (type) {
    case sandbox::mojom::Sandbox::kRenderer:
      return "renderer";
    case sandbox::mojom::Sandbox::kGpu:
      return "gpu";
    case sandbox::mojom::Sandbox::kNetwork:
      return "network";
    case sandbox::mojom::Sandbox::kAudio:
      return "audio";
    case sandbox::mojom::Sandbox::kUtility:
    case sandbox::mojom::Sandbox::kService:
    case sandbox::mojom::Sandbox::kServiceWithJit:
    case sandbox::mojom::Sandbox::kCdm:
    case sandbox::mojom::Sandbox::kPrintCompositor:
    case sandbox::mojom::Sandbox::kVideoCapture:
      return "utility";
    default:
      return nullptr;
  }
}

}  // namespace

SandboxLinux::SandboxLinux() = default;

SandboxLinux::~SandboxLinux() = default;

SandboxLinux* SandboxLinux::GetInstance() {
  SandboxLinux* instance = base::Singleton<SandboxLinux>::get();
  CHECK(instance);
  return instance;
}

void SandboxLinux::StopThread(base::Thread* thread) {
  DCHECK(thread);
  thread->Stop();
}

void SandboxLinux::PreinitializeSandbox(sandbox::mojom::Sandbox sandbox_type) {
  CHECK(!pre_initialized_);
  // These read /proc and kstats once and cache the answer, which the
  // dropped process could no longer do.
  base::SysInfo::AmountOfTotalPhysicalMemory();
  base::SysInfo::NumberOfProcessors();
  base::SysInfo::CPUModelName();
  base::SysInfo::AmountOfVirtualMemory();
  // Note that a renderer doesn't load fonts here as the BSD ports do: it keeps
  // no file_read, so it gets them over the font IPC, as on Linux.
  pre_initialized_ = true;
}

bool SandboxLinux::InitializeSandbox(sandbox::mojom::Sandbox sandbox_type,
                                     SandboxLinux::PreSandboxHook hook,
                                     const Options& options) {
  DCHECK(!initialize_sandbox_ran_);
  initialize_sandbox_ran_ = true;

  const base::CommandLine* command_line =
      base::CommandLine::ForCurrentProcess();
  if (command_line->HasSwitch(switches::kNoSandbox) ||
      IsUnsandboxedSandboxType(sandbox_type)) {
    return true;
  }

  if (!pre_initialized_)
    PreinitializeSandbox(sandbox_type);

  if (hook)
    CHECK(std::move(hook).Run(options));

  const char* name = ProfileName(sandbox_type);
  CHECK(name) << "no illumos sandbox profile for sandbox type "
              << static_cast<int>(sandbox_type);
  const solaris::Profile* profile = solaris::FindProfile(name);
  CHECK(profile) << "illumos sandbox profile " << name << " missing";

  std::string why;
  CHECK(solaris::EngageSandbox(*profile, &why))
      << "illumos sandbox (" << name << ") failed: " << why;
  sandbox_status_flags_ |= kPrivileges;
  VLOG(1) << "illumos sandbox engaged: " << name;
  return true;
}

int SandboxLinux::GetStatus() {
  return sandbox_status_flags_;
}

void SolarisChildPreExec::RunAsyncSafe() {
  int err = solaris::PrepareChildForExec();
  if (err != 0) {
    // Exit rather than exec a child that would run without its session or
    // security flags.
    RAW_LOG(ERROR, "illumos sandbox: setsid/psecflags before exec failed");
    _exit(1);
  }
}

}  // namespace policy
}  // namespace sandbox
