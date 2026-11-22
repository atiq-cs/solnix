// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef BASE_MESSAGE_LOOP_MESSAGE_PUMP_EVENT_PORT_H_
#define BASE_MESSAGE_LOOP_MESSAGE_PUMP_EVENT_PORT_H_

#include <atomic>
#include <map>
#include <vector>

#include "base/base_export.h"
#include "base/files/scoped_file.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/weak_ptr.h"
#include "base/message_loop/message_pump.h"
#include "base/message_loop/watchable_io_message_pump_posix.h"
#include "base/threading/thread_checker.h"
#include "base/time/time.h"

namespace base {

// An illumos message pump built on event ports (port_create(3C)), in the slot
// MessagePumpEpoll takes on Linux and MessagePumpKqueue on macOS.
//
// illumos's epoll emulation opens /dev/poll read-write, so epoll_create()
// needs the file_read and file_write privileges, and its eventfd(3C) needs
// them too; a sandboxed child that dropped them could not build a pump.  An
// event port is a kernel object with no file behind it: port_create(),
// port_associate() and port_send() work with an empty privilege set.
//
// Two properties of event ports shape the code.  A PORT_SOURCE_FD
// association is one-shot: the kernel dissociates the fd when it delivers the
// event, so the pump associates it again after every dispatch, with the union
// of the interests still registered on it.  And ScheduleWork() wakes the pump
// with port_send() (a PORT_SOURCE_USER event), which is safe from any thread;
// an atomic flag keeps at most one wakeup queued.
class BASE_EXPORT MessagePumpEventPort : public MessagePump,
                                         public WatchableIOMessagePumpPosix {
 public:
  class FdWatchController : public FdWatchControllerInterface {
   public:
    explicit FdWatchController(const Location& from_here);

    FdWatchController(const FdWatchController&) = delete;
    FdWatchController& operator=(const FdWatchController&) = delete;

    ~FdWatchController() override;

    // FdWatchControllerInterface:
    bool StopWatchingFileDescriptor() override;

   private:
    friend class MessagePumpEventPort;
    friend class MessagePumpEventPortTest;

    // Forgets the fd and the watcher; the pump's own bookkeeping is the
    // pump's job.
    void Reset();

    WeakPtr<MessagePumpEventPort> pump_;
    raw_ptr<FdWatcher> watcher_ = nullptr;
    int fd_ = -1;
    int mode_ = 0;
    bool persistent_ = false;

    // While the pump runs this controller's callbacks it points this at a
    // flag the destructor sets, so the pump can tell the watcher deleted it.
    raw_ptr<bool> was_destroyed_ = nullptr;
  };

  MessagePumpEventPort();

  MessagePumpEventPort(const MessagePumpEventPort&) = delete;
  MessagePumpEventPort& operator=(const MessagePumpEventPort&) = delete;

  ~MessagePumpEventPort() override;

  // Watches `fd` for the `mode` events, calling `watcher` when they arrive,
  // once (persistent false) or until stopped.  Several controllers may watch
  // one fd.  Returns false if `controller` already watches another fd or the
  // kernel refuses the association (for example, `fd` isn't open).
  bool WatchFileDescriptor(int fd,
                           bool persistent,
                           int mode,
                           FdWatchController* controller,
                           FdWatcher* watcher);

  // MessagePump:
  void Run(Delegate* delegate) override;
  void Quit() override;
  void ScheduleWork() override;
  void ScheduleDelayedWork(
      const Delegate::NextWorkInfo& next_work_info) override;

 private:
  friend class MessagePumpEventPortTest;

  // The controllers watching one fd, and whether the fd is associated with
  // the port now.
  struct FdEntry {
    std::vector<raw_ptr<FdWatchController>> controllers;
    bool associated = false;
  };

  // State for the duration of one Run().
  struct RunState {
    explicit RunState(Delegate* delegate_in) : delegate(delegate_in) {}

    const raw_ptr<Delegate> delegate;
    bool should_quit = false;
  };

  bool StopWatching(FdWatchController* controller);

  // Removes `controller` from `fd`'s entry, without touching the port.
  void RemoveController(int fd, FdWatchController* controller);

  // Associates `fd` with the port for its controllers' events, or
  // dissociates it and drops the entry when none is left.  Associating an
  // associated fd replaces its events.  Returns false if the kernel refused.
  bool Rearm(int fd);

  // Waits up to `timeout` for events and dispatches them.  Returns true if it
  // got any (fd events or a wakeup).
  bool WaitForEvents(TimeDelta timeout);

  // Runs the callbacks of `fd`'s controllers for the poll(2) events
  // `revents`, then associates the fd again.
  void DispatchFdEvent(int fd, int revents);

  // Calls `controller`'s watcher for the given readiness, write first, and
  // stops if the watcher deletes the controller.
  void RunCallbacks(FdWatchController* controller,
                    int fd,
                    bool can_read,
                    bool can_write);

  void BeginNativeWorkBatch();

  THREAD_CHECKER(thread_checker_);

  ScopedFD port_;

  // Set while a PORT_SOURCE_USER wakeup is queued on the port.
  std::atomic<bool> wakeup_pending_{false};

  std::map<int, FdEntry> entries_;

  raw_ptr<RunState> run_state_ = nullptr;
  bool native_work_started_ = false;

  WeakPtrFactory<MessagePumpEventPort> weak_factory_{this};
};

}  // namespace base

#endif  // BASE_MESSAGE_LOOP_MESSAGE_PUMP_EVENT_PORT_H_
