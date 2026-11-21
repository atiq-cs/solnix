// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The illumos sandbox through Chromium's own launch path: a child started by
// base::LaunchProcess() with SolarisChildPreExec engages its type through
// SandboxLinux::InitializeSandbox(), then probes what it can still do.  The
// exhaustive per-operation gate is pkgs/illumos/desktop/chromium/sandbox-gate;
// this checks that the pieces Chromium uses are wired the same way.

#include <fcntl.h>
#include <priv.h>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>

#include "base/command_line.h"
#include "base/process/launch.h"
#include "base/process/process.h"
#include "base/strings/string_number_conversions.h"
#include "base/test/multiprocess_test.h"
#include "base/test/test_timeouts.h"
#include "sandbox/policy/mojom/sandbox.mojom.h"
#include "sandbox/policy/sandbox.h"
#include "sandbox/policy/switches.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "testing/multiprocess_func_list.h"

namespace sandbox {
namespace policy {
namespace {

constexpr char kParentPid[] = "solaris-sandbox-parent";

// The child's exit code: 0 when every probe came out as the sandboxed
// renderer must, else the number of the first probe that didn't.
int RendererProbes(pid_t parent) {
  SandboxLinux::Options options;
  if (!SandboxLinux::GetInstance()->InitializeSandbox(
          sandbox::mojom::Sandbox::kRenderer, SandboxLinux::PreSandboxHook(),
          options)) {
    return 1;
  }
  if (!(SandboxLinux::GetInstance()->GetStatus() & SandboxLinux::kPrivileges))
    return 2;
  if (open("/etc/passwd", O_RDONLY) >= 0 || errno != EACCES)
    return 3;
  if (fork() >= 0)
    return 4;
  if (kill(parent, 0) == 0)
    return 5;
  if (getsid(0) == getsid(parent))
    return 6;
  int sv[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0)
    return 7;
  priv_set_t* s = priv_allocset();
  if (getppriv(PRIV_LIMIT, s) != 0 || !priv_isemptyset(s))
    return 8;
  return 0;
}

MULTIPROCESS_TEST_MAIN(SolarisSandboxedRenderer) {
  int parent = 0;
  base::StringToInt(
      base::CommandLine::ForCurrentProcess()->GetSwitchValueASCII(kParentPid),
      &parent);
  return RendererProbes(parent);
}

// The negative control: the same child, launched without the pre-exec
// delegate and with --no-sandbox, must be able to do what the sandboxed one
// can't.
MULTIPROCESS_TEST_MAIN(SolarisUnsandboxedRenderer) {
  SandboxLinux::Options options;
  SandboxLinux::GetInstance()->InitializeSandbox(
      sandbox::mojom::Sandbox::kRenderer, SandboxLinux::PreSandboxHook(),
      options);
  if (SandboxLinux::GetInstance()->GetStatus() & SandboxLinux::kPrivileges)
    return 2;
  int fd = open("/etc/passwd", O_RDONLY);
  if (fd < 0)
    return 3;
  close(fd);
  return 0;
}

int RunChild(const char* main, bool sandboxed) {
  base::CommandLine cl = base::GetMultiProcessTestChildBaseCommandLine();
  cl.AppendSwitchASCII(kParentPid, base::NumberToString(getpid()));
  base::LaunchOptions options;
  SolarisChildPreExec pre_exec;
  if (sandboxed)
    options.pre_exec_delegate = &pre_exec;
  else
    cl.AppendSwitch(switches::kNoSandbox);
  base::Process child = base::SpawnMultiProcessTestChild(main, cl, options);
  int code = -1;
  EXPECT_TRUE(base::WaitForMultiprocessTestChildExit(
      child, TestTimeouts::action_timeout(), &code));
  return code;
}

TEST(SolarisSandboxTest, RendererIsConfined) {
  if (geteuid() == 0)
    GTEST_SKIP() << "root holds privileges outside the basic set";
  EXPECT_EQ(0, RunChild("SolarisSandboxedRenderer", true));
}

TEST(SolarisSandboxTest, NoSandboxLeavesRendererAlone) {
  EXPECT_EQ(0, RunChild("SolarisUnsandboxedRenderer", false));
}

}  // namespace
}  // namespace policy
}  // namespace sandbox
