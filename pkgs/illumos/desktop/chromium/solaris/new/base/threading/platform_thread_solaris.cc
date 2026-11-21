// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: thread types become the user priority of the calling LWP in its
// scheduling class (TS, IA, FSS or FX), set with priocntl(2).  Unlike
// setpriority(2), which is per process on illumos, this changes one thread.
// The nice values are Linux's; the nice <-> user priority conversion is the
// one the TS class uses (ts.c: nice = NZERO - NZERO * upri / maxupri).
// Lowering a thread and returning it to the default need no privilege;
// raising above the default needs PRIV_PROC_PRIOCNTL.  Realtime audio, as on
// Linux, is SCHED_RR (the RT class) at priority 8 when the process may use it,
// else the nice value.

#include <limits.h>
#include <pthread.h>
#include <priv.h>
#include <sched.h>
#include <string.h>
#include <sys/priocntl.h>

// The class headers need <sys/priocntl.h> first.
#include <sys/fsspriocntl.h>
#include <sys/fxpriocntl.h>
#include <sys/iapriocntl.h>
#include <sys/tspriocntl.h>

#include <optional>

#include "base/threading/platform_thread.h"
#include "base/threading/platform_thread_internal_posix.h"

namespace base {
namespace internal {

namespace {

// Every class we adjust keys its user priority and its limit alike.
static_assert(TS_KY_UPRI == IA_KY_UPRI && TS_KY_UPRI == FSS_KY_UPRI &&
              TS_KY_UPRI == FX_KY_UPRI);
static_assert(TS_KY_UPRILIM == IA_KY_UPRILIM &&
              TS_KY_UPRILIM == FSS_KY_UPRILIM &&
              TS_KY_UPRILIM == FX_KY_UPRILIM);

// Linux's realtime-audio priority (PlatformThreadLinux::kRealTimeAudioPrio).
constexpr struct sched_param kRealTimeAudioPrio = {8};

struct LwpClass {
  char name[PC_CLNMSZ];
  pri_t maxupri;  // the class's configured user priority limit
};

// Looks up the scheduling class of LWP |lwp| (P_MYID for the caller).
// Returns false for classes without a user priority (RT, SYS).
bool GetLwpClass(id_t lwp, LwpClass* out) {
  pcparms_t parms;
  parms.pc_cid = PC_CLNULL;
  if (priocntl(P_LWPID, lwp, PC_GETPARMS, reinterpret_cast<caddr_t>(&parms)) ==
      -1) {
    return false;
  }
  pcinfo_t info;
  info.pc_cid = parms.pc_cid;
  if (priocntl(P_PID, P_MYID, PC_GETCLINFO, reinterpret_cast<caddr_t>(&info)) == -1) {
    return false;
  }
  if (strcmp(info.pc_clname, "TS") != 0 && strcmp(info.pc_clname, "IA") != 0 &&
      strcmp(info.pc_clname, "FSS") != 0 && strcmp(info.pc_clname, "FX") != 0) {
    return false;
  }
  // The four classes' info structs all start with their maxupri.
  memcpy(&out->maxupri, info.pc_clinfo, sizeof(pri_t));
  strncpy(out->name, info.pc_clname, sizeof(out->name));
  return out->maxupri > 0;
}

id_t LwpOf(PlatformThreadId id) {
  return id == PlatformThread::CurrentId() ? P_MYID
                                            : static_cast<id_t>(id.raw());
}

}  // namespace

const ThreadTypeToNiceValuePairForTest kThreadTypeToNiceValueMapForTest[7] = {
    {ThreadType::kRealtimeAudio, -10}, {ThreadType::kPresentation, -8},
    {ThreadType::kDefault, 0},         {ThreadType::kUtility, 2},
    {ThreadType::kBackground, 10},
};

int ThreadTypeToNiceValue(ThreadType thread_type) {
  switch (thread_type) {
    case ThreadType::kBackground:
      return 10;
    case ThreadType::kUtility:
      return 2;
    case ThreadType::kDefault:
      return 0;
    case ThreadType::kPresentation:
    case ThreadType::kAudioProcessing:
      return -8;
    case ThreadType::kRealtimeAudio:
      return -10;
  }
  return 0;
}

int GetSolarisThreadNice(PlatformThreadId id) {
  LwpClass c;
  pri_t upri = 0;
  if (!GetLwpClass(LwpOf(id), &c) ||
      priocntl(P_LWPID, LwpOf(id), PC_GETXPARMS, c.name, TS_KY_UPRI, &upri,
               0) == -1) {
    return 0;
  }
  return -(NZERO * upri) / c.maxupri;
}

bool SetSolarisThreadNice(PlatformThreadId id, int nice_value) {
  LwpClass c;
  if (!GetLwpClass(LwpOf(id), &c)) {
    return false;
  }
  long upri = -(static_cast<long>(nice_value) * c.maxupri) / NZERO;
  if (upri > c.maxupri) {
    upri = c.maxupri;
  }
  if (upri < -c.maxupri) {
    upri = -c.maxupri;
  }
  // The class caps the user priority at the LWP's limit, which starts at 0.
  // Above the default the limit has to rise with it, and that takes
  // PRIV_PROC_PRIOCNTL; at or below it the limit stays, so the thread can
  // return to the default unprivileged.
  if (upri > 0) {
    return priocntl(P_LWPID, LwpOf(id), PC_SETXPARMS, c.name, TS_KY_UPRILIM,
                    static_cast<pri_t>(upri), TS_KY_UPRI,
                    static_cast<pri_t>(upri), 0) != -1;
  }
  return priocntl(P_LWPID, LwpOf(id), PC_SETXPARMS, c.name, TS_KY_UPRI,
                  static_cast<pri_t>(upri), 0) != -1;
}

bool CanSetThreadTypeToRealtimeAudio() {
  return priv_ineffect(PRIV_PROC_PRIOCNTL);
}

void SetCurrentThreadTypeImpl(ThreadType thread_type,
                              MessagePumpType pump_type_hint) {
  if (thread_type == ThreadType::kRealtimeAudio) {
    if (pthread_setschedparam(pthread_self(), SCHED_RR,
                              &kRealTimeAudioPrio) == 0) {
      return;
    }
  } else {
    // Leaving realtime audio: back to the time-sharing class first.
    int policy;
    struct sched_param param;
    if (pthread_getschedparam(pthread_self(), &policy, &param) == 0 &&
        policy == SCHED_RR) {
      param.sched_priority = 0;
      pthread_setschedparam(pthread_self(), SCHED_OTHER, &param);
    }
  }
  SetThreadNiceFromType(PlatformThread::CurrentId(), thread_type);
}

std::optional<ThreadType> GetCurrentEffectiveThreadTypeForPlatformForTest() {
  int policy;
  struct sched_param param;
  if (pthread_getschedparam(pthread_self(), &policy, &param) == 0 &&
      policy == SCHED_RR &&
      param.sched_priority ==
          kRealTimeAudioPrio.sched_priority) {
    return ThreadType::kRealtimeAudio;
  }
  return std::nullopt;
}

PlatformPriorityOverride SetThreadTypeOverride(
    PlatformThreadHandle thread_handle,
    ThreadType thread_type) {
  return false;
}

void RemoveThreadTypeOverride(
    PlatformThreadHandle thread_handle,
    const PlatformPriorityOverride& priority_override_handle,
    ThreadType initial_thread_type) {}

}  // namespace internal

void PlatformThreadBase::SetName(const std::string& name) {
  SetNameCommon(name);
}

}  // namespace base
