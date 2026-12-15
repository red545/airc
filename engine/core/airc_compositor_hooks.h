// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#ifndef AIRC_CORE_AIRC_COMPOSITOR_HOOKS_H_
#define AIRC_CORE_AIRC_COMPOSITOR_HOOKS_H_

namespace ui {
class Compositor;
}

namespace content {
// Patch 046: nullptr preserves Chromium's compositor lifetime policy. Both
// callbacks run on the browser UI thread. Registration owns no compositor.
extern void (*g_airc_browser_compositor_created)(ui::Compositor*);
extern bool (*g_airc_wait_for_mac_compositor_destruction)(ui::Compositor*);
}

namespace airc {
void InstallMacCompositorDestructionPolicy();
}

#endif  // AIRC_CORE_AIRC_COMPOSITOR_HOOKS_H_
