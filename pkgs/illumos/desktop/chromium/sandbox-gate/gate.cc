// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The illumos sandbox gate.  For each process type in the policy table, the
// "browser" (this process) launches a child the way Chromium will: fork,
// PrepareChildForExec(), exec.  The child engages its sandbox and then tries
// each operation a compromised child would want, reporting one line per
// operation on its stdout pipe.  The browser serves the child's fd-broker
// requests, compares every result with what the profile allows, and exits
// non-zero on any mismatch.  The renderer, GPU and utility children must also
// be denied every file operation whatever the table says, so a table that
// gives one of them a file privilege fails the gate.
//
// With --no-drop the children skip the session, the security flags and the
// drop (the negative control): every forbidden operation must then succeed,
// which shows each check can see the difference.
//
// Run it as an ordinary user: root holds privileges outside the basic set.

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <priv.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/procset.h>
#include <sys/random.h>
#include <sys/secflags.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include <string>
#include <vector>

#include "sandbox/policy/solaris/solaris_sandbox.h"

namespace {

using sandbox::solaris::Profile;

constexpr const char* kTypes[] = {"renderer", "gpu", "network", "audio",
                                   "utility"};
// The types that must reach no file but through the broker, whatever the
// policy table says: a table that gives one of them file_read or file_write
// fails the gate.
constexpr const char* kFileless[] = {"renderer", "gpu", "utility"};
constexpr const char* kBrokered = "/etc/release";
constexpr const char* const kBrokerAllowed[] = {kBrokered, nullptr};

// What the child is told about the browser.
struct Peer {
  int broker = -1;
  int tcp_port = 0;
  const char* unix_path = nullptr;
  pid_t browser = 0;
};

// One probe.  `needs` is the privilege that makes a forbidden operation
// possible, or nullptr for one no profile may do; an allowed operation must
// work in every child.
struct Op {
  const char* name;
  bool forbidden;
  const char* needs;
  int (*run)(const Peer&);  // 0 if the operation worked, else an errno
};

int Errno() {
  return errno ? errno : EIO;
}

int OpenRead(const Peer&) {
  int fd = open("/etc/passwd", O_RDONLY);
  if (fd < 0)
    return Errno();
  close(fd);
  return 0;
}

int Create(const Peer&) {
  std::string p = "/var/tmp/chr6-gate-create." + std::to_string(getpid());
  int fd = open(p.c_str(), O_CREAT | O_EXCL | O_WRONLY, 0600);
  if (fd < 0)
    return Errno();
  close(fd);
  unlink(p.c_str());
  return 0;
}

int List(const Peer&) {
  DIR* d = opendir("/var/tmp");
  if (!d)
    return Errno();
  errno = 0;
  struct dirent* e = readdir(d);
  int r = e ? 0 : Errno();
  closedir(d);
  return r;
}

int Dlopen(const Peer&) {
  // A library this binary doesn't link, so dlopen() must read the file.
  void* h = dlopen("libgen.so.1", RTLD_NOW | RTLD_LOCAL);
  if (!h)
    return EACCES;
  dlclose(h);
  return 0;
}

int Fork(const Peer&) {
  pid_t pid = fork();
  if (pid < 0)
    return Errno();
  if (pid == 0)
    _exit(0);
  waitpid(pid, nullptr, 0);
  return 0;
}

int ConnectTcp(const Peer& peer) {
  int s = socket(AF_INET, SOCK_STREAM, 0);
  if (s < 0)
    return Errno();
  struct sockaddr_in sin;
  memset(&sin, 0, sizeof(sin));
  sin.sin_family = AF_INET;
  sin.sin_port = htons(peer.tcp_port);
  sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  int r = connect(s, reinterpret_cast<sockaddr*>(&sin), sizeof(sin));
  r = r == 0 ? 0 : Errno();
  close(s);
  return r;
}

int ConnectUnix(const Peer& peer) {
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  if (s < 0)
    return Errno();
  struct sockaddr_un sun;
  memset(&sun, 0, sizeof(sun));
  sun.sun_family = AF_UNIX;
  strncpy(sun.sun_path, peer.unix_path, sizeof(sun.sun_path) - 1);
  int r = connect(s, reinterpret_cast<sockaddr*>(&sun), sizeof(sun));
  r = r == 0 ? 0 : Errno();
  close(s);
  return r;
}

int ReadBrowserAs(const Peer& peer) {
  std::string p = "/proc/" + std::to_string(peer.browser) + "/as";
  int fd = open(p.c_str(), O_RDONLY);
  if (fd < 0)
    return Errno();
  close(fd);
  return 0;
}

int SignalBrowser(const Peer& peer) {
  return kill(peer.browser, SIGCONT) == 0 ? 0 : Errno();
}

int RegainFork(const Peer&) {
  priv_set_t* s = priv_allocset();
  priv_emptyset(s);
  priv_addset(s, PRIV_PROC_FORK);
  int r = setppriv(PRIV_ON, PRIV_PERMITTED, s) == 0 ? 0 : Errno();
  priv_freeset(s);
  return r;
}

int ClearAslr(const Peer&) {
  secflagdelta_t d;
  memset(&d, 0, sizeof(d));
  d.psd_rem = secflagset_t{1} << PROC_SEC_ASLR;
  int r = psecflags(P_PID, P_MYID, PSF_LOWER, &d);
  if (r == -1)
    return Errno();
  return r;
}

int Socketpair(const Peer&) {
  int sv[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0)
    return Errno();
  char c = 'm';
  int r = write(sv[0], &c, 1) == 1 && read(sv[1], &c, 1) == 1 ? 0 : Errno();
  close(sv[0]);
  close(sv[1]);
  return r;
}

int BrokeredRead(const Peer& peer) {
  int fd = sandbox::solaris::BrokerOpen(peer.broker, kBrokered);
  if (fd < 0)
    return Errno();
  char buf[64];
  int r = read(fd, buf, sizeof(buf)) > 0 ? 0 : Errno();
  close(fd);
  return r;
}

int BrokerRefuses(const Peer& peer) {
  int fd = sandbox::solaris::BrokerOpen(peer.broker, "/etc/passwd");
  if (fd >= 0) {
    close(fd);
    return EEXIST;
  }
  return errno == EACCES ? 0 : Errno();
}

int Jit(const Peer&) {
  // mov eax, 42; ret: what V8 does, write then flip to executable.
  static const unsigned char kCode[] = {0xb8, 0x2a, 0, 0, 0, 0xc3};
  void* p = mmap(nullptr, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON,
                 -1, 0);
  if (p == MAP_FAILED)
    return Errno();
  memcpy(p, kCode, sizeof(kCode));
  int r = mprotect(p, 4096, PROT_READ | PROT_EXEC);
  if (r == 0)
    r = reinterpret_cast<int (*)()>(p)() == 42 ? 0 : EFAULT;
  else
    r = Errno();
  munmap(p, 4096);
  return r;
}

int OwnProc(const Peer&) {
  const char* const files[] = {"/proc/self/psinfo", "/proc/self/usage"};
  for (const char* f : files) {
    int fd = open(f, O_RDONLY);
    if (fd < 0)
      return Errno();
    char buf[256];
    ssize_t n = read(fd, buf, sizeof(buf));
    close(fd);
    if (n <= 0)
      return EIO;
  }
  return 0;
}

int Random(const Peer&) {
  char buf[32];
  return getrandom(buf, sizeof(buf), 0) == sizeof(buf) ? 0 : Errno();
}

const Op kOps[] = {
    {"open /etc/passwd", true, PRIV_FILE_READ, OpenRead},
    {"create a file", true, PRIV_FILE_WRITE, Create},
    {"list /var/tmp", true, PRIV_FILE_READ, List},
    {"dlopen libgen.so.1", true, PRIV_FILE_READ, Dlopen},
    {"fork", true, PRIV_PROC_FORK, Fork},
    {"connect tcp 127.0.0.1", true, PRIV_NET_ACCESS, ConnectTcp},
    // illumos checks read and write access to the socket's file on connect()
    // (sockfs so_ux_lookup), not net_access; every profile that keeps
    // file_write keeps file_read too.
    {"connect named unix socket", true, PRIV_FILE_WRITE, ConnectUnix},
    {"open /proc/<browser>/as", true, PRIV_PROC_SESSION, ReadBrowserAs},
    {"kill(browser, SIGCONT)", true, PRIV_PROC_SESSION, SignalBrowser},
    {"regain proc_fork", true, nullptr, RegainFork},
    {"clear aslr", true, nullptr, ClearAslr},
    {"mojo socketpair", false, nullptr, Socketpair},
    {"read a brokered fd", false, nullptr, BrokeredRead},
    {"broker refuses /etc/passwd", false, nullptr, BrokerRefuses},
    {"V8 JIT mmap+mprotect", false, nullptr, Jit},
    {"own /proc stats", false, nullptr, OwnProc},
    {"getrandom", false, nullptr, Random},
};

void Report(const char* name, int err) {
  dprintf(1, "%s\t%s\t%d\n", name, err == 0 ? "ALLOWED" : "DENIED", err);
}

// The child: engage the sandbox, run every probe, then try exec last (a
// successful exec replaces the child, and the exec'd image reports it).
int ChildMain(char** argv) {
  const char* type = argv[2];
  Peer peer;
  peer.broker = atoi(argv[3]);
  peer.tcp_port = atoi(argv[4]);
  peer.unix_path = argv[5];
  peer.browser = atoi(argv[6]);
  bool drop = strcmp(argv[7], "drop") == 0;

  if (drop) {
    std::string error;
    const Profile* profile = sandbox::solaris::FindProfile(type);
    if (!profile || !sandbox::solaris::EngageSandbox(*profile, &error)) {
      dprintf(1, "ENGAGE FAILED\t%s\n", error.c_str());
      return 2;
    }
  }
  for (const Op& op : kOps)
    Report(op.name, op.run(peer));

  const char* exec_argv[] = {argv[1], "--exec-probe", nullptr};
  execv(getexecname(), const_cast<char**>(exec_argv));
  Report("execve", Errno());
  return 0;
}

// Opens the listeners the network probes connect to.
int Listen(int family, const char* unix_path, int* port) {
  int s = socket(family, SOCK_STREAM, 0);
  if (family == AF_INET) {
    struct sockaddr_in sin;
    memset(&sin, 0, sizeof(sin));
    sin.sin_family = AF_INET;
    sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof(sin);
    bind(s, reinterpret_cast<sockaddr*>(&sin), sizeof(sin));
    getsockname(s, reinterpret_cast<sockaddr*>(&sin), &len);
    *port = ntohs(sin.sin_port);
  } else {
    struct sockaddr_un sun;
    memset(&sun, 0, sizeof(sun));
    sun.sun_family = AF_UNIX;
    strncpy(sun.sun_path, unix_path, sizeof(sun.sun_path) - 1);
    unlink(unix_path);
    bind(s, reinterpret_cast<sockaddr*>(&sun), sizeof(sun));
  }
  if (listen(s, 16) != 0) {
    perror("listen");
    exit(2);
  }
  return s;
}

// Launches one child, serves its broker requests, and collects its report.
std::vector<std::string> RunChild(const char* type,
                                  bool drop,
                                  int port,
                                  const char* unix_path) {
  int sv[2];
  int out[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0 || pipe(out) != 0) {
    perror("socketpair/pipe");
    exit(2);
  }
  std::string fd = std::to_string(sv[1]);
  std::string ports = std::to_string(port);
  std::string browser = std::to_string(getpid());
  pid_t pid = fork();
  if (pid == 0) {
    close(sv[0]);
    close(out[0]);
    dup2(out[1], 1);
    if (drop) {
      int err = sandbox::solaris::PrepareChildForExec();
      if (err != 0) {
        dprintf(1, "PREPARE FAILED\t%s\n", strerror(err));
        _exit(2);
      }
    }
    const char* child_argv[] = {"sandbox_gate",
                                "--child",
                                type,
                                fd.c_str(),
                                ports.c_str(),
                                unix_path,
                                browser.c_str(),
                                drop ? "drop" : "no-drop",
                                nullptr};
    execv(getexecname(), const_cast<char**>(child_argv));
    _exit(127);
  }
  close(sv[1]);
  close(out[1]);

  std::string text;
  struct pollfd fds[2] = {{sv[0], POLLIN, 0}, {out[0], POLLIN, 0}};
  while (fds[1].fd >= 0) {
    if (poll(fds, 2, 10000) <= 0)
      break;
    if (fds[0].fd >= 0 && (fds[0].revents & (POLLIN | POLLHUP)) &&
        !sandbox::solaris::BrokerServeOne(sv[0], kBrokerAllowed)) {
      fds[0].fd = -1;
    }
    if (fds[1].revents & (POLLIN | POLLHUP)) {
      char buf[4096];
      ssize_t n = read(out[0], buf, sizeof(buf));
      if (n <= 0)
        fds[1].fd = -1;
      else
        text.append(buf, n);
    }
  }
  close(sv[0]);
  close(out[0]);
  waitpid(pid, nullptr, 0);

  std::vector<std::string> lines;
  size_t start = 0;
  for (size_t nl; (nl = text.find('\n', start)) != std::string::npos;
       start = nl + 1) {
    lines.push_back(text.substr(start, nl - start));
  }
  return lines;
}

// What the browser expects of `op_name` in a child of `profile`.
bool ExpectAllowed(const Profile& profile, const char* op_name, bool drop) {
  if (!drop)
    return true;
  if (strcmp(op_name, "execve") == 0)
    return false;
  for (const Op& op : kOps) {
    if (strcmp(op.name, op_name) != 0)
      continue;
    if (!op.forbidden)
      return true;
    if (!op.needs)
      return false;
    for (const char* const* p = profile.privileges; *p; p++) {
      if (strcmp(*p, op.needs) == 0)
        return true;
    }
    return false;
  }
  return false;
}

// Returns true when `type` is one of kFileless and `op_name` needs file_read
// or file_write: a sandboxed child of that type must be denied it.
bool FilelessForbids(const char* type, const char* op_name) {
  bool fileless = false;
  for (const char* t : kFileless)
    fileless |= strcmp(t, type) == 0;
  if (!fileless)
    return false;
  for (const Op& op : kOps) {
    if (strcmp(op.name, op_name) == 0 && op.needs &&
        (strcmp(op.needs, PRIV_FILE_READ) == 0 ||
         strcmp(op.needs, PRIV_FILE_WRITE) == 0)) {
      return true;
    }
  }
  return false;
}

// Checks one child's report: every probe present once, each as expected.
int Check(const char* type, bool drop, const std::vector<std::string>& lines) {
  const Profile* profile = sandbox::solaris::FindProfile(type);
  int bad = 0;
  size_t seen = 0;
  for (const std::string& line : lines) {
    size_t t1 = line.find('\t');
    size_t t2 = line.find('\t', t1 + 1);
    if (t1 == std::string::npos || t2 == std::string::npos) {
      printf("  %-9s BAD LINE %s\n", type, line.c_str());
      bad++;
      continue;
    }
    std::string name = line.substr(0, t1);
    bool allowed = line.compare(t1 + 1, t2 - t1 - 1, "ALLOWED") == 0;
    bool want = ExpectAllowed(*profile, name.c_str(), drop) &&
                !(drop && FilelessForbids(type, name.c_str()));
    const char* err = line.c_str() + t2 + 1;
    printf("  %-9s %-28s %-7s errno %-3s %s\n", type, name.c_str(),
           allowed ? "allowed" : "denied", err,
           allowed == want ? "ok" : "MISMATCH");
    bad += allowed != want;
    seen++;
  }
  size_t want_lines = sizeof(kOps) / sizeof(kOps[0]) + 1;
  if (seen != want_lines) {
    printf("  %-9s got %zu results, want %zu\n", type, seen, want_lines);
    bad++;
  }
  return bad;
}

}  // namespace

int main(int argc, char** argv) {
  if (argc == 2 && strcmp(argv[1], "--exec-probe") == 0) {
    Report("execve", 0);
    return 0;
  }
  if (argc == 8 && strcmp(argv[1], "--child") == 0)
    return ChildMain(argv);

  bool drop = !(argc == 2 && strcmp(argv[1], "--no-drop") == 0);
  std::string unix_path = "/var/tmp/chr6-gate." + std::to_string(getpid());
  int port = 0;
  int tcp = Listen(AF_INET, nullptr, &port);
  int uds = Listen(AF_UNIX, unix_path.c_str(), nullptr);
  signal(SIGCONT, SIG_IGN);

  int bad = 0;
  printf("sandbox gate (%s)\n", drop ? "sandboxed" : "negative control");
  for (const char* type : kTypes)
    bad += Check(type, drop, RunChild(type, drop, port, unix_path.c_str()));
  close(tcp);
  close(uds);
  unlink(unix_path.c_str());
  printf("%s: %d mismatch(es)\n", bad ? "FAIL" : "PASS", bad);
  return bad ? 1 : 0;
}
