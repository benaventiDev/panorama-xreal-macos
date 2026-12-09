# FIX-1 — Display-Arrangement Guardian — Prompt for Xcode Claude Code Extension

Paste into the Claude Code extension in Xcode (NOT the desktop app).
Run AFTER the POC 4H verification session (or in the same session if that one
is still open and the user agrees).

---

## Context

Project: `<repo-root>/`,
Swift app in `poc-swift-display/XrealPOC2/`. Read
`planning/xreal-mac-app-pocs.md` § "FIX-1" for the plan entry, and
`poc-swift-display/XrealPOC2/POC4F_AUTO_SETUP_NOTES.md` for the existing
auto-setup flow.

**User-reported problem (verbatim intent):** user has a 4K main display + a
secondary display. Plugging in the glasses randomly scrambles the config —
sometimes the glasses become the main screen, sometimes the main screen
mirrors the glasses, sometimes the secondary mirrors the glasses.
Non-deterministic. Secondary symptom: the app window sometimes shows up on a
normal screen instead of the glasses.

## Standing rules

- No commits without explicit user approval.
- Stay in scope: this session is FIX-1 only. Don't fix audit findings or start
  POC 4I.
- When unsure, stop and ask the user.

## Task

### Step 1 — Diagnose the identity hypothesis

Add temporary logging (or a small CLI probe) that prints, for every online
display: `CGDisplayID`, UUID (`CGDisplayCreateUUIDFromDisplayID`), vendor/model
numbers, resolution, `CGDisplayIsMain`, `CGDisplayMirrorsDisplay`. Have the
user do 2–3 unplug/replug cycles (with SBS on and off) and record whether the
glasses' UUID/fingerprint is stable across cycles. This confirms or kills the
"shifting identity" hypothesis and goes in the notes file either way.

### Step 2 — Implement the guardian

In the app (AppDelegate, before the 4H capture path takes ownership of the
glasses display), implement `normalizeDisplayConfiguration()`:

1. Identify the glasses display (existing `findGlassesCGDisplay()` logic) and
   the user's intended main display (the built-in/4K — in practice: the
   current main if it isn't the glasses, otherwise the largest non-glasses
   display; ask the user if this heuristic is wrong).
2. In one `CGBeginDisplayConfiguration`/`CGCompleteDisplayConfiguration`
   transaction:
   - Break ALL mirroring involving the glasses, in both directions
     (`CGConfigureDisplayMirrorOfDisplay(config, display, kCGNullDirectDisplay)`
     for every display mirroring the glasses AND for the glasses themselves).
   - Ensure the intended main display is main (its origin at (0,0) via
     `CGConfigureDisplayOrigin`).
   - Place the glasses as an extended display at a sane origin (e.g. to the
     right of the rightmost real display) so the cursor path is predictable
     until 4H capture removes them.
   - Persist with `kCGConfigurePermanently` so macOS's own memory improves.
3. Call it: (a) at launch before attach, (b) from the display-reconfiguration
   callback when the glasses appear. ⚠️ The existing reconfig handler acts on
   `.beginConfigurationFlag` events (audit finding H3) — for the guardian,
   react only on the post-change callback, and beware re-entrancy: the
   guardian's own changes fire the callback again. Guard with a flag.
4. Window placement (secondary symptom): after normalization, place the render
   window using the glasses' actual frame at that moment, not a cached one.

### Step 3 — Test with the user

Exit criterion (from the plan): **5 consecutive plug-in cycles, mixing SBS-on
and SBS-off starting states, zero manual fixes** — main stays main, nothing
mirrors anything, glasses end up extended, app renders on the glasses.
Also verify: no regression on the POC 4F one-time "Extended Display" dialog
behavior, and 4H capture still engages afterwards.

### Step 4 — Write results

Write `poc-swift-display/XrealPOC2/FIX1_NOTES.md`: Step 1 findings (UUID
stability data — this matters for the product later), what was implemented,
test results per cycle, and any surprises. If the guardian cannot fully fix a
case (e.g. macOS re-scrambles before the app launches), document it precisely —
the product-phase answer is a background helper (see plan § FIX-1 product note).
