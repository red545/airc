# Mac tab compositor destruction

Patch 046 removes the synchronous GPU-process destruction wait for the
`RecyclableCompositorMac` owned by `BrowserCompositorMac`. Hiding a tab still
detaches and destroys its browser compositor immediately. Viz destroys its
root through the existing ordered `InvalidateFrameSinkId` message. There is
no delayed-hide timer or cache of hidden tabs.

## Scope and lifetime

Two hooks register each newly created per-view compositor and choose the
existing `CreateRootCompositorFrameSink(maybe_wait_on_destruction)` argument.
The policy lives in `engine/core/airc_compositor_destruction.cc`. Its registry
observes destruction, owns no resources, and removes an identity at the start
of the compositor destructor. Address reuse cannot opt an unrelated compositor
out. GPU-context recreation queries the same live identity again.

Only registered Mac per-view compositors skip the wait. Unregistered native
window/Views compositors, parent-layer compositors, and other platforms keep
Chromium's policy. The patch does not change `WasHidden`, frame eviction,
discard eligibility, profile ownership, PiP, fullscreen, or the 250 ms
live-card frame hold in patch 042. Docked DevTools uses the same per-view
compositor lifetime as other hosted WebContents.

The M160 lifetime contract is different from the HWND/XWindow case that
requires synchronous teardown:

- `AcceleratedWidgetMac` allocates a monotonically increasing routing ID;
  it does not hand Viz a browser-owned platform window. Destruction removes
  that ID from the widget map, and `Get` tolerates late lookup.
- `HostDisplayClient` resolves incoming CALayer parameters through
  `CALayerFrameSink::FromAcceleratedWidget` and drops them when no widget exists.
  `RemoveCompositor` also destroys the display client before invalidation.
- `ImageTransportSurfaceOverlayMacEGL` owns its `CALayerTreeCoordinator` and
  GPU-side layer tree. Its Mac path does not dereference a browser NSView or
  NSWindow while drawing or destroying the surface.
- `FrameSinkManagerImpl::InvalidateFrameSinkId` erases the root sink and its
  registration. The optimization removes only the preceding synchronous
  `DestroyCompositorFrameSink`; it retains invalidation and its ordering.

The registry adds one pointer entry per live registered compositor, removed
on destruction, rather than one retained compositor per hidden tab. GPU
invalidation is asynchronous, so queued work must still be checked under rapid
switching and many-tab workloads; the absence of a browser cache alone is not
a measured GPU-memory bound.

## Control and qualification

`--airc-sync-tab-compositor-destruction` leaves both hooks unset at startup and
restores synchronous teardown in the same binary. It does not relax the engine
test gate. Use it as the A arm, with the default as B, in foreground ABBA runs
with fresh bundle clones. Include main-thread busy time between switches and
stack attribution, not just the time inside the hide call.

M160 qualification used the same binary for both arms. Sampled synchronous
destruction averaged 83 and 99 ms per switch in the two control arms and zero
in both candidate arms. Foreground presentation medians were 182 versus
111 ms. The instrumented inclusive mean did not improve on the degraded window
server, so the targeted wait reduction is not a claim about total mean work.

All 29 applicable application cases passed across two profiles, along with the
117-line standalone engine gate, five host acceptance groups and both public
builds. In the 32-tab stress ABBA, all GPU processes survived and all requested
document identities were retained. Mean total physical footprint after settling
was 1015 MB for control and 1006 MB for candidate, falling to 308 and 305 MB after
closing 30 tabs. Capture-image buffers were released before those idle samples.

The no-flash assertions failed in both arms on the degraded window server.
Landing was accepted by control/candidate parity; this does not establish zero
flashes on a healthy session. One fresh no-flash stress ABBA is still owed after
the build Mac reboots. If the candidate is worse than control there, restore
synchronous policy with `--airc-sync-tab-compositor-destruction` while the
regression is investigated. Keep the failed raw assertions as evidence.

Qualification must cover switching without blank/stale frames, 30 or more tabs
and memory recovery, two profiles, ordinary and protected discard, docked
DevTools, PiP, fullscreen, clean shutdown and GPU-process survival. Run the
engine test-gate cases and acceptance tests. Compare paired runs if the window
server is degraded; do not certify absolute timing budgets from those runs.

## Rebase

This adds one concern patch (44 total), modifies two upstream files, and adds
one newly touched file (87 total). The existing browser-compositor hunks run
after patch 042; no 042 hunk or retained-frame behavior is replaced. There is no
public per-compositor destruction-policy delegate or production creation
observer, so those two short hooks are the remaining upstream seams. Strict
before/after hashes cover the combined result. Preserve the three-attempt /
two-hour conflict limit in `rebase.md`; re-review the Mac drawable, late-message
and invalidation contracts if any of them change upstream.
