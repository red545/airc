// Copyright 2026 Mantra Patel
// SPDX-License-Identifier: Apache-2.0
// Modified by The Airc Authors

#include "airc/core/airc_strings.h"

#include <Security/Security.h>

#include <optional>
#include <string_view>
#include <utility>

#include "base/apple/scoped_cftyperef.h"
#include "base/auto_reset.h"
#include "base/command_line.h"
#include "base/files/file_path.h"
#include "base/memory/ref_counted_memory.h"
#include "base/no_destructor.h"
#include "chrome/grit/branded_strings.h"
#include "chrome/grit/generated_resources.h"
#include "ui/base/ui_base_switches.h"
#include "ui/gfx/image/image.h"

namespace airc {

namespace {

constexpr char16_t kManageExtensions[] = u"Manage your extensions from the Extensions menu.";

// Apple's managed browser passkey capability (engine/PASSKEYS.md, "iCloud Keychain owner step"). Without it Chromium
// can't offer iCloud Keychain, so a site whose passkey is in Apple Passwords gets only the QR sheet: say why there.
// The same check as device/fido/mac/icloud_keychain_sys.mm's ProcessHasEntitlement, once per process.
bool HasBrowserPasskeyCapability() {
  static const bool has = [] {
    base::apple::ScopedCFTypeRef<SecTaskRef> task(SecTaskCreateFromSelf(nullptr));
    if (!task) {
      return false;
    }
    base::apple::ScopedCFTypeRef<CFTypeRef> value(SecTaskCopyValueForEntitlement(
        task.get(), CFSTR("com.apple.developer.web-browser.public-key-credential"), nullptr));
    return !!value;
  }();
  return has;
}

class Strings : public ui::ResourceBundle::Delegate {
 public:
  base::FilePath GetPathForResourcePack(const base::FilePath& pack_path,
                                        ui::ResourceScaleFactor) override {
    return pack_path;
  }
  gfx::Image GetImageNamed(int) override { return gfx::Image(); }
  gfx::Image GetNativeImageNamed(int) override { return gfx::Image(); }
  bool HasDataResource(int) const override { return false; }
  scoped_refptr<base::RefCountedMemory> LoadDataResourceBytes(
      int,
      ui::ResourceScaleFactor) override {
    return nullptr;
  }
  std::optional<std::string> LoadDataResourceString(int) override {
    return std::nullopt;
  }
  bool GetRawDataResource(int,
                          ui::ResourceScaleFactor,
                          std::string_view*) const override {
    return false;
  }

  bool GetLocalizedString(int message_id,
                          std::u16string* value) const override {
    if (message_id == IDS_WEBAUTHN_YOUR_CHROME_PROFILE ||
        message_id == IDS_WEBAUTHN_SOURCE_CHROME_PROFILE) {
      *value = u"Your Airc profile";
      return true;
    }
    if (message_id == IDS_WEBAUTHN_CREATE_PASSKEY_EXTRA) {
      *value = u"Saved in your Airc profile on this Mac. You sign in with Touch ID or your Mac's password.";
      return true;
    }
    if (message_id == IDS_WEBAUTHN_USE_YOUR_PHONE_OR_TABLET_SIGN_IN_DESCRIPTION &&
        !HasBrowserPasskeyCapability()) {
      *value = u"Scan this QR code with the camera on the device that has your passkey for $1. Passkeys saved in "
               u"Apple Passwords on this Mac can't be used in Airc yet: Airc is waiting for Apple's approval.";
      return true;
    }
    if (message_id == IDS_EXTENSION_INSTALLED_MANAGE_INFO) {
      *value = kManageExtensions;
      return true;
    }
    if (message_id == IDS_ABOUT_VERSION_COPYRIGHT ||
        message_id == IDS_ABOUT_VERSION_COMPANY_NAME) {
      return false;
    }
    static const bool mangled = base::CommandLine::ForCurrentProcess()->HasSwitch(
        switches::kMangleLocalizedStrings);
    thread_local bool reading = false;
    if (mangled || reading || !ui::ResourceBundle::HasSharedInstance()) {
      return false;
    }
    std::u16string text;
    {
      base::AutoReset<bool> inner(&reading, true);
      text = ui::ResourceBundle::GetSharedInstance().GetLocalizedString(message_id);
    }
    if (!RenameProduct(text)) {
      return false;
    }
    *value = std::move(text);
    return true;
  }
};

bool Letter(char16_t c) {
  return (c >= u'A' && c <= u'Z') || (c >= u'a' && c <= u'z');
}

}

ui::ResourceBundle::Delegate* ProductStrings() {
  static base::NoDestructor<Strings> strings;
  return strings.get();
}

bool RenameProduct(std::u16string& text) {
  static constexpr std::u16string_view kFroms[] = {u"Chromium"};
  static constexpr std::u16string_view kTo = u"Airc";
  static constexpr std::u16string_view kCredits[] = {u" Authors", u" open source",
                                                     u"</a> open source"};
  const auto credit = [&](size_t end) {
    const std::u16string_view rest = std::u16string_view(text).substr(end);
    for (std::u16string_view after : kCredits) {
      if (rest.starts_with(after)) {
        return true;
      }
    }
    return false;
  };
  bool renamed = false;
  for (std::u16string_view from : kFroms) {
    for (size_t at = text.find(from); at != std::u16string::npos;
         at = text.find(from, at)) {
      const size_t end = at + from.size();
      if ((at > 0 && Letter(text[at - 1])) ||
          (end < text.size() && Letter(text[end])) || credit(end)) {
        at = end;
        continue;
      }
      text.replace(at, from.size(), kTo);
      at += kTo.size();
      renamed = true;
    }
  }
  return renamed;
}

}
