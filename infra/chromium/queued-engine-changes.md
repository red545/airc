# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)

## DevTools dock at the bottom by default (devtoolsdock, 2026-11-27)

Why: Chromium's DevTools frontend starts a profile that never chose a side on the **right** (`currentDockState`
defaults to `"right"`). A user asked for them below the page, as they know it from Arc. Measured on the build Mac: a new
profile's DevTools (⌥⌘I or the page's context-menu Inspect) dock on the right.

What: when the app first wraps a regular profile, if neither `devtools.preferences` nor the two synced DevTools
dictionaries has `currentDockState`, set it to `"\"bottom\""` once. A side the person picks (⋮ › Dock side, ⌘⇧D)
stays, per profile, in Chrome's own storage. Off-the-record profiles read their original profile's. No Chromium patch.

After the relink, in the same change:
- `apps/browser/Sources/Airc/Debug/DevToolsDockCheck.swift`, `chromiumContextInspect`: turn the note "a new profile's
  first side" back into `check(l.side == "bottom", "a new profile's DevTools open at the bottom (\(l.side))")`.
- `docs/user/devmode.md`, "Developer Tools in the window": say they open at the bottom until you pick another side.

```diff
diff --git a/engine/core/airc_profile.mm b/engine/core/airc_profile.mm
index 2d47c020..3844e6cb 100644
--- a/engine/core/airc_profile.mm
+++ b/engine/core/airc_profile.mm
@@ -29,6 +29,7 @@
 #include "components/autofill/core/common/autofill_prefs.h"
 #include "components/password_manager/core/common/password_manager_pref_names.h"
 #include "components/prefs/pref_service.h"
+#include "components/prefs/scoped_user_pref_update.h"
 #include "content/public/browser/browsing_data_remover.h"
 #include "content/public/browser/spare_render_process_host_manager.h"
 #include "extensions/browser/extension_registry.h"
@@ -193,6 +194,30 @@ bool IsProfileDeleting(const Profile* profile) {
   BOOL _offTheRecord;
 }
 
+namespace {
+// Airc's default: DevTools dock at the bottom of the page. Chrome's frontend starts a profile that never
+// chose a side on the right ("currentDockState" defaults to "right"), so a regular profile with no side in either of
+// DevTools' preference dictionaries gets "bottom" once. A side the person picks (⋮ › Dock side, ⌘⇧D) is theirs and
+// stays. Off-the-record profiles read their original profile's.
+void SeedDevToolsDockSide(Profile* profile) {
+  if (profile->IsOffTheRecord()) {
+    return;
+  }
+  PrefService* prefs = profile->GetPrefs();
+  if (!prefs->FindPreference(prefs::kDevToolsPreferences)) {
+    return;
+  }
+  for (const char* name : {prefs::kDevToolsPreferences, prefs::kDevToolsSyncedPreferencesSyncEnabled,
+                           prefs::kDevToolsSyncedPreferencesSyncDisabled}) {
+    if (prefs->FindPreference(name) && prefs->GetDict(name).FindString("currentDockState")) {
+      return;  // The person's side (or one seeded before).
+    }
+  }
+  ScopedDictPrefUpdate update(prefs, prefs::kDevToolsPreferences);
+  update->Set("currentDockState", "\"bottom\"");  // DevTools keeps every value as a JSON string.
+}
+}  // namespace
+
 + (AircProfile*)wrapperFor:(Profile*)profile {
   if (!profile || airc::IsProfileDying(profile)) {
     return nil;
@@ -205,6 +230,7 @@ bool IsProfileDeleting(const Profile* profile) {
     wrapper->_name = NS(profile->GetBaseName().value());
     wrapper->_path = NS(profile->GetPath().value());
     wrapper->_observer = std::make_unique<ProfileGoneObserver>(profile, wrapper);
+    SeedDevToolsDockSide(profile);
   }
   return wrapper;
 }
```

