# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)


## The spike host tolerates navigation callbacks during teardown (engine042, 2026-11-30)

`engine/host/main.mm`, `-[Host tabDidChangeURL:]`, inserts every tab into a saved-URL dictionary using
`item.profile.name` as the key. A navigation callback during `finish:` can arrive after a profile has been
cleared, causing an Objective-C nil-key exception. Guard both `item.profile.name.length` and `item.url`
before inserting. This is test-host cleanup code; it is not part of the shipped app or framework.

Observed while a synthetic QR qualification fixture timed out loading two profiles. The initial fixture used
single-threaded HTTPServer, which can stall behind Chromium's unused preconnection; use ThreadingHTTPServer
and pre-create the scratch Chromium directory (required by the engine-test gate).

Evidence: `artifacts/engine042/evidence/diagnostics/AircHost-2026-11-30-042135.ips`, stack
`-[Host tabDidChangeURL:]` → dictionary setObject with nil key during `finish:`; source unchanged from baseline.
With the corrected runner, both baseline and candidate original hosts instead reproduce a dialog timeout
at `kNotStarted`, followed by the teardown watchdog; samples are in `evidence/passkey-baseline-corrected`
and `evidence/passkey-candidate-corrected`. The nil-key exception itself did not recur in that comparison.
A private host copy with the nil guards compiles and avoids the exception, but the timeout remains.
A phone-only request reaches `kBlePermissionMac`; do not automate system permission approval.

Keep the watchdog and nil-key failure distinct. Investigate cancellation/shutdown before calling a future
QR run green. The lead's final qualification ruling is recorded in engine042's report.
