// Copyright 2014 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "services/device/hid/hid_service_solaris.h"

#include "base/notimplemented.h"
#include "services/device/hid/hid_connection.h"

namespace device {

// Report an empty enumeration right away.  A no-device service never adds a
// device, so marking the first enumeration complete in the constructor lets
// HidService::GetDevices() return the empty list to WebHID immediately instead
// of queueing the callback forever (the Fuchsia stub, which this mirrors, omits
// this call because it is a not-yet-implemented placeholder).
HidServiceSolaris::HidServiceSolaris() {
  FirstEnumerationComplete();
}

HidServiceSolaris::~HidServiceSolaris() = default;

void HidServiceSolaris::Connect(const std::string& device_id,
                                bool allow_protected_reports,
                                bool allow_fido_reports,
                                ConnectCallback callback) {
  NOTIMPLEMENTED_LOG_ONCE();
  std::move(callback).Run(nullptr);
}

base::WeakPtr<HidService> HidServiceSolaris::GetWeakPtr() {
  return weak_factory_.GetWeakPtr();
}

}  // namespace device
