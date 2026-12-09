# POC 4I-probe — Validate virtual-display + hiding research on this machine
# Prompt for Xcode Claude Code Extension

Paste into the Claude Code extension in Xcode (NOT the desktop app).
This is a PROBE session: tiny throwaway code, measurements, notes. No product
implementation, no changes to the existing app except where a probe requires
it (probe 7).

Project: `<repo-root>/`.

READ FIRST (mandatory, in order):
1. `poc-swift-display/XrealPOC2/POC4I_RESEARCH_NOTES.md` — the research this
   session validates. The full probe list (10 probes, each with expected
   outcome and suggested Swift-CLI method) is in its "what must be probed"
   section. That list is the spec for this session; this prompt only adds
   sequencing and rules.
2. `planning/xreal-mac-app-pocs.md` §"Current active work" — context.
3. `poc-swift-display/XrealPOC2/POC4H_NOTES.md` — why CGDisplayCapture alone
   failed the hiding requirement.

## Why this session exists

Two research conclusions need proof on THIS machine (M2 Max, macOS 26.3.x)
before we commit to an architecture:

- **A (virtual displays):** private `CGVirtualDisplay` API creates the big
  virtual monitors. Believed working on Tahoe (VERIFIED-IN-CODE elsewhere) —
  confirm here, find this machine's resolution ceiling, confirm SCK capture.
- **B (hiding the glasses):** the recommended path is glasses hardware-mirror
  a hidden virtual display, using PUBLIC APIs — which would also let us DROP
  CGDisplayCapture entirely. **Make-or-break: probe 7 (end-to-end latency).**
  Our world-locked AR currently renders via direct CAMetalLayer; the mirror
  path inserts WindowServer composition. If that adds perceptible head-motion
  latency, option (b) dies and we fall back to
  parked-but-visible + FIX-1 guardian.

## Standing rules

- Probe code is throwaway (a `poc4i-probes/` scratch dir or CLI target);
  notes survive, code may be deleted. Do not commit probe code without asking;
  DO write the notes file regardless of outcomes.
- Run probes in the research notes' numbered order EXCEPT: do 4 (capture-held
  1004 sequencing) before any probe that reconfigures displays while the main
  app might be running; quit the main app during CLI probes unless a probe
  says otherwise.
- Record raw numbers/log lines per probe, not just verdicts. Negative results
  are results.
- If probe 1 (create 5120×1440 HiDPI virtual display) fails outright, stop
  and report — everything downstream depends on it.
- When unsure, stop and ask the user.

## Probe 7 note (the wear-test, user participating)

For the latency probe, an acceptable minimal method: temporarily point the
existing app's world-locked quad capture at the virtual display and mirror
the glasses to it per the research notes' recipe, OR (if that's too invasive)
run the comparison the research notes suggest. User judgment is the
instrument: A/B the current direct path vs the mirror path doing quick head
turns. Grade: imperceptible / noticeable-but-acceptable / unacceptable.
Also capture AV6[timing] lines in both configurations if available.

## Wrap-up

Write `poc-swift-display/XrealPOC2/POC4I_PROBE_NOTES.md`:
- per-probe: result, raw evidence, VERIFIED / FAILED / PARTIAL
- the two architecture verdicts: (A) virtual displays viable on this machine
  at what max resolution/HiDPI; (B) mirror-hiding viable? latency grade?
  which enumerations actually collapse (System Settings, NSScreen,
  CGGetOnlineDisplayList, SCShareableContent, cursor travel)?
- an explicit recommendation: mirror path (drop CGDisplayCapture) vs
  parked-but-visible fallback — with the evidence line that decides it.
Then ask the user about committing the notes (and probe code only if asked
to keep it).

Exit criterion: every probe has a recorded result, and the notes end with a
defensible architecture recommendation for POC 4I implementation.
