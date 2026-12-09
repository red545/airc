# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)

## PiP: Chromium's title, scrim and controls flash when a video PiP opens (pfgflakes, 2026-12-08)

`engine/core/airc_picture_in_picture.mm`, `InstallAppOverlay()`: right after
`video->ForceControlsVisibleForTesting(false, false)`, add
`if (SwitchOn("pipChromeHideNow")) video->FireEnableControlsAfterMoveTimerForTesting();`
(a public Views method next to the Force one; switch `pipChromeHideNow=off` restores the old behaviour).
The patch is in the pfgflakes report (`pip-chrome-hide-now.patch`).

Why: Chromium positions the PiP window while it creates it, so `VideoOverlayWindowViews` is usually still
`is_moving_` when the overlay is installed. While moving, `UpdateControlsVisibility` only queues the forced hidden
state, and each placement move (`PlacePipWindow`'s `setFrame`, the natural-size re-place) restarts the 100 ms
`enable_controls_after_move_timer_`. Chromium's title, top scrim and controls (counted by
`pictureInPictureState.chromeControls`) stay up until 100 ms after the last move: pipcontrols' 10 ms timeline on
the build Mac measured 479, 151, 269 and 109 ms after the window showed (one open 0 ms). pipcontrols-pfg's
"Chromium's own controls, title and scrim are hidden" samples at +500 ms, so it goes red when the flash outlasts
that (0.1.87 tail reruns). Ending the move pause applies the queued hidden state at once; later moves recompute
with the forced state, so they stay hidden. Verify with pipcontrols pfg C (its "chrome controls shown" note should
read 0 ms on every open) and pipcontrols bg C/W.
