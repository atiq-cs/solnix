// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: FilePathWatcher on event ports (port_create(3C)) with the file
// event source, PORT_SOURCE_FILE (FEN, port_associate(3C)).
//
// A file association watches one object and fires once: after an event the
// object is no longer associated.  So the watcher keeps no incremental state.
// On every batch of events it drops all its associations and builds them
// again from the file system, as FilePathWatcherKQueue does for the parts of
// the path that come and go.  It watches:
//   - every existing component of the target path, from "/" down, so the
//     creation, deletion or renaming of an ancestor is seen;
//   - the target itself, if it exists;
//   - if the target is a directory, each of its entries, so that a change to
//     a file in the directory is seen, as inotify reports it on Linux.
// Each association passes the stat(2) times read just before it, and
// port_associate() fires at once if the object changed after that read.  So a
// change made between reading the file system and associating is not lost.
//
// The callback runs once per batch, when an event hit the target or one of
// its entries, or when rebuilding found the target appeared, vanished or was
// replaced.  An ancestor change that leaves the target alone is not reported.
//
// The port's fd is pollable (measured: epoll reports it readable when an
// event is queued), so FileDescriptorWatcher runs the watcher on the
// sequence's IO loop.  Recursive watches are not available, as on the BSDs.

#include <dirent.h>
#include <errno.h>
#include <port.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <memory>
#include <string>
#include <vector>

#include "base/check.h"
#include "base/files/file_descriptor_watcher_posix.h"
#include "base/files/file_path.h"
#include "base/files/file_path_watcher.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/posix/eintr_wrapper.h"
#include "base/task/sequenced_task_runner.h"
#include "base/threading/scoped_blocking_call.h"

namespace base {

namespace {

// The events asked for on each object.  The exception events (FILE_DELETE,
// FILE_RENAME_TO, FILE_RENAME_FROM, UNMOUNTED, MOUNTEDOVER) come regardless.
constexpr int kFileEvents = FILE_MODIFIED | FILE_ATTRIB | FILE_TRUNC;

static_assert(sizeof(uintptr_t) == 8, "the event cookie packs two 32-bit ids");

class FilePathWatcherImpl : public FilePathWatcher::PlatformDelegate {
 public:
  FilePathWatcherImpl() = default;
  FilePathWatcherImpl(const FilePathWatcherImpl&) = delete;
  FilePathWatcherImpl& operator=(const FilePathWatcherImpl&) = delete;
  ~FilePathWatcherImpl() override {
    DCHECK(!task_runner() || task_runner()->RunsTasksInCurrentSequence());
  }

  // FilePathWatcher::PlatformDelegate:
  bool Watch(const FilePath& path,
             Type type,
             const FilePathWatcher::Callback& callback) override;
  void Cancel() override;

 private:
  enum class Role { kAncestor, kTarget, kEntry };

  // One associated object.  The kernel takes `obj`'s address as the object's
  // identity, so a Watched never moves while it is associated.
  struct Watched {
    Role role;
    std::string path;
    struct file_obj obj;
    bool associated = false;
  };

  // What rebuilding last found at the target path.
  struct TargetState {
    bool exists = false;
    dev_t dev = 0;
    ino_t ino = 0;
    bool operator==(const TargetState&) const = default;
  };

  void OnPortReadable();

  // Drops every association and associates the path's objects again from the
  // file system.  Sets `target_state_`.
  void Rebuild();
  void DissociateAll();

  // Associates `path` (whose stat is `st`) with the port.  Returns false if
  // it can't, most often because the object vanished after the stat.
  bool Associate(Role role, const std::string& path, const struct stat& st);
  void AssociateEntries(const std::string& dir);

  // Runs the callback.  NB: it may delete `this`, so the caller returns
  // straight after.
  void Notify(bool error);

  FilePath target_;
  FilePathWatcher::Callback callback_;
  int port_ = -1;
  std::unique_ptr<FileDescriptorWatcher::Controller> port_watch_controller_;

