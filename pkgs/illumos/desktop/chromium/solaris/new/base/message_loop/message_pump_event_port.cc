// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "base/message_loop/message_pump_event_port.h"

#include <errno.h>
#include <poll.h>
#include <port.h>
#include <time.h>

#include <algorithm>
#include <array>
#include <utility>

#include "base/check_op.h"
#include "base/logging.h"
#include "base/message_loop/message_pump_wakeup_counter.h"
#include "base/numerics/safe_conversions.h"
#include "base/posix/eintr_wrapper.h"

namespace base {

namespace {

// The user-event payload ScheduleWork() sends, told apart from fd events by
// its source anyway.
constexpr int kWakeupEvent = 1;

// Events read from the port per port_getn() call.
constexpr size_t kMaxEvents = 16;

// The poll(2) events a controller's watch mode asks for.
int PollEventsFor(int mode) {
  int events = 0;
  if (mode & WatchableIOMessagePumpPosix::WATCH_READ) {
    events |= POLLIN;
  }
  if (mode & WatchableIOMessagePumpPosix::WATCH_WRITE) {
    events |= POLLOUT;
  }
  return events;
}

}  // namespace

MessagePumpEventPort::FdWatchController::FdWatchController(
    const Location& from_here)
    : FdWatchControllerInterface(from_here) {}

MessagePumpEventPort::FdWatchController::~FdWatchController() {
  CHECK(StopWatchingFileDescriptor());
  if (was_destroyed_) {
    *was_destroyed_ = true;
  }
}

bool MessagePumpEventPort::FdWatchController::StopWatchingFileDescriptor() {
  if (!pump_) {
    Reset();
    return true;
  }
  return pump_->StopWatching(this);
}

void MessagePumpEventPort::FdWatchController::Reset() {
  pump_ = nullptr;
  watcher_ = nullptr;
  fd_ = -1;
  mode_ = 0;
  persistent_ = false;
}

MessagePumpEventPort::MessagePumpEventPort() {
  port_.reset(port_create());
  PCHECK(port_.is_valid()) << "port_create";
}

MessagePumpEventPort::~MessagePumpEventPort() {
  // Controllers that outlive the pump find pump_ null (the weak pointers die
  // with the factory) and only reset themselves.
  for (auto& [fd, entry] : entries_) {
    for (auto& controller : entry.controllers) {
      controller->Reset();
    }
  }
}

bool MessagePumpEventPort::WatchFileDescriptor(int fd,
                                               bool persistent,
                                               int mode,
                                               FdWatchController* controller,
                                               FdWatcher* watcher) {
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);
  DCHECK_GE(fd, 0);
  DCHECK(controller);
  DCHECK(watcher);
  DCHECK_NE(mode & WATCH_READ_WRITE, 0);

  if (controller->fd_ != -1 && controller->fd_ != fd) {
    DLOG(ERROR) << "Cannot use the same FdWatchController on two different FDs";
    return false;
  }

  // Watching again replaces the controller's previous interest, as on the
  // other pumps.
  if (controller->fd_ == fd && controller->pump_.get() == this) {
    RemoveController(fd, controller);
  }

  FdEntry& entry = entries_[fd];
  entry.controllers.push_back(controller);
  controller->pump_ = weak_factory_.GetWeakPtr();
  controller->watcher_ = watcher;
  controller->fd_ = fd;
  controller->mode_ = mode;
  controller->persistent_ = persistent;

  if (!Rearm(fd)) {
    RemoveController(fd, controller);
    controller->Reset();
    Rearm(fd);
    return false;
  }
  return true;
}

bool MessagePumpEventPort::StopWatching(FdWatchController* controller) {
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);
  const int fd = controller->fd_;
  controller->Reset();
  if (fd < 0) {
    return true;
  }
  RemoveController(fd, controller);
  // The fd may already be closed (callers stop watching after close too);
  // the kernel then dissociated it itself, so a refusal is not an error.
  Rearm(fd);
  return true;
}

void MessagePumpEventPort::RemoveController(int fd,
                                            FdWatchController* controller) {
  auto it = entries_.find(fd);
  if (it == entries_.end()) {
    return;
  }
  std::erase(it->second.controllers, controller);
}

