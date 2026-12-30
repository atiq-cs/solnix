// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "sandbox/policy/solaris/solaris_sandbox.h"

#include <errno.h>
#include <fcntl.h>
#include <priv.h>
#include <procfs.h>
#include <string.h>
#include <sys/procset.h>
#include <sys/resource.h>
#include <sys/secflags.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <unistd.h>

namespace sandbox {
namespace solaris {

namespace {

// The policy table.  Each list names the privileges a process type keeps;
// the basic set (ppriv -l basic) is file_link_any file_read file_write
// net_access proc_exec proc_fork proc_info proc_secflags proc_session, and a
// type loses every one it doesn't list.
//
// Note that a renderer, a utility and the GPU process keep nothing: they
// reach files only through descriptors the browser sends.  The GPU process
// initializes GL before it engages the sandbox, so Mesa has loaded its
// drivers, read drirc and opened the DRM node and its shader cache's index by
// then; after the drop it compiles into Chromium's GPU cache, which
// EGL_ANDROID_blob_cache routes over IPC (measured: no file opens).  The
// network service keeps the network and its profile files.
//
// The audio service keeps file_read and file_write for PulseAudio (which
// pipewire-pulse serves): illumos checks read and write access to a Unix
// socket's file on connect(), so reaching $XDG_RUNTIME_DIR/pulse/native takes
// both, and libpulse reads its client.conf and cookie.  It needs no
// net_access, which illumos checks only for TCP, UDP, SCTP and SDP sockets.
constexpr const char* kNone[] = {nullptr};
constexpr const char* kNetwork[] = {PRIV_NET_ACCESS, PRIV_FILE_READ,
                                    PRIV_FILE_WRITE, nullptr};
constexpr const char* kAudio[] = {PRIV_FILE_READ, PRIV_FILE_WRITE, nullptr};

// Linux gives renderers and GPU 16-64 GB by physical memory; 16 GB is its
// floor for those types.
constexpr uint64_t kDataSize = uint64_t{1} << 34;
constexpr uint64_t kFds = 8192;

constexpr Profile kProfiles[] = {
    {"renderer", kNone, kDataSize, kFds},
    {"gpu", kNone, kDataSize, kFds},
    {"network", kNetwork, kDataSize, kFds},
    {"audio", kAudio, kDataSize, kFds},
    {"utility", kNone, kDataSize, kFds},
};

// Note that forbidnullmap is left out: the kernel starts a PIE's brk heap at
// PAGESIZE (exec/elf/elf.c), inside the 64 KB forbidnullmap refuses, so every
// brk fails and malloc returns NULL in Chromium's PIE binaries (measured).  It
// goes back in when the kernel places a PIE's break above that range.
constexpr secflagset_t kSecflags = (secflagset_t{1} << PROC_SEC_ASLR) |
                                   (secflagset_t{1} << PROC_SEC_NOEXECSTACK);

// Adds the security flags to the process's `which` set.  illumos's wrapper
// returns the error number itself rather than setting errno.
int AddSecflags(psecflagwhich_t which) {
  secflagdelta_t delta;
  memset(&delta, 0, sizeof(delta));
  delta.psd_add = kSecflags;
  int r = psecflags(P_PID, P_MYID, which, &delta);
  if (r == -1)
    return errno;
  return r;
}

// Lowers both the soft and the hard limit of `resource` to `value`, keeping
// a lower existing limit as it is.
bool LowerLimit(int resource, uint64_t value, std::string* error) {
  struct rlimit rl;
  if (getrlimit(resource, &rl) != 0) {
    *error = "getrlimit: " + std::string(strerror(errno));
    return false;
  }
  if (rl.rlim_max == RLIM_INFINITY || rl.rlim_max > value)
    rl.rlim_max = value;
  if (rl.rlim_cur == RLIM_INFINITY || rl.rlim_cur > rl.rlim_max)
    rl.rlim_cur = rl.rlim_max;
  if (setrlimit(resource, &rl) != 0) {
    *error = "setrlimit: " + std::string(strerror(errno));
    return false;
  }
  return true;
}

// Locks the security flags on: the lower set is the floor the process can't
// clear.  Then checks /proc/self/secflags, which also proves the exec'd image
// runs with them (PrepareChildForExec() set them inheritable).
bool LockSecflags(std::string* error) {
  int r = AddSecflags(PSF_LOWER);
  if (r != 0) {
    *error = "psecflags(lower): " + std::string(strerror(r));
    return false;
  }
  prsecflags_t sf;
  int fd = open("/proc/self/secflags", O_RDONLY);
  ssize_t n = fd < 0 ? -1 : pread(fd, &sf, sizeof(sf), 0);
  if (fd >= 0)
    close(fd);
  if (n != static_cast<ssize_t>(sizeof(sf))) {
    *error = "read /proc/self/secflags failed";
    return false;
  }
  if ((sf.pr_effective & kSecflags) != kSecflags ||
      (sf.pr_lower & kSecflags) != kSecflags) {
    *error =
        "secflags not in effect (child not exec'd after "
        "PrepareChildForExec?)";
    return false;
  }
  return true;
}

// Shrinks P, I and L to `keep`, then reads all four sets back: P, I and L
// must equal `keep`, and E (which follows P) must be inside it.
bool DropPrivileges(const char* const* keep, std::string* error) {
  priv_set_t* want = priv_allocset();
  priv_set_t* got = priv_allocset();
  if (!want || !got) {
    *error = "priv_allocset failed";
    return false;
  }
  priv_emptyset(want);
  bool ok = true;
  for (const char* const* p = keep; *p && ok; p++) {
    if (priv_addset(want, *p) != 0) {
      *error = std::string("unknown privilege ") + *p;
      ok = false;
    }
  }
  const priv_ptype_t sets[] = {PRIV_PERMITTED, PRIV_INHERITABLE, PRIV_LIMIT};
  for (priv_ptype_t set : sets) {
    if (ok && setppriv(PRIV_SET, set, want) != 0) {
      *error = std::string("setppriv(") + set + "): " + strerror(errno);
      ok = false;
    }
  }
  for (priv_ptype_t set : sets) {
    if (ok && (getppriv(set, got) != 0 || !priv_isequalset(got, want))) {
      *error = std::string("privilege set ") + set + " not as set";
      ok = false;
    }
  }
  if (ok && (getppriv(PRIV_EFFECTIVE, got) != 0 || !priv_issubset(got, want))) {
    *error = "effective privileges exceed the profile";
    ok = false;
  }
  priv_freeset(want);
  priv_freeset(got);
  return ok;
}

}  // namespace

const Profile* FindProfile(const char* name) {
  for (const Profile& p : kProfiles) {
    if (strcmp(p.name, name) == 0)
      return &p;
  }
  return nullptr;
}

int PrepareChildForExec() {
  if (setsid() == -1)
    return errno;
  return AddSecflags(PSF_INHERIT);
}

bool EngageSandbox(const Profile& profile, std::string* error) {
  // The order matters: rlimits and the secflags floor before the drop, since
  // the drop takes proc_secflags away.
  if (!LowerLimit(RLIMIT_DATA, profile.max_data_size, error) ||
      !LowerLimit(RLIMIT_NOFILE, profile.max_fds, error)) {
    return false;
  }
  if (!LockSecflags(error))
    return false;
  return DropPrivileges(profile.privileges, error);
}

int BrokerOpen(int sock, const char* path) {
  size_t len = strlen(path);
  if (send(sock, path, len, 0) != static_cast<ssize_t>(len))
    return -1;

  // The reply is one int, the browser's errno (0 on success), with the
  // descriptor attached when it is 0.
  int reply = 0;
  struct iovec iov = {&reply, sizeof(reply)};
  alignas(struct cmsghdr) char control[CMSG_SPACE(sizeof(int))];
  struct msghdr msg;
  memset(&msg, 0, sizeof(msg));
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control;
  msg.msg_controllen = sizeof(control);
  if (recvmsg(sock, &msg, 0) != static_cast<ssize_t>(sizeof(reply)))
    return -1;
  if (reply != 0) {
    errno = reply;
    return -1;
  }
  struct cmsghdr* cmsg = CMSG_FIRSTHDR(&msg);
  if (!cmsg || cmsg->cmsg_level != SOL_SOCKET ||
      cmsg->cmsg_type != SCM_RIGHTS) {
    errno = EPROTO;
    return -1;
  }
  int fd;
  memcpy(&fd, CMSG_DATA(cmsg), sizeof(fd));
  return fd;
}

bool BrokerServeOne(int sock, const char* const* allowed) {
  char path[1024];
  ssize_t n = recv(sock, path, sizeof(path) - 1, 0);
  if (n <= 0)
    return false;
  path[n] = '\0';

  int reply = EACCES;
  int fd = -1;
  for (const char* const* a = allowed; *a; a++) {
    if (strcmp(*a, path) == 0) {
      fd = open(path, O_RDONLY | O_CLOEXEC);
      reply = fd < 0 ? errno : 0;
      break;
    }
  }

  struct iovec iov = {&reply, sizeof(reply)};
  alignas(struct cmsghdr) char control[CMSG_SPACE(sizeof(int))];
  struct msghdr msg;
  memset(&msg, 0, sizeof(msg));
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  if (fd >= 0) {
    msg.msg_control = control;
    msg.msg_controllen = sizeof(control);
    struct cmsghdr* cmsg = CMSG_FIRSTHDR(&msg);
    cmsg->cmsg_level = SOL_SOCKET;
    cmsg->cmsg_type = SCM_RIGHTS;
    cmsg->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(cmsg), &fd, sizeof(fd));
  }
  bool sent = sendmsg(sock, &msg, 0) == static_cast<ssize_t>(sizeof(reply));
  if (fd >= 0)
    close(fd);
  return sent;
}

}  // namespace solaris
}  // namespace sandbox