  // Events carry (generation, index) in portev_user.  Rebuild() starts a new
  // generation, so an event queued for an association it dropped is ignored
  // rather than matched against a freed Watched.
  uint32_t generation_ = 0;
  std::vector<std::unique_ptr<Watched>> watched_;
  TargetState target_state_;
};

bool FilePathWatcherImpl::Watch(const FilePath& path,
                                Type type,
                                const FilePathWatcher::Callback& callback) {
  DCHECK(target_.empty());
  DCHECK(!callback.is_null());
  if (type == Type::kRecursive) {
    return false;
  }

  target_ = path;
  callback_ = callback;
  set_task_runner(SequencedTaskRunner::GetCurrentDefault());

  port_ = port_create();
  if (port_ < 0) {
    DPLOG(ERROR) << "port_create";
    return false;
  }
  Rebuild();
  if (watched_.empty()) {
    // Not even "/" could be watched, so no change can ever be seen.
    Cancel();
    return false;
  }

  // Unretained() is safe: Cancel() drops the controller before the port
  // closes, and the callback can't run after that.
  port_watch_controller_ = FileDescriptorWatcher::WatchReadable(
      port_, BindRepeating(&FilePathWatcherImpl::OnPortReadable,
                           Unretained(this)));
  return true;
}

void FilePathWatcherImpl::Cancel() {
  if (!task_runner()) {
    set_cancelled();
    return;
  }

  DCHECK(task_runner()->RunsTasksInCurrentSequence());
  if (is_cancelled()) {
    return;
  }
  set_cancelled();
  port_watch_controller_.reset();
  DissociateAll();
  watched_.clear();
  if (port_ >= 0 && IGNORE_EINTR(close(port_)) != 0) {
    DPLOG(ERROR) << "close port";
  }
  port_ = -1;
  callback_.Reset();
}

void FilePathWatcherImpl::OnPortReadable() {
  DCHECK(task_runner()->RunsTasksInCurrentSequence());

  // Step 1: take every queued event without blocking.  Events from an earlier
  // generation belong to associations Rebuild() already dropped.
  bool current = false;
  bool target_affected = false;
  constexpr uint_t kMaxEvents = 64;
  for (;;) {
    port_event_t events[kMaxEvents];
    uint_t got = 1;
    timespec_t no_wait = {0, 0};
    if (port_getn(port_, events, kMaxEvents, &got, &no_wait) != 0) {
      if (errno == EINTR) {
        continue;
      }
      if (errno != ETIME) {
        DPLOG(ERROR) << "port_getn";
        Notify(true);
        return;
      }
    }
    for (uint_t i = 0; i < got; ++i) {
      uintptr_t cookie = reinterpret_cast<uintptr_t>(events[i].portev_user);
      if (cookie >> 32 != generation_ || events[i].portev_source !=
                                             PORT_SOURCE_FILE) {
        continue;
      }
      Watched* watched = watched_[cookie & 0xffffffff].get();
      watched->associated = false;
      current = true;
      if (watched->role != Role::kAncestor) {
        target_affected = true;
      }
    }
    if (got < kMaxEvents) {
      break;
    }
  }
  if (!current) {
    return;
  }

  // Step 2: watch the path again, and report a change to the target, or a
  // change of what the path names.
  const TargetState before = target_state_;
  Rebuild();
  if (target_affected || before != target_state_) {
    Notify(false);
  }
}

void FilePathWatcherImpl::Rebuild() {
  ScopedBlockingCall scoped_blocking_call(FROM_HERE, BlockingType::MAY_BLOCK);
  DissociateAll();
  watched_.clear();
  ++generation_;
  target_state_ = TargetState();

  // Associate each existing component from the root down.  The first missing
  // one ends the walk; its parent's association reports when it appears.
  const std::vector<FilePath::StringType> components = target_.GetComponents();
  FilePath built;
  for (size_t i = 0; i < components.size(); ++i) {
    built = i == 0 ? FilePath(components[i]) : built.Append(components[i]);
    const bool last = i + 1 == components.size();
    struct stat st;
    if (stat(built.value().c_str(), &st) != 0 ||
        !Associate(last ? Role::kTarget : Role::kAncestor, built.value(),
                   st)) {
      return;
    }
    if (last) {
      target_state_ = {true, st.st_dev, st.st_ino};
      if (S_ISDIR(st.st_mode)) {
        AssociateEntries(built.value());
      }
    }
  }
}

void FilePathWatcherImpl::AssociateEntries(const std::string& dir) {
  // The directory is already associated, with times read before this listing:
  // an entry added or removed from here on fires the directory's event.
  DIR* d = opendir(dir.c_str());
  if (!d) {
    return;
  }
  while (struct dirent* e = readdir(d)) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) {
      continue;
    }
    std::string path = dir + "/" + e->d_name;
    struct stat st;
    // shortcut: an entry that can't be associated (the process's
    // port-max-events rctl, or a race with its removal) goes unwatched; adds
    // and removals in the directory are still seen through the directory.
    if (stat(path.c_str(), &st) == 0) {
      Associate(Role::kEntry, path, st);
    }
  }
  closedir(d);
}

bool FilePathWatcherImpl::Associate(Role role,
                                    const std::string& path,
                                    const struct stat& st) {
  auto watched = std::make_unique<Watched>();
  watched->role = role;
  watched->path = path;
  memset(&watched->obj, 0, sizeof(watched->obj));
  watched->obj.fo_name = watched->path.data();
  watched->obj.fo_atime = st.st_atim;
  watched->obj.fo_mtime = st.st_mtim;
  watched->obj.fo_ctime = st.st_ctim;
  const uintptr_t cookie =
      (static_cast<uintptr_t>(generation_) << 32) | watched_.size();
  if (port_associate(port_, PORT_SOURCE_FILE,
                     reinterpret_cast<uintptr_t>(&watched->obj), kFileEvents,
                     reinterpret_cast<void*>(cookie)) != 0) {
    return false;
  }
  watched->associated = true;
  watched_.push_back(std::move(watched));
  return true;
}

void FilePathWatcherImpl::DissociateAll() {
  for (const auto& watched : watched_) {
    if (watched->associated) {
      port_dissociate(port_, PORT_SOURCE_FILE,
                      reinterpret_cast<uintptr_t>(&watched->obj));
      watched->associated = false;
    }
  }
}

void FilePathWatcherImpl::Notify(bool error) {
  // Copies, because the callback may delete this watcher.
  FilePathWatcher::Callback callback = callback_;
  const FilePath target = target_;
  callback.Run(target, error);
}

}  // namespace

FilePathWatcher::FilePathWatcher()
    : FilePathWatcher(std::make_unique<FilePathWatcherImpl>()) {}

}  // namespace base
