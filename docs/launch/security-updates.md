# Chromium security reviews

## Review 2026-12-13 — Chromium 160.0.8195.20

Mac Extended Stable moved from 156.0.8078.149 to **160.0.8195.20**.
The [December 9 early Stable post](https://chromereleases.googleblog.com/2026/12/early-stable-update-for-desktop_01645175185.html)
spells its Windows/Mac versions `160.0.8195.19/.20`; an exact-version search can
miss the second version. It supplies no M160 CVE list. At review time no separate
M160 Extended post was found. Missing disclosure is not evidence that the update
has no security fixes.

The intervening M157–159 desktop posts disclose **1,009 distinct CVEs**:

| Upstream versions | Disclosed CVEs | Primary source |
| --- | ---: | --- |
| 157.0.8103.38/.39 | 211 | [November 3](https://chromereleases.googleblog.com/2026/11/stable-channel-update-for-desktop.html) |
| 157.0.8103.50/.51 | 8 | [November 9](https://chromereleases.googleblog.com/2026/11/stable-channel-update-for-desktop_018223192.html) |
| 157.0.8103.78/.79 | 83 | [November 11](https://chromereleases.googleblog.com/2026/11/stable-channel-update-for-desktop_01744469280.html) |
| 158.0.8127.36/.37 | 204 | [November 17](https://chromereleases.googleblog.com/2026/11/stable-channel-update-for-desktop_01699533288.html) |
| 158.0.8127.88/.89 | 1 | [November 23](https://chromereleases.googleblog.com/2026/11/stable-channel-update-for-desktop_01734282054.html) |
| 158.0.8127.107/.108 | 229 | [December 1](https://chromereleases.googleblog.com/2026/12/stable-channel-update-for-desktop.html) |
| 159.0.8154.58/.59 | 273 | [December 8](https://chromereleases.googleblog.com/2026/12/stable-channel-update-for-desktop_01009249016.html) |

These are disclosure counts, not 1,009 newly exposed vulnerabilities in Airc's
previous pin. Extended Stable already received backports, platform applicability
varies, and the complete backport mapping remains unresolved. The review retains
the individual CVE index and original post content; all fourteen Stable/early
Stable posts checked for these majors were unchanged on December 13.

The November 9 post reports exploitation of **CVE-2026-125350**, an XML
use-after-free. That issue is **already fixed in 156.0.8078.149**:
the [M156 backport](https://chromium.googlesource.com/chromium/src/+/2ad9b7f5a86846e0b264090723a6a78964bb84c4)
landed in 156.0.8078.96. The complete affected
`third_party/libxslt/src/libxslt/pattern.c` in .149 matches that fixed revision,
Git blob `019a5cebbb31e576a376aa3470b7811fadb62323`, SHA-256
`2de1355e604497c37b923a61cab86b77b4636092d74e0d318b7fa72d62504ed4`.
The other reviewed posts contain no exploitation notice. This does not establish
that undisclosed exploitation is absent or that every M160 fix has been mapped.

M160 also changes Safe Storage key selection for custom data roots. Airc keeps
its own guarded v10 writer and registers v11 for reads during the rollback
window; it does not disable upstream protection globally. See
[the migration contracts](../rebase.md#m160-migration-contracts). Reverse
ciphertext compatibility never permits opening an entire migrated profile with
an older engine.

## Review 2026-11-07

**Recommendation: no action on the engine pin for this alert.** The live Mac
[Extended feed](https://chromiumdash.appspot.com/fetch_releases?channel=Extended&platform=Mac&num=5)
still reports **156.0.8078.88**, matching `CHROMIUM_VERSION`. No newer 156 Extended
tag was returned. This is a source-release review, not verification of a shipped binary.

The matched [November 3 Extended Stable post](https://chromereleases.googleblog.com/2026/11/extended-stable-update-for-desktop.html)
announces that exact version with 55 CVEs: **3 Critical, 49 High, 2 Medium, 1 Low**.
They apply to the 156 branch and are included upstream in the pinned release;
the alert does not identify a missing update. Neither this post nor the three
component-detail posts below states that an exploit exists in the wild. That is
absence of a published exploitation notice, not proof that exploitation is impossible.

The Critical CVEs are CVE-2026-118306 (FileSystem), CVE-2026-121156 (Dawn), and
CVE-2026-76024 (MediaStream). The Medium CVEs are CVE-2026-119272 (FileSystem) and
CVE-2026-121135 (Platform); the Low CVE is CVE-2026-121141 (Editing).
Component names come from matching CVE identifiers in the
[October 27](https://chromereleases.googleblog.com/2026/10/stable-channel-update-for-desktop_0562499947.html),
[October 29](https://chromereleases.googleblog.com/2026/10/stable-channel-update-for-desktop_02107719452.html),
and [November 3 Stable posts](https://chromereleases.googleblog.com/2026/11/stable-channel-update-for-desktop.html).
The Extended post itself gives severity and identifiers, but no component names.

### Patch exposure

The working series at review contains 28 patches touching 61 unique upstream
files; the introductory counts in `engine/README.md` are historical. Inspect the
current series again before updating: engine work continues independently.

- **Autofill (CVE-2026-76026): direct component overlap.** `006-autofill.patch`
  changes popup notification and address-promo handling; `025-password-picker.patch`
  routes password suggestions through the host in `chrome_autofill_client.cc`.
  Retest origin/frame identity and stale suggestions on a future respin.
- **Extensions (CVE-2026-121250): direct component overlap.** Patches 010–012,
  014–015, 017 and 020 touch DNR, windows/install UI, actions/shortcuts, extension
  storage and user-script readiness. Retest permission and lifetime boundaries.
- **FileSystem: adjacent permission UI.** `005-permissions.patch` rehosts the
  file-system-access restore prompt; it does not patch the storage backend.
  **Quota: different implementation.** `017-extension-quota.patch` changes
  extension settings quotas, not `storage/browser/quota`.
- **Navigation/Input: adjacent host hooks.** Patch 020 changes navigation-throttle
  timing, 007 changes renderer-view opacity, and 026 changes Mac PiP event/capture
  handling. A component label alone cannot establish a vulnerable-file match.
- **No direct implementation patches** under V8, Skia, Dawn, ANGLE, WebRTC,
  Blink (including MediaStream, WebAudio, DOM, Frames, Editing, Animation,
  GarbageCollection, Images and Controls), GPU, Network, CacheStorage, Printing,
  PowerBookmarks or DevTools. Broad Desktop, Platform and Modularization labels
  are insufficient to resolve exact overlap with browser startup/window hooks.

This establishes component exposure, not a CVE fix-hunk audit. At least the Autofill
issue's public page requires sign-in, and the post provides no usable change-log
link. No claim is made that all security fix files were inspected or that the
patches cannot regress upstream security. Airc embeds these components even when
the Swift shell owns their UI; do not mark CVEs inapplicable on that basis.

### Dates and next update

**158 is not the next Extended milestone.** Since September 8, 2026, Stable has a
two-week major cadence; Google identifies **156 → 160** for Extended, which retains
an approximately eight-week cadence and weekly security refreshes.
See the [cadence announcement](https://developer.chrome.com/blog/chrome-two-week-start)
and [Extended channel policy](https://support.google.com/chrome/a/answer/16942104?hl=en).
Do not infer Extended eligibility from an even milestone number.

- 156 Stable/Extended began October 20, 2026. Its next scheduled refresh is
  November 10, 2026 ([156 schedule](https://chromiumdash.appspot.com/fetch_milestone_schedule?mstone=156)).
- 158.0.8127.18 is Early Stable (November 4); full Stable is scheduled for
  November 17, 2026 ([158 schedule](https://chromiumdash.appspot.com/fetch_milestone_schedule?mstone=158)).
  There is no scheduled 158 Extended promotion in the published cadence.
- The fetched [160 schedule](https://chromiumdash.appspot.com/fetch_milestone_schedule?mstone=160)
  gives Early Stable December 9, 2026 and full Stable January 5, 2027. Use that
  current milestone schedule as a provisional planning date, not an actual
  Extended release announcement. Eight-week arithmetic alone would give
  December 15; do not promise that date. Confirm the Mac Extended feed at promotion.

Continue the six-hour watcher. Review the November 10 refresh when published.
Prepare the next major around the confirmed Extended target, not an automatic
158 rebase. If a later 156 security respin appears, follow `engine/README.md` and
`docs/rebase.md`:

1. Confirm the target on Mac Extended and review its CVEs; claim a single engine
   owner and a stable snapshot of the patch series.
2. Prepare a disposable Linux candidate with `infra/chromium/update.sh <version>`;
   review patch/header reports without changing the shared mirror.
3. In assigned update work, update the pin, inspect changed upstream files and
   refresh exact patch context/hashes only after review. Run strict apply checks,
   scratch/idempotence tests and refresh the Public Suffix List as documented.
4. Coordinate the build Mac, sync the verified tag/dependencies, apply/check and
   run `engine/build.sh --start` using the build owner's release configuration.
   Require actual build success, host/adapter isolation and restart acceptance,
   app tests and performance comparison. Keep media tests synthetic; no OS capture
   prompts or owner profiles.
5. Qualify signing, notarization and update-from-N-1 before separately authorized
   promotion. Never downgrade migrated profiles.

A same-branch respin should have lower API drift than a major rebase, but risk is
not zero: exact whole-file hashes reject unrelated upstream edits, and Autofill,
Extensions and permission hooks warrant focused review. No newer tag was available
to measure conflicts. No update preparation, build, rebase or Mac work ran here.

## Acknowledging a reviewed post

`infra/chromium/watch.py` searches blog bodies for the exact newer Extended
versions (or the latest version when already current). The previous unconditional
non-urgent status made the same post require review every six hours.

`infra/chromium/reviewed-posts.json` records reviewed URL, exact Airc pin, SHA-256 of
the feed's original `content.$t` UTF-8 bytes, review date and a note link. After a
human/agent review, copy the `content_sha256` from a fresh `state.json`, document the
decision here and commit the record. Never acknowledge based only on a version match.

Only a nonempty, error-free set of matching acknowledged entries reports
`Security: reviewed`. Entries, text and CVEs remain visible. A changed URL, post
body or pin, an additional unreviewed match, missing results or a fetch/registry
error requires review again. Exploitation evidence always remains `urgent`, even
with a matching acknowledgement. Reviewed status does not suppress newer-version
detection or a pending update brief and is not a security certification.

Offline regression checks: `python3 -m unittest discover -s infra/chromium -v`.
Refresh live state with `python3 infra/chromium/watch.py`; historical logs are kept.

## Review 2026-12-09

**Update the pin from 156.0.8078.129 to 156.0.8078.149.** The
[December 8 Extended Stable post](https://chromereleases.googleblog.com/2026/12/extended-stable-update-for-desktop_01679392821.html)
now lists 25 security fixes: **3 Critical, 21 High and 1 Medium**. This list covers
Windows and Mac together; it is not a count of 25 independently confirmed Mac
vulnerabilities. The USB fix below is in the Windows implementation. The post
contains no exploitation-in-the-wild notice at review time.

All 25 listed bug IDs match fixes between the old and new pins: 21 in Chromium's
forward commits and four in the dependency rolls. Descriptions are joined by CVE
and bug ID to Google's [December 1 Stable post](https://chromereleases.googleblog.com/2026/12/stable-channel-update-for-desktop.html)
and [December 8 Stable post](https://chromereleases.googleblog.com/2026/12/stable-channel-update-for-desktop_01009249016.html);
this does not assume equal security coverage between Stable and Extended.

| CVE | Severity | Published description | Backport |
| --- | --- | --- | --- |
| CVE-2026-141683 | Critical | Use after free in Canvas | [Chromium 6acbabef17](https://chromium.googlesource.com/chromium/src/+/6acbabef170f43618920fcc4a0ef4c3574f1ea1d) |
| CVE-2026-141692 | Critical | Out of bounds write in ANGLE | [angle 0e47c3f287](https://chromium.googlesource.com/angle/angle/+/0e47c3f287c58e815397e141ceaaa2531080c61b) |
| CVE-2026-147989 | Critical | Use of uninitialized variable in Dawn | [dawn e6115f5d27](https://dawn.googlesource.com/dawn/+/e6115f5d278304e3345def4a76eb2ce82b63684f) |
| CVE-2026-141685 | High | Use after free in Input | [Chromium ef19fe940a](https://chromium.googlesource.com/chromium/src/+/ef19fe940a466b9986b1b6fa6853b92083e73f7a) |
| CVE-2026-141717 | High | Use after free in Forms | [Chromium 2f54ac0592](https://chromium.googlesource.com/chromium/src/+/2f54ac059205a4343e252e14605078188ac4bb4c) |
| CVE-2026-141724 | High | Use after free in DOM | [Chromium fe2586efd2](https://chromium.googlesource.com/chromium/src/+/fe2586efd210b2ba3760afac374715c436047832) |
| CVE-2026-141752 | High | Use after free in Forms | [Chromium 2f54ac0592](https://chromium.googlesource.com/chromium/src/+/2f54ac059205a4343e252e14605078188ac4bb4c) |
| CVE-2026-141765 | High | Use after free in Forms | [Chromium 8efd98db9a](https://chromium.googlesource.com/chromium/src/+/8efd98db9a86e0fc8487e35a9269fc913b82dea1), [Chromium b0dfd87201](https://chromium.googlesource.com/chromium/src/+/b0dfd87201ba39c677948b44b27dc4308c91e348) |
| CVE-2026-141830 | High | Use after free in Payments | [Chromium 3f90ac8570](https://chromium.googlesource.com/chromium/src/+/3f90ac8570d70bc683e94d71101304fb32a0cf0f) |
| CVE-2026-141875 | High | Use after free in Layout | [Chromium 1014047ffa](https://chromium.googlesource.com/chromium/src/+/1014047ffad4af645b56d0bc82743272250ce555) |
| CVE-2026-147890 | High | Use after free in USB | [Chromium fe71858aad](https://chromium.googlesource.com/chromium/src/+/fe71858aadd9bc546c9261a882cb3c4a01c75f2c) |
| CVE-2026-147903 | High | Use of released resource in Skia | [skia cb12317334](https://skia.googlesource.com/skia/+/cb12317334da12602f8c5eea76514e500f08c426) |
| CVE-2026-147911 | High | Use after free in DNS | [Chromium febcf6bda6](https://chromium.googlesource.com/chromium/src/+/febcf6bda6d7ced1d82c933563ba86dc3465ac3b) |
| CVE-2026-147930 | High | Missing authorization in ReaderMode | [Chromium 3a9a3c447b](https://chromium.googlesource.com/chromium/src/+/3a9a3c447bf2b5dcf8d54bf9781bdcf225df1240), [Chromium a26a319cf0](https://chromium.googlesource.com/chromium/src/+/a26a319cf03218f2bc55639d543dacc58c60d34c) |
| CVE-2026-147931 | High | Buffer overflow in Fonts | [Chromium f8164d1c76](https://chromium.googlesource.com/chromium/src/+/f8164d1c76da379abc5f15971b841d036870bb9e) |
| CVE-2026-147966 | High | Use after free in DOM | [Chromium ca4b7a95d5](https://chromium.googlesource.com/chromium/src/+/ca4b7a95d5b0e87c837de645f8f914cee5962d76) |
| CVE-2026-147984 | High | Out of bounds read in CSS | [Chromium 9ac3aac771](https://chromium.googlesource.com/chromium/src/+/9ac3aac771bcaf7325f09f7eba783bbacd92f329) |
| CVE-2026-147996 | High | Out of bounds write in GPU | [Chromium 53eef8bb25](https://chromium.googlesource.com/chromium/src/+/53eef8bb250c4dd80b5c61f37a4dbbf0e834aeb5) |
| CVE-2026-148024 | High | Security issue in CacheStorage | [Chromium 5126cc44d1](https://chromium.googlesource.com/chromium/src/+/5126cc44d1b62b7f30dec0d04405595927288b3c) |
| CVE-2026-148026 | High | Incorrect authorization in Cache | [Chromium 8b948b85fb](https://chromium.googlesource.com/chromium/src/+/8b948b85fbfaa650c65d2aec46379ab160d884e5) |
| CVE-2026-148052 | High | Use after free in MediaStream | [Chromium 8444227c12](https://chromium.googlesource.com/chromium/src/+/8444227c1212b06ead1d1f2298bead29cb8309c0) |
| CVE-2026-148062 | High | Missing authorization in Extensions | [Chromium c27ef66545](https://chromium.googlesource.com/chromium/src/+/c27ef66545f72168fe96d4a902aa4d95f1f028bc) |
| CVE-2026-148066 | High | Buffer overflow in ANGLE | [Chromium 53eef8bb25](https://chromium.googlesource.com/chromium/src/+/53eef8bb250c4dd80b5c61f37a4dbbf0e834aeb5) |
| CVE-2026-148088 | High | Improper output encoding in WebUI | [Chromium b5e22a13a1](https://chromium.googlesource.com/chromium/src/+/b5e22a13a1222a61d79443243caa86ca7648be75) |
| CVE-2026-141770 | Medium | Concurrent execution using shared resource with improper synchronization in V8 | [v8 32277c89ab](https://chromium.googlesource.com/v8/v8/+/32277c89abe92a15e587b790101f27f0ca3b87a2) |

The new Chromium revision is `9f3bdf990179fe1c34dbeb23fef51d8b854c6410`.
The `.129` → `.149` comparison contains 136 forward commits and no reverse-only
commits, retaining the previous source fixes. V8, Skia, ANGLE, Dawn and libvpx
pins changed. The Mac arm64 PGO profile pin did not change.

All 86 upstream files touched by the 44 active Airc patches are byte-identical
between these tags. Strict application, repeat application and drift refusal
checks passed. The retired browser-client hook remains context-exact; its
before/after hashes changed because upstream tightened MIME-handler permission
inheritance elsewhere in that file. No queued engine behavior change is included.

The reviewed Extended post content SHA-256 is
`d0120dadcc103ecc3c9dc8083ce0ea3f9ddc0a7be7d9d94f5bd98edebf8d4f69`
(the feed's original `content.$t` bytes, refreshed on December 9). The corresponding
`reviewed-posts.json` entry acknowledges this source review only. It is not a
newer-release exception or certification of a published binary. Changed post
content, new versions, fetch errors and exploitation notices continue to trigger
the watcher's normal review and update handling.
