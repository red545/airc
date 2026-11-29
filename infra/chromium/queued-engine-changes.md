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

## A cross-process navigation of a shown agent page keeps the old frame until the new one (agentframes2, 2026-11-29)

Why: agentmain `links` (one launch of the whole script, started from the person's page) is red about half the time on
Chromium: one frame of the main view's card fill plus the click pulse, the agent's page missing, at an agent cross-site
link click (127.0.0.1 ↔ localhost, a new renderer process). agentcheckfix's frames:
artifacts/agentcheckfix/logs/*/chromium-agentmain-fg/agentmain-emptyframes-links-chromium/*.png.

The same gap makes the homepage demo's bare-background frames at **same-site** page changes (aidemo6/7/8; agentframes2's
takes: about 3 a take, with the shop's fonts inline or not): for a page the back-forward cache could keep,
RenderFrameHostManager proactively swaps the BrowsingInstance on a same-site navigation
(`kYes_SameSiteProactiveSwap`), so it gets a new RenderViewHost and takes the path below. That frame is the old page's
background colour (`CopyBackgroundColorIfPresentFrom`), which for the demo shop is the card's cream.

Cause (read in the 156 source, matches the frames): `RenderFrameHostManager::CommitPending` calls the old view's
`Hide()` (render_frame_host_manager.cc, "old_view->Hide()") *before* `new_view->TakeFallbackContentFrom(old_view)`.
`Hide()` → `WasOccluded()` → `BrowserCompositorMac::TransitionToState(HasNoCompositor)` drops the old compositor (or,
for an agent page, patch 042 keeps it suspended with its last frame), and `ResetNSView()` clears its CALayerParams. So
`RenderWidgetHostViewMac::TakeFallbackContentFrom` always gets `GetLastCALayerParams() == nullptr` on a cross-process
swap, and the new view's NSView has nothing to show until its own compositor's first frame, a turn later: its background
(transparent here, so the card fill). Stock Chromium has the same gap; patch 042's hold reaches this hide (the hook finds
the hosted page's WebContents) but only mirrors could show the kept context. The app has no turn between the hide and
the new view's first frame, so it can't cover it without a permanent second host of every hosted page's context
(agentblankframes' "backstop", dropped for its cost).

What: patch 042 keeps the held compositor's CALayerParams (taken before `ResetNSView`) and `GetLastCALayerParams`
returns them while that compositor is still held (≤ 250 ms). `TakeFallbackContentFrom` then puts the kept context in
the new NSView, which shows the old page until the new compositor's first frame replaces the params (that frame already
draws the old surface as DelegatedFrameHost fallback, then the new page at its first contentful paint). Only pages with
`holdsFramesOnHide` (hosted agent pages, the card's page) change; everything else is stock. Checked: `-fsyntax-only`
of both browser_compositor_view_mac.mm and render_widget_host_view_mac.mm with out/AircOfficial's own compile commands
on the build Mac against its patched tree (2026-11-29, no errors; a deliberate error in the copy was reported).

After the relink:
- A demo take (infra/marketing/agent-demo/record.sh) + framescan.py: no uniform (bare background) frames at the page
  changes after the Return span (before: 1–4 a take).
- `--script agentmain` with `AIRC_AGENTMAIN_ONLY` unset, Chromium, real input, from the person's page (agentcheckfix's
  start): `links` 0 empty-card frames in 10 launches (before: 7 of 13). Then the catalog's agentmain-real-* and agentpane2
  flicker60 (the card's swaps) on both engines.
- `TakeFallbackContentFrom` runs only when paint holding is allowed for the navigation (navigator.cc: same origin, or
  the old page has sticky user activation, which the agent's DevTools clicks give). A frame left at a cross-origin
  `navigate` (no click) would be that condition, not this change.
- If a frame is left, log the context id the new NSView shows at the gap (`-[RenderWidgetHostViewCocoa
  setCALayerParams:]`) against the held compositor's.

The change to engine/patches/042-hidden-frame-hold.patch (full new file and the source copies it was checked on:
artifacts/agentframes2/engine042/):

```diff
diff --git a/engine/patches/042-hidden-frame-hold.patch b/engine/patches/042-hidden-frame-hold.patch
index 1f77af6a..874b4d28 100644
--- a/engine/patches/042-hidden-frame-hold.patch
+++ b/engine/patches/042-hidden-frame-hold.patch
@@ -1,9 +1,20 @@
 # Airc: the agent pane's live card mirrors a page's CALayerHost context; for a
-# page whose host opted in, a hidden view keeps its last frame for 250 ms.
+# page whose host opted in, a hidden view keeps its last frame for 250 ms, and
+# a cross-process navigation's new view shows that kept frame until its own.
 # Copyright 2026 The Airc Authors; Apache-2.0.
 --- a/content/browser/renderer_host/browser_compositor_view_mac.h
 +++ b/content/browser/renderer_host/browser_compositor_view_mac.h
-@@ -115,6 +115,10 @@
+@@ -5,7 +5,9 @@
+ #ifndef CONTENT_BROWSER_RENDERER_HOST_BROWSER_COMPOSITOR_VIEW_MAC_H_
+ #define CONTENT_BROWSER_RENDERER_HOST_BROWSER_COMPOSITOR_VIEW_MAC_H_
+ 
++#include <cstdint>
+ #include <memory>
++#include <optional>
+ 
+ #include "base/memory/raw_ptr.h"
+ #include "base/time/time.h"
+@@ -115,6 +117,10 @@
    // compositors should be recycled.
    static void DisableRecyclingForShutdown();
  
@@ -14,19 +25,27 @@
    // DelegatedFrameHostClient implementation.
    ui::LayerSurface* GetDelegatedFrameHostLayer() const override;
    bool DelegatedFrameHostIsVisible() const override;
-@@ -182,6 +186,8 @@
+@@ -182,6 +188,13 @@
    // |root_layer_| to be under |parent_ui_layer_|, if needed.
    raw_ptr<ui::Layer> parent_ui_layer_ = nullptr;
    bool render_widget_host_is_hidden_ = true;
 +  // Airc: see set_airc_hold_on_hide.
 +  bool airc_hold_on_hide_ = false;
++  // Airc: the last CALayerParams of the compositor the last held hide kept,
++  // and that compositor's address (only compared, never dereferenced), so
++  // GetLastCALayerParams can still name its context while it is kept.
++  std::optional<gfx::CALayerParams> airc_held_ca_layer_params_;
++  uintptr_t airc_held_compositor_ = 0;
  
    raw_ptr<BrowserCompositorMacClient> client_ = nullptr;
    raw_ptr<ui::AcceleratedWidgetMacNSView> accelerated_widget_mac_ns_view_ =
 --- a/content/browser/renderer_host/browser_compositor_view_mac.mm
 +++ b/content/browser/renderer_host/browser_compositor_view_mac.mm
-@@ -9,10 +9,13 @@
+@@ -7,12 +7,16 @@
+ #import <Cocoa/Cocoa.h>
+ #include <stdint.h>
  
++#include <algorithm>
  #include <memory>
  #include <utility>
 +#include <vector>
@@ -39,7 +58,7 @@
  #include "base/trace_event/trace_event.h"
  #include "components/viz/common/features.h"
  #include "components/viz/common/surfaces/local_surface_id.h"
-@@ -41,6 +44,23 @@
+@@ -41,6 +45,30 @@
    return *instance.get();
  }
  
@@ -59,17 +78,57 @@
 +    return held.get() == compositor;
 +  });
 +}
++
++bool AircIsHeldCompositor(uintptr_t compositor) {
++  return compositor &&
++         std::ranges::any_of(AircHeldCompositors(), [compositor](const auto& held) {
++           return reinterpret_cast<uintptr_t>(held.get()) == compositor;
++         });
++}
 +
  }  // namespace
  
  ////////////////////////////////////////////////////////////////////////////////
-@@ -250,8 +270,27 @@
+@@ -95,8 +123,20 @@
+ }
+ 
+ const gfx::CALayerParams* BrowserCompositorMac::GetLastCALayerParams() const {
+-  if (!recyclable_compositor_)
++  if (!recyclable_compositor_) {
++    // Airc: a held hide's compositor still has its last frame in its context.
++    // RenderFrameHostManager::CommitPending hides the old view *before*
++    // RenderWidgetHostViewMac::TakeFallbackContentFrom asks for these, so
++    // without them the new view's NSView shows nothing (its background) until
++    // its own compositor's first frame: one empty frame at every cross-process
++    // navigation of a shown page (agentframes2: the agent's cross-site clicks
++    // in the main view). With them the new NSView shows the held context.
++    if (airc_held_ca_layer_params_ &&
++        AircIsHeldCompositor(airc_held_compositor_)) {
++      return &*airc_held_ca_layer_params_;
++    }
+     return nullptr;
++  }
+   return recyclable_compositor_->widget()->GetCALayerParams();
+ }
+ 
+@@ -249,9 +289,40 @@
+     root_layer_->parent()->Remove(root_layer_.get());
    }
    if (state_ == HasOwnCompositor) {
++    const bool airc_hold = airc_hold_on_hide_ && new_state == HasNoCompositor;
++    // Airc: ResetNSView drops the widget's CALayerParams; a held hide keeps
++    // them for GetLastCALayerParams.
++    std::optional<gfx::CALayerParams> airc_params;
++    if (airc_hold) {
++      if (const gfx::CALayerParams* params =
++              recyclable_compositor_->widget()->GetCALayerParams()) {
++        airc_params = params->CloneWithoutFence();
++      }
++    }
      recyclable_compositor_->widget()->ResetNSView();
 -    recyclable_compositor_->compositor()->SetRootLayer(nullptr);
 -    recyclable_compositor_.reset();
-+    if (airc_hold_on_hide_ && new_state == HasNoCompositor) {
++    if (airc_hold) {
 +      // Airc: a navigation to a new RenderWidgetHostView hides the old view in
 +      // its commit task; destroying its compositor empties the old CAContext
 +      // in the GPU process at once, while the new view's CALayerHost only
@@ -82,6 +141,8 @@
 +      recyclable_compositor_->Suspend();
 +      recyclable_compositor_->compositor()->SetRootLayer(nullptr);
 +      ui::RecyclableCompositorMac* held = recyclable_compositor_.get();
++      airc_held_ca_layer_params_ = std::move(airc_params);
++      airc_held_compositor_ = reinterpret_cast<uintptr_t>(held);
 +      AircHeldCompositors().push_back(std::move(recyclable_compositor_));
 +      base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
 +          FROM_HERE, base::BindOnce(&AircReleaseHeldCompositor, held),
@@ -93,7 +154,17 @@
    }
  
    // The compositor is now detached. If this is the target state, we're done.
-@@ -301,6 +340,8 @@
+@@ -272,6 +343,9 @@
+     state_ = UseParentLayerCompositor;
+   }
+   if (new_state == HasOwnCompositor) {
++    // Airc: shown again; its own compositor's frames are the last ones now.
++    airc_held_ca_layer_params_.reset();
++    airc_held_compositor_ = 0;
+     recyclable_compositor_ = std::make_unique<ui::RecyclableCompositorMac>(
+         content::GetContextFactory());
+     display::ScreenInfo current = client_->GetCurrentScreenInfo();
+@@ -301,6 +375,8 @@
      BrowserCompositorMac* browser_compositor = *GetBrowserCompositors().begin();
      browser_compositor->client_->DestroyCompositorForShutdown();
    }
```