bool MessagePumpEventPort::Rearm(int fd) {
  auto it = entries_.find(fd);
  if (it == entries_.end()) {
    return true;
  }
  FdEntry& entry = it->second;

  int events = 0;
  for (const auto& controller : entry.controllers) {
    events |= PollEventsFor(controller->mode_);
  }

  if (events == 0) {
    if (entry.associated) {
      // ENOENT means the kernel already dissociated it (a delivered event or
      // a closed fd).
      if (port_dissociate(port_.get(), PORT_SOURCE_FD,
                          static_cast<uintptr_t>(fd)) != 0 &&
          errno != ENOENT) {
        DPLOG(ERROR) << "port_dissociate fd " << fd;
      }
    }
    entries_.erase(it);
    return true;
  }

  // Associating an associated fd replaces its events, so this both adds and
  // updates.
  if (port_associate(port_.get(), PORT_SOURCE_FD, static_cast<uintptr_t>(fd),
                     events, nullptr) != 0) {
    DPLOG(ERROR) << "port_associate fd " << fd;
    entry.associated = false;
    return false;
  }
  entry.associated = true;
  return true;
}

void MessagePumpEventPort::Run(Delegate* delegate) {
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);
  RunState run_state(delegate);
  RunState* const previous_run_state = std::exchange(run_state_, &run_state);

  // The loop is MessagePumpEpoll::Run()'s: work, then ready IO without
  // blocking, then idle work, then sleep until IO, a wakeup or the next
  // delayed task.
  for (;;) {
    Delegate::NextWorkInfo next_work_info = delegate->DoWork();
    const bool immediate_work_available = next_work_info.is_immediate();
    if (run_state.should_quit) {
      break;
    }

    native_work_started_ = false;
    bool did_native_work = WaitForEvents(TimeDelta());
    if (run_state.should_quit) {
      break;
    }
    if (immediate_work_available || did_native_work) {
      continue;
    }

    delegate->DoIdleWork();
    if (run_state.should_quit) {
      break;
    }

    TimeDelta timeout = TimeDelta::Max();
    DCHECK(!next_work_info.delayed_run_time.is_null());
    if (!next_work_info.delayed_run_time.is_max()) {
      timeout = std::max(next_work_info.remaining_delay(), TimeDelta());
    }
    delegate->BeforeWait();
    WaitForEvents(timeout);
    if (run_state.should_quit) {
      break;
    }
  }

  run_state_ = previous_run_state;
}

void MessagePumpEventPort::Quit() {
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);
  DCHECK(run_state_) << "Quit() called outside of Run()";
  run_state_->should_quit = true;
}

void MessagePumpEventPort::ScheduleWork() {
  // One queued wakeup is enough: the pump runs DoWork() after taking it.
  if (wakeup_pending_.exchange(true, std::memory_order_acq_rel)) {
    return;
  }
  if (port_send(port_.get(), kWakeupEvent, nullptr) != 0) {
    // EAGAIN is the port's queue limit (port.max-events), which cannot be
    // reached with one wakeup queued at a time.
    wakeup_pending_.store(false, std::memory_order_release);
    DPLOG(ERROR) << "port_send";
  }
}

void MessagePumpEventPort::ScheduleDelayedWork(
    const Delegate::NextWorkInfo& next_work_info) {
  // Run() computes its timeout from DoWork()'s NextWorkInfo, and this is
  // called on the pump's own thread, before Run() sleeps again.
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);
}

bool MessagePumpEventPort::WaitForEvents(TimeDelta timeout) {
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);

  // port_getn() waits for at least *nget events; asking for one returns as
  // soon as anything is ready, with up to kMaxEvents of them.
  std::array<port_event_t, kMaxEvents> events;
  uint_t nget = 1;
  timespec ts;
  timespec* tsp = nullptr;
  if (!timeout.is_max()) {
    ts = timeout.ToTimeSpec();
    tsp = &ts;
  }
  if (port_getn(port_.get(), events.data(), kMaxEvents, &nget, tsp) != 0) {
    // ETIME can still return events (nget says how many); EINTR has none.
    if (errno != ETIME && errno != EINTR) {
      DPLOG(FATAL) << "port_getn";
    }
    if (errno == EINTR) {
      nget = 0;
    }
  }

  if (nget > 0) {
    MessagePumpWakeupCounter::GetForCurrentThread().RecordWakeup();
  }
  for (size_t i = 0; i < nget; ++i) {
    const port_event_t& event = events[i];
    if (event.portev_source == PORT_SOURCE_USER) {
      BeginNativeWorkBatch();
      wakeup_pending_.store(false, std::memory_order_release);
    } else if (event.portev_source == PORT_SOURCE_FD) {
      // portev_events is the fd's state when the kernel queued the event,
      // which can be well before now: an fd associated while writable queues
      // POLLOUT at once, and data that arrives later isn't added.  epoll
      // reports the state at wait time, and callers rely on that, so read it
      // again (poll(2) with no timeout costs one syscall per event).
      const int fd = static_cast<int>(event.portev_object);
      struct pollfd pfd = {fd, static_cast<short>(event.portev_events), 0};
      pfd.events |= POLLIN | POLLOUT;
      int revents = event.portev_events;
      if (HANDLE_EINTR(poll(&pfd, 1, 0)) >= 0) {
        revents = pfd.revents;
      }
      DispatchFdEvent(fd, revents);
    }
  }
  return nget > 0;
}

