# POC 4I — Implementation: mirror architecture + first big virtual monitor
# Prompt for Xcode Claude Code Extension

Paste into the Claude Code extension in Xcode (NOT the desktop app).

Project: `<repo-root>/`,
Swift app `poc-swift-display/XrealPOC2/` (repo clean at `6740a24`).

READ FIRST (mandatory):
1. `poc-swift-display/XrealPOC2/POC4I_PROBE_NOTES.md` — the verified
   architecture and ALL the macOS 26.5 sharp edges. This file is the law for
   this session; every "design consequence" and trap in it applies.
2. `planning/xreal-mac-app-pocs.md` §"Current active work" (bottom of the
   Status section) — scope and product expectation.
3. `poc-swift-display/XrealPOC2/FIX1_NOTES.md` — the guardian this session
   extends.

## Scope (one unknown per POC — respect it)

Productize the mirror architecture end-to-end with EXACTLY ONE big content
monitor. Out of scope: multi-monitor, floating windows, cursor confinement,
config UI, first-run wizard (all 4J). The unknown this POC resolves: "does
the full chain — content virtual display → SCK capture → AR quad → compositor
virtual → hardware mirror → glasses — work as a daily-usable workspace?"

## Target end state

App launch with glasses connected does, in order (probe 4 rule: ALL topology
work before anything else, no capture anywhere):

1. FIX-1 guardian normalizes (as today).
2. Create the **compositor virtual display**: 3840×1080@60 LoDPI, fixed
   product identity (pick vendor/product/serial constants; name it something
   product-like, e.g. "Xreal Compositor"), parked far corner.
3. Create the **content virtual display**: 5120×1440 HiDPI (10240×2880
   backing), fixed distinct identity (e.g. "Xreal Monitor 1"), parked.
4. Post-creation normalization pass (probe finding: 26.5 hijacks the Samsung
   into mirroring new virtuals — un-hijack, restore origins, persist).
5. Glasses hardware-mirror the compositor (`CGConfigureDisplayMirrorOfDisplay`),
   promote the existing `POC4I_MIRROR=1` scaffolding to the real flow —
   remove the env-var gate and DELETE the CGDisplayCapture attach path
   (shield window, capture calls, post-capture self-checks). Git history and
   POC4H notes preserve it; do not keep dead code behind flags.
6. Render window (stereo AR) on the compositor virtual, as in probe 7.
7. ScreenCapture now targets the **content virtual** (not the main display)
   — **at native pixels** (cfg.width/height = SCDisplay points × 2 for the
   HiDPI content display; this folds in audit AV-4/H4 — text sharpness is
   the whole point of a 5120×1440 monitor). Verify SCK routing is correct
   with TWO virtual displays live (FB17797423 re-check in the real config).
8. The world-locked quad shows the content monitor; `=`/`-` resize and `R`
   recenter work as before.

Teardown (quit and unplug): release mirrors with same-transaction mode
restore (probe trap 2), release virtual displays with deliberate reference
scoping (probe 10 sharp edge), run a final normalization (scramble replay
fires on our own teardown — probe extra finding 1), leave the user's real
displays exactly as before launch.

Hardening required by the probes (do these, they're cheap):
- Identify ALL displays by vendor/model fingerprint, never resolution
  (glasses = 13895/12597; CG queries lie after mirror transactions). This
  closes the AV-1 side observation on `findGlassesCGDisplay()`.
- Launch-time check: if the main display's refresh ≠ 60 Hz, log loudly and
  (if it's the LG silent-50 case) restore 60 as FIX-1 does for modes
  (PACE-1 companion; full pacing fix stays deferred).
- AV6 timing: keep the collector; expect `skipped` on the virtual display
  (known limitation) — callback cadence is the metric for now. Note it, do
  not chase it.

## Wear-test (user participating) — exit criteria

1. Cold launch, glasses connected (both SBS states across runs): AR live in
   a few seconds, no manual fixes, LG stays main, Samsung untouched.
2. **Hiding:** glasses absent from System Settings' active arrangement,
   `NSScreen`, SCK enumeration, and cursor cannot occupy them as a distinct
   display. The compositor/content virtuals ARE visible — expected, record
   how intrusive it feels (4J input).
3. **The product moment:** user drags a real app window (e.g. Chrome) onto
   "Xreal Monitor 1", makes it full screen, and READS it in the glasses —
   turning their head to reach the edges of 5120×1440. Text legibility
   verdict from the user, verbatim.
4. World-lock, resize, recenter all behave as before (no regression from
   losing the direct render path).
5. Unplug mid-session → clean teardown; replug → full recovery (FFIWorkThread
   + guardian already handle this; verify in the new architecture).
6. Quit → displays exactly as pre-launch (no stuck modes, no leftover
   virtuals, no scramble).

## Wrap-up

Write `poc-swift-display/XrealPOC2/POC4I_NOTES.md`: what landed, per-criterion
results with user quotes, surprises, and what 4J inherits (cursor-wandering
annoyance level, virtual-display visibility, telemetry gap). Ask the user
for commit approval. If any criterion fails, no commit of partial product
code without asking — notes always get written.
