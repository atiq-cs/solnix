// Copyright 2026 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// illumos: system facts from sysconf(3C), the cpu_info kstat (kstat(3KSTAT))
// and sysinfo(2), where Linux reads /proc and the BSDs call sysctl.

#include "base/system/sys_info.h"

#include <kstat.h>
#include <sys/systeminfo.h>
#include <unistd.h>

#include <string>

#include "base/check.h"
#include "base/process/process_metrics.h"
#include "base/strings/string_util.h"

namespace base {

int SysInfo::NumberOfProcessors() {
  // Online CPUs, as the BSDs' hw.ncpu; never fewer than one.
  const long n = sysconf(_SC_NPROCESSORS_ONLN);
  return n > 0 ? static_cast<int>(n) : 1;
}

ByteSize SysInfo::AmountOfTotalPhysicalMemoryImpl() {
  SystemMemoryInfo info;
  if (!GetSystemMemoryInfo(&info)) {
    return ByteSize(0);
  }
  return info.total;
}

ByteSize SysInfo::AmountOfAvailablePhysicalMemoryImpl() {
  SystemMemoryInfo info;
  if (!GetSystemMemoryInfo(&info)) {
    return ByteSize(0);
  }
  return AmountOfAvailablePhysicalMemory(info);
}

// static
ByteSize SysInfo::AmountOfAvailablePhysicalMemory(
    const SystemMemoryInfo& info) {
  return info.GetAvailablePhysicalMemory();
}

std::string SysInfo::CPUModelName() {
  // The "brand" string of CPU 0's cpu_info kstat is what psrinfo -pv shows.
  std::string name;
  kstat_ctl_t* kc = kstat_open();
  if (!kc) {
    return name;
  }
  kstat_t* ksp = kstat_lookup(kc, const_cast<char*>("cpu_info"), 0, nullptr);
  if (ksp && kstat_read(kc, ksp, nullptr) != -1) {
    auto* brand = static_cast<kstat_named_t*>(
        kstat_data_lookup(ksp, const_cast<char*>("brand")));
    if (brand && brand->data_type == KSTAT_DATA_STRING) {
      name = KSTAT_NAMED_STR_PTR(brand);
    }
  }
  kstat_close(kc);
  return name;
}

// static
uint64_t SysInfo::MaxSharedMemorySize() {
  // illumos has no system-wide shmmax: it is the per-project
  // project.max-shm-memory resource control, by default a quarter of
  // physical memory (resource_controls(7)).
  return static_cast<uint64_t>(AmountOfTotalPhysicalMemoryImpl().InBytes()) /
         4;
}

SysInfo::HardwareInfo SysInfo::GetHardwareInfoSync() {
  HardwareInfo info;
  char buf[257];
  if (sysinfo(SI_HW_PROVIDER, buf, sizeof(buf)) > 0) {
    info.manufacturer = buf;
  }
  // shortcut: no model, as on FreeBSD.  SI_PLATFORM is the platform
  // ("i86pc"), not the machine's model.  The model is in the SMBIOS system
  // structure, but libsmbios links libumem, which must not become the
  // process's malloc (docs/chromium-illumos.md); read /dev/smbios directly
  // when the model is needed.
  DCHECK(IsStringUTF8(info.manufacturer));
  DCHECK(IsStringUTF8(info.model));
  return info;
}

}  // namespace base
