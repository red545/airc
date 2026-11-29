# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)

## The QR passkey sheet says why Apple Passwords passkeys aren't offered (passkeysowner, 2026-11-29)

Why: without Apple's managed capability `com.apple.developer.web-browser.public-key-credential` Chromium can't offer
iCloud Keychain, so signing in to a site whose passkey is in Apple Passwords (Google, for the owner) shows only
**Use your phone or tablet** and a QR code, with no hint why the Mac's own passkey is missing. The owner's top passkey
annoyance (2026-11-29).

What: `engine/core/airc_strings.cc` replaces the QR sheet's sign-in description
(`IDS_WEBAUTHN_USE_YOUR_PHONE_OR_TABLET_SIGN_IN_DESCRIPTION`) only while the process lacks that entitlement (the same
`SecTaskCopyValueForEntitlement` test as `device/fido/mac/icloud_keychain_sys.mm`, once per process). With the
entitlement Chromium's own text comes back, and the dialog lists iCloud Keychain. No Chromium patch. Checked:
`-fsyntax-only` with out/AircRelease's own compile command on the build Mac (2026-11-29, SYNTAX-OK).

After the relink, in the same change:
- `engine/PASSKEYS.md`, "iCloud Keychain owner step" step 1: "Sign in as the membership's **Account Holder** (on an
  individual membership, that's you; Apple's capability-request help names only that role)". Reason: passkeysowner's
  report; the old "organization account" wording made the owner think the individual account can't ask.
- Attended look (or a virtual-authenticator QR step in `engine/host/dialog_checks.inc`): the QR sheet shows the new
  sentence in an unentitled build.

```diff
diff --git a/engine/core/airc_strings.cc b/engine/core/airc_strings.cc
index fba1577a..f1e868fc 100644
--- a/engine/core/airc_strings.cc
+++ b/engine/core/airc_strings.cc
@@ -4,10 +4,13 @@
 
 #include "airc/core/airc_strings.h"
 
+#include <Security/Security.h>
+
 #include <optional>
 #include <string_view>
 #include <utility>
 
+#include "base/apple/scoped_cftyperef.h"
 #include "base/auto_reset.h"
 #include "base/command_line.h"
 #include "base/files/file_path.h"
@@ -24,6 +27,22 @@ namespace {
 
 constexpr char16_t kManageExtensions[] = u"Manage your extensions from the Extensions menu.";
 
+// Apple's managed browser passkey capability (engine/PASSKEYS.md, "iCloud Keychain owner step"). Without it Chromium
+// can't offer iCloud Keychain, so a site whose passkey is in Apple Passwords gets only the QR sheet: say why there.
+// The same check as device/fido/mac/icloud_keychain_sys.mm's ProcessHasEntitlement, once per process.
+bool HasBrowserPasskeyCapability() {
+  static const bool has = [] {
+    base::apple::ScopedCFTypeRef<SecTaskRef> task(SecTaskCreateFromSelf(nullptr));
+    if (!task) {
+      return false;
+    }
+    base::apple::ScopedCFTypeRef<CFTypeRef> value(SecTaskCopyValueForEntitlement(
+        task.get(), CFSTR("com.apple.developer.web-browser.public-key-credential"), nullptr));
+    return !!value;
+  }();
+  return has;
+}
+
 class Strings : public ui::ResourceBundle::Delegate {
  public:
   base::FilePath GetPathForResourcePack(const base::FilePath& pack_path,
@@ -58,6 +77,12 @@ class Strings : public ui::ResourceBundle::Delegate {
       *value = u"Saved in your Airc profile on this Mac. You sign in with Touch ID or your Mac's password.";
       return true;
     }
+    if (message_id == IDS_WEBAUTHN_USE_YOUR_PHONE_OR_TABLET_SIGN_IN_DESCRIPTION &&
+        !HasBrowserPasskeyCapability()) {
+      *value = u"Scan this QR code with the camera on the device that has your passkey for $1. Passkeys saved in "
+               u"Apple Passwords on this Mac can't be used in Airc yet: Airc is waiting for Apple's approval.";
+      return true;
+    }
     if (message_id == IDS_EXTENSION_INSTALLED_MANAGE_INFO) {
       *value = kManageExtensions;
       return true;
```