## No audio input device is read before the microphone is allowed (micprompt, 2026-11-29)

Why (privacy): getUserMedia({audio}) asks the browser for every audio input device's capabilities **before** the
permission prompt (Blink's UserMediaProcessor → MediaDevicesDispatcherHost::GetAudioInputCapabilities), and the
browser reads each device's input stream parameters in the audio service (AudioManagerMac::GetInputStreamParameters:
channels, sample rate, noise reduction, echo cancellation). On the build Mac (macOS 26.6) that put **macOS's own
microphone prompt** up (tccd AUTHREQ_PROMPTING, requested by coreaudiod) 100 ms after a synthetic page called
getUserMedia on load, before Airc's site card, which never showed: the page's request hung behind the system prompt
(micprompt, run mp-c-after, 2026-11-29T01:06:25Z; the bg suite's showcase on techcrunch.com, 2026-11-28T10:51:26Z, was
the same). It shows once per new build (a later launch of the same binary didn't), so it is in every release. Chromium
already skips the reads with `--use-fake-device-for-media-stream` (the reason the checks never saw it).

What: in MediaDevicesDispatcherHost::GotAudioInputEnumeration, read the parameters only when the frame may already use
the microphone (MediaDevicesPermissionChecker, the check enumerateDevices uses for labels); otherwise answer with
UnavailableDeviceParams, exactly what the fake-device path answers. After the person allows the site, the stream
opens the device as before (its parameters are read then). Constraint processing for a not-yet-allowed site sees
unknown parameters (Blink's defaults), as with fake devices.

After the relink, in the same change: `--script micprompt` on Chromium must stay green on a **fresh** build (the prompt
shows on a build's first launch: run it right after the relink, first launch of the new bundle), and
infra/micprobe/run.sh must report "macOS prompts for this build: 0".

```diff
--- a/content/browser/renderer_host/media/media_devices_dispatcher_host.cc
+++ b/content/browser/renderer_host/media/media_devices_dispatcher_host.cc
@@ -799,13 +799,29 @@ void MediaDevicesDispatcherHost::GotAudioInputEnumeration(
     FinalizeGetAudioInputCapabilities();
     return;
   }
 
-  num_pending_audio_input_parameters_ =
-      current_audio_input_capabilities_.size();
-  for (size_t i = 0; i < num_pending_audio_input_parameters_; ++i) {
-    media_stream_manager_->audio_system()->GetInputStreamParameters(
-        current_audio_input_capabilities_[i].device_id,
-        base::BindOnce(&MediaDevicesDispatcherHost::GotAudioInputParameters,
-                       weak_factory_.GetWeakPtr(), i));
-  }
+  // Airc (micprompt): no input device is read before the frame may use the
+  // microphone. On macOS 26 reading them makes coreaudiod show the system
+  // microphone prompt, before the site's own permission prompt. Unallowed
+  // frames get what the fake-device path gets.
+  MediaDevicesPermissionChecker().CheckPermission(
+      MediaDeviceType::kMediaAudioInput, render_frame_host_id_,
+      base::BindOnce(
+          [](base::WeakPtr<MediaDevicesDispatcherHost> self, bool allowed) {
+            if (!self) {
+              return;
+            }
+            if (!allowed) {
+              self->FinalizeGetAudioInputCapabilities();
+              return;
+            }
+            self->num_pending_audio_input_parameters_ =
+                self->current_audio_input_capabilities_.size();
+            for (size_t i = 0; i < self->num_pending_audio_input_parameters_; ++i) {
+              self->media_stream_manager_->audio_system()->GetInputStreamParameters(
+                  self->current_audio_input_capabilities_[i].device_id,
+                  base::BindOnce(&MediaDevicesDispatcherHost::GotAudioInputParameters,
+                                 self->weak_factory_.GetWeakPtr(), i));
+            }
+          },
+          weak_factory_.GetWeakPtr()));
 }
```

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
