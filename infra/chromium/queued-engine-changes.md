# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)

## extaccess (2026-12-04): extension on/off/remove in place, options URL

The app's Extensions list (apps/browser/Sources/Airc/Browser/Extensions.swift) turns extensions off through
`disableBlockingExtension:profile:` today. Turning one on and removing it open its row on chrome://extensions until
the engine has the calls below; the app looks them up at run time (`ChromiumEngine.callProfile`, `responds(to:)`), so
no app change is needed when they land. After the build: run `--script extaccess` on Chromium; its "turn on in place"
and "remove in place" cases stop saying SKIP.

`engine/core/public/Airc.h`, after `@interface AircProfile (ExtensionTesting)`:

```objc
// extaccess: the person's own choices from Airc's Extensions list (the app confirms a removal first). Each returns
// @YES when done, @NO when policy forbids it or the extension isn't installed. Main thread.
@interface AircProfile (ExtensionManagement)
- (NSNumber*)enableExtension:(NSString*)extensionID;
- (NSNumber*)uninstallExtension:(NSString*)extensionID;
@end
```

`engine/core/airc_blocking.mm` (it already includes the registrar, registry, system and management policy):

```objc
@implementation AircProfile (ExtensionManagement)
- (NSNumber*)enableExtension:(NSString*)extensionID {
  if (!self.chromeProfile || self.chromeProfile->IsOffTheRecord()) return @NO;
  auto* context = self.chromeProfile; auto id = base::SysNSStringToUTF8(extensionID);
  auto* registry = extensions::ExtensionRegistry::Get(context);
  auto* extension = registry->disabled_extensions().GetByID(id);
  auto* system = extensions::ExtensionSystem::Get(context);
  if (!extension || !system || system->management_policy()->MustRemainDisabled(extension, nullptr)) return @NO;
  extensions::ExtensionRegistrar::Get(context)->EnableExtension(id);
  return @(registry->enabled_extensions().Contains(id));
}
- (NSNumber*)uninstallExtension:(NSString*)extensionID {
  if (!self.chromeProfile || self.chromeProfile->IsOffTheRecord()) return @NO;
  auto* context = self.chromeProfile; auto id = base::SysNSStringToUTF8(extensionID);
  auto* extension = extensions::ExtensionRegistry::Get(context)->GetInstalledExtension(id);
  auto* system = extensions::ExtensionSystem::Get(context);
  if (!extension || !system || system->management_policy()->MustRemainInstalled(extension, nullptr)) return @NO;
  std::u16string error;
  return @(extensions::ExtensionRegistrar::Get(context)->UninstallExtension(
      id, extensions::UNINSTALL_REASON_USER_INITIATED, &error));
}
@end
```
(plus `#include "extensions/browser/uninstall_reason.h"`).

`engine/core/airc_host_api.mm`, `-[AircProfile extensions]`: add the options page to each entry, so the list's
Settings… opens it directly instead of the extension's chrome://extensions row:

```objc
const GURL& options = extensions::OptionsPageInfo::GetOptionsPage(extension.get());
// … @"optionsURL": options.is_valid() ? base::SysUTF8ToNSString(options.spec()) : @"",
```
(plus `#include "extensions/common/manifest_handlers/options_page_info.h"`).

## quithang: raise background workers when shutdown starts (lead OK 2026-12-06)

From artifacts/quithang/REPORT.md (copied below; not compiled or tested yet). App-side fix 4fbda422 already removed the 10 s watchdog quits; this shortens the remaining 1-4 s network-service exit under load.

## Proposed engine change (not made; needs an engine build)

In `base/task/thread_pool` (every process, so it also covers the network service): when shutdown starts on Mac
(`ThreadGroupImpl::OnShutdownStarted`), apply `pthread_override_qos_class_start_np(worker pthread,
QOS_CLASS_USER_INITIATED, 0)` to every worker of the background group, the same mechanism as QuitPriority. This
should remove the remaining 1–4 s network-service tail. It is not compiled or tested; it should be reviewed before
it goes into `infra/chromium/queued-engine-changes.md`.

