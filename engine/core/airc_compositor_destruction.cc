// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#include "airc/core/airc_compositor_hooks.h"

#include <set>

#include "base/check.h"
#include "base/command_line.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "content/public/browser/browser_thread.h"
#include "ui/accelerated_widget_mac/ca_layer_frame_sink.h"
#include "ui/compositor/compositor.h"
#include "ui/compositor/compositor_observer.h"

namespace airc {
namespace {

// Only BrowserCompositorMac's own RecyclableCompositorMac instances opt out.
// Views/window compositors and parent-layer compositors keep upstream policy.
// The observer removes identities before memory can be reused; the registry
// retains neither compositors nor tabs, frames, profiles or GPU resources.
class MacTabCompositors final : public ui::CompositorObserver {
 public:
  void Add(ui::Compositor* compositor) {
    DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
    CHECK(ui::CALayerFrameSink::FromAcceleratedWidget(compositor->widget()));
    CHECK(compositors_.insert(compositor).second);
    compositor->AddObserver(this);
  }

  bool Contains(ui::Compositor* compositor) const {
    DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
    return compositors_.contains(compositor);
  }

  void OnCompositingShuttingDown(ui::Compositor* compositor) override {
    DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
    compositor->RemoveObserver(this);
    CHECK(compositors_.erase(compositor) == 1u);
  }

 private:
  std::set<raw_ptr<ui::Compositor>> compositors_;
};

MacTabCompositors& TabCompositors() {
  static base::NoDestructor<MacTabCompositors> compositors;
  return *compositors;
}

void RegisterMacTabCompositor(ui::Compositor* compositor) {
  TabCompositors().Add(compositor);
}

bool WaitForMacCompositorDestruction(ui::Compositor* compositor) {
  // The GPU owns this compositor's CAContext and layers. Its widget is a
  // monotonic routing ID, not an NSWindow or a browser-owned GPU drawable.
  // InvalidateFrameSinkId already destroys the root on Viz's ordered pipe;
  // late CALayer messages find no widget after its destructor unregisters it.
  // There is no native-window lifetime to protect with the preceding sync IPC.
  return !TabCompositors().Contains(compositor);
}

}  // namespace

void InstallMacCompositorDestructionPolicy() {
  // Same-binary control and operational rollback. Only changes the wait:
  // visibility, frame eviction, discard and patch 042 holds stay upstream.
  if (base::CommandLine::ForCurrentProcess()->HasSwitch(
          "airc-sync-tab-compositor-destruction")) {
    return;
  }
  content::g_airc_browser_compositor_created = &RegisterMacTabCompositor;
  content::g_airc_wait_for_mac_compositor_destruction =
      &WaitForMacCompositorDestruction;
}

}  // namespace airc