void MessagePumpEventPort::DispatchFdEvent(int fd, int revents) {
  auto it = entries_.find(fd);
  if (it == entries_.end()) {
    return;
  }
  // The kernel dissociated the fd when it delivered this event.
  it->second.associated = false;

  const bool disconnected = (revents & (POLLHUP | POLLERR | POLLNVAL)) != 0;
  const bool readable = (revents & POLLIN) != 0 || disconnected;
  const bool writable = (revents & POLLOUT) != 0 || disconnected;

  // Callbacks may stop, delete or add controllers for this fd; work on a
  // copy and check each one is still registered before calling it.  Changes
  // they make re-associate the fd at once (a nested RunLoop inside a callback
  // must see its own watch on this fd fire), and it is associated again
  // after all of them ran.
  const std::vector<raw_ptr<FdWatchController>> controllers =
      it->second.controllers;
  for (FdWatchController* controller : controllers) {
    auto current = entries_.find(fd);
    if (current == entries_.end() ||
        std::find(current->second.controllers.begin(),
                  current->second.controllers.end(),
                  controller) == current->second.controllers.end()) {
      continue;
    }
    // A one-shot watch reports one event: read when both are ready, as the
    // epoll pump does.
    const bool can_read = readable && (controller->mode_ & WATCH_READ);
    const bool can_write = writable && (controller->mode_ & WATCH_WRITE) &&
                           (controller->persistent_ || !can_read);
    if (!can_read && !can_write) {
      continue;
    }

    // A one-shot watch ends with this event.  The controller keeps its
    // watcher, as the epoll pump's does, so the callbacks below can still
    // reach it, and a StopWatchingFileDescriptor() from one of them (which
    // clears the watcher) keeps the other from running.
    if (!controller->persistent_) {
      RemoveController(fd, controller);
    }
    RunCallbacks(controller, fd, can_read, can_write);
  }

  // A hang-up with nobody left to read it would fire forever; drop the fd as
  // the epoll pump does.
  auto current = entries_.find(fd);
  if (current != entries_.end() && disconnected &&
      current->second.controllers.empty()) {
    entries_.erase(current);
    return;
  }
  Rearm(fd);
}

void MessagePumpEventPort::RunCallbacks(FdWatchController* controller,
                                        int fd,
                                        bool can_read,
                                        bool can_write) {
  BeginNativeWorkBatch();
  Delegate::ScopedDoWorkItem work_item;
  if (run_state_) {
    work_item = run_state_->delegate->BeginWorkItem();
  }
  bool destroyed = false;
  bool* previous_flag = std::exchange(controller->was_destroyed_, &destroyed);
  // Write first, as MessagePumpEpoll does when both are ready.
  if (can_write && controller->watcher_) {
    controller->watcher_->OnFileCanWriteWithoutBlocking(fd);
  }
  if (can_read && !destroyed && controller->watcher_) {
    controller->watcher_->OnFileCanReadWithoutBlocking(fd);
  }
  if (!destroyed) {
    controller->was_destroyed_ = previous_flag;
  } else if (previous_flag) {
    *previous_flag = true;
  }
}

void MessagePumpEventPort::BeginNativeWorkBatch() {
  DCHECK_CALLED_ON_VALID_THREAD(thread_checker_);
  if (!native_work_started_) {
    if (run_state_) {
      run_state_->delegate->BeginNativeWorkBeforeDoWork();
    }
    native_work_started_ = true;
  }
}

}  // namespace base
