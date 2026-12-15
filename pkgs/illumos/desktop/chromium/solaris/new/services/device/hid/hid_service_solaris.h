// Copyright 2014 The Chromium Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef SERVICES_DEVICE_HID_HID_SERVICE_SOLARIS_H_
#define SERVICES_DEVICE_HID_HID_SERVICE_SOLARIS_H_

#include "base/memory/weak_ptr.h"
#include "services/device/hid/hid_service.h"

namespace device {

// illumos has no WebHID backend yet, so this service enumerates nothing.  It
// exists so HidService::Create() returns a non-null service: HidManagerImpl's
// constructor CHECKs the service pointer, so returning nullptr (the fall-through
// before this arm existed) aborts the browser the first time a page or extension
// binds the HID manager (the 1Password extension's security-key probe does this
// during sign-in).  With a real service that reports zero devices, WebHID simply
// finds nothing, which is correct for a machine with no exposed HID devices.
class HidServiceSolaris : public HidService {
 public:
  HidServiceSolaris();

  HidServiceSolaris(const HidServiceSolaris&) = delete;
  HidServiceSolaris& operator=(const HidServiceSolaris&) = delete;

  ~HidServiceSolaris() override;

 private:
  // HidService implementation.
  void Connect(const std::string& device_id,
               bool allow_protected_reports,
               bool allow_fido_reports,
               ConnectCallback callback) override;
  base::WeakPtr<HidService> GetWeakPtr() override;

  base::WeakPtrFactory<HidServiceSolaris> weak_factory_{this};
};

}  // namespace device

#endif  // SERVICES_DEVICE_HID_HID_SERVICE_SOLARIS_H_
