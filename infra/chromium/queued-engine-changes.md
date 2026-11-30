# Engine changes queued for the next engine build

Changes to `engine/` that don't justify a relink by themselves. Any commit under `engine/` reopens the Chromium
release review, so they wait here and ride with the next engine build (a Chromium update or other engine work). The
agent doing that build applies them, relinks once, and removes them from this file in the same commit. (Not
`pending-update.md`: that one is the watcher's generated, untracked dispatch brief.)


## Ordinary launches skip the signature check of the test gate (launchgap, 2026-11-30)

Why: every browser-process launch decides the engine test gate on the main thread in PreSandboxStartup
(`InitializeTestGateAtStartup`), and `TestGateRefusal()` asked `SignedForDistribution()` first. In a signed build that
is `SecCodeCheckValidity` with a Developer ID requirement, i.e. a certificate trust evaluation before the app's
WindowServer connection. The shipped 0.1.73's unified log shows it (SecKeyVerifySignature, SecTrustEvaluateIfNecessary
and Security's "should not be called on the main thread" runtime issues, absent in test builds) costing ~20–40 ms
between `main` and the first WindowServer connection; the same check run off-UI against the shipped bundle takes
13–30 ms per process (2 ms for an ad-hoc test build). A person's launch never has `--use-mock-keychain`, so it can be
refused without the signature check.

What: check the mock keychain and the scratch data dir first, the signature last. All three must still hold for a test
instance, so the gate refuses exactly the same launches (only the logged reason can change for a launch that fails
several). No Chromium patch. Checked: `-fsyntax-only` with out/AircOfficial's own compile command on the build Mac
(2026-11-30, SYNTAX-OK). After the relink: launchab.py (infra/perf/README.md) on the signed build, shipped vs new;
the Security messages must be gone from an ordinary launch's log.

```diff
diff --git a/engine/core/airc_launch_switches.cc b/engine/core/airc_launch_switches.cc
index 33bfdfb0..e8cfa37e 100644
--- a/engine/core/airc_launch_switches.cc
+++ b/engine/core/airc_launch_switches.cc
@@ -97,15 +97,21 @@ std::string TestGateRefusal() {
   if (!BrowserProcess()) {
     return "not the browser process";
   }
-  if (SignedForDistribution()) {
-    return "signed for distribution";
-  }
+  // Cheap checks first: every ordinary launch takes this decision on the main
+  // thread (PreSandboxStartup), and a person's launch never has the mock
+  // keychain, so it never pays for the signature check below. That check
+  // evaluates the Developer ID certificate chain (SecCodeCheckValidity and
+  // trust): 20-40 ms before the first window in signed builds (launchgap,
+  // 2026-11-30). Every condition still has to hold for a test instance.
   if (!CommandLine().HasSwitch(os_crypt::switches::kUseMockKeychain)) {
     return "not on the mock keychain";
   }
   if (!UserDataDirIsScratch()) {
     return "--user-data-dir isn't the scratch data dir's Chromium folder";
   }
+  if (SignedForDistribution()) {
+    return "signed for distribution";
+  }
   return std::string();
 }
```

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
