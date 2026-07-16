# Beta 5.2a — Per-monitor distance (depth) control + gate 0 (land 4J-4)

Date: 2026-07-16. Base: `main` after the 4J-4 merge. Branch: `beta-5.2a-distance`.
Model: Opus. Composes UNDER the lean-parallax experiment (BETA52X, run next).

---

## Gate 0 — landed 4J-4 (done)

- Committed the uncommitted 4J-4 packaging tree on `poc-4j4-packaging`
  (`931819a` — Panorama rename, `$(SRCROOT)` portability, ad-hoc DMG recipe,
  AppIcon, notes). Excluded the per-user `xcuserdata/…/Breakpoints_v2.xcbkptlist`
  (Xcode noise).
- **User-approved** the merge to `main` (asked explicitly, per the git ground
  rule). Merged as `cee4138` with the framing: **Part A formal regression sweep
  DEFERRED to Beta 5.0/5.1**; field-validated by daily use on Studio + Air since
  2026-07-11 (informal validation). Recorded in `4J4_NOTES.md` → "Merge decision".
- Branched `beta-5.2a-distance` from `main`.
- Logged the new backlog bug in `4J4_NOTES.md` → "Backlog bugs" (reported
  2026-07-13 → Beta 5.1): **app unresponsive to glasses connect after ~1 day idle**
  (suspected sleep/wake — SCK stream / reconfig listener / timers not surviving
  wake). No `/tmp/XrealPOC2.log` was saved from the affected machine, so no tail is
  attached; grab it next recurrence.

---

## Design — per-monitor distance

**Depth IS `worldPosition.z`.** It was already per-monitor and persisted since
arrangement v1 (`MonitorConfig.z`, default `wallDepth = −2.0` m) and already captured
by layout slots (which serialize the whole `Arrangement`). So NO new per-monitor
field was added — that would be a second source of truth for the same value. The
feature is: promote the existing debug depth nudge to a real, discoverable control
with the "farther without shrinking" UX, a comfort range, toasts, and correct
composition. Everything (facePitch, curvature, recenter) already reads
`worldPosition`, so the composition falls out for free (see "Composition" below).

**Reference + range.** `referenceDepthMeters = 2.0` (= `|wallDepth|`) is the 1.0×
the UI/toasts express distance against. Range **0.5×…3×** = **1.0–6.0 m**. 1.0 m is
a soft comfort near-limit (fixed-focus optics strain closer than ~2 m — POC 2/3),
well clear of the `minQuadZ = −0.3` render backstop. Beyond the ends the value just
clamps (no separate warning toast yet — see Deferred).

**Apparent-size behaviour (the key UX).** Global flag
`Renderer.distanceKeepsApparentSize`, default **true**:
- **Keep apparent (default):** a distance change **dollies along the eye-ray** —
  `applyDepth` scales the monitor's world `x`, `y`, AND `scale` by
  `k = newDepth / oldDepth`, then sets `z = −newDepth`. Angular size *and* angular
  position are invariant; only depth / parallax / vergence / FoV-usage change. This
  is a stronger reading of the spec's "scale world size proportionally with depth" —
  it also holds angular POSITION, so an off-centre monitor doesn't slide toward
  centre as it recedes.
- **Pure depth (modifier):** `z` only; `x`/`y`/`scale` untouched → the monitor
  shrinks/grows (and an off-centre one slides toward centre). This is the raw
  behaviour the spec asked to also expose.
- The per-press **⇧ modifier flips** the global default (`keepApparent = default XOR
  pure`), so with the default = keep-apparent, ⇧ = pure/shrink.

**Persistence / schema.** `Arrangement.distanceKeepsApparentSize: Bool?` added →
**schema v5 → v6**, tolerant decode (a pre-v6 file → `nil` → treated as `true`).
This records the user's eventual wear-test verdict. Carried through every
`Arrangement` rebuild site (default / normalized / renderer-rebuild / macOS-origin
save / portrait toggle / resolution rebuild). Per-monitor distance persists as `z`
exactly as before, and slots capture it.

### Chosen control scheme (user-confirmed 2026-07-16)

| Surface | Binding | Notes |
|---------|---------|-------|
| Global hotkeys | **⌘⌥,** = closer, **⌘⌥.** = farther | ⇧ = pure depth (shrink). Free keys (comma 43 / period 47). |
| In-app keys (AR focused) | **,** = closer, **.** = farther | ⇧ = pure. **Flipped** from the old debug direction so `,` = closer everywhere. |
| Move Mode | **⇧+scroll** = distance; **⇧=** (+) farther / **⇧−** (−) closer | Plain scroll still resizes; plain =/− still resize. User chose BOTH scroll + keys. Move-Mode depth uses the global apparent-size mode (⇧ is consumed to mean "depth"). |
| Settings → Displays | per-monitor **Distance** stepper (0.5–3.0×, 0.1 step) + **Reset** | Plus a global **"Keep apparent size when changing distance"** toggle (Displays → Distance section). |

Step sizes: `depthStepMeters = 0.15` (one key press), `depthScrollGain = 0.05` m/tick
(Shift+scroll). Toast on every discrete change: **"Monitor N — X.X× distance"**;
continuous scroll is silent (the receding panel is its own feedback), matching the
existing silent Move-Mode move/resize.

### Apparent-size DEFAULT — wear-test VERDICT (2026-07-16)

**Default = PURE DEPTH (`distanceKeepsApparentSize = false`).** Keep-apparent
(constant angular size) reads **backwards** in the stereo HMD: the depth cue
changes while angular size stays fixed, so size-distance invariance (Emmert's law)
makes a monitor moved *closer* look *smaller* and *farther* look *bigger* — the
opposite of the real-world expectation. User verbatim: *"if a monitor is closer to
you, it's normal it becomes bigger… but what it does now is if it gets closer it
becomes smaller."* The depth effect itself (vergence/focus) was confirmed working.
So the spec's "keep apparent size = farther without shrinking" premise was wrong for
a true 3D display. **Pure depth is now the default** (closer = bigger, farther =
smaller); keep-apparent remains as the opt-in Settings toggle / ⇧ per-press modifier.
Flipped in `Renderer.distanceKeepsApparentSize` init + the `?? false` fallbacks +
`defaultArrangement`. Note: a v6 file that saved `true` restores keep-apparent; a
one-time Settings toggle-off re-saves `false`.

---

## Post-merge wear-test fixes (2026-07-16, on main)

Found while wearing the glasses after the merge:

1. **Default flipped to pure depth** — see the verdict above (keep-apparent read
   backwards in stereo).
2. **Occlusion / overlap ordering.** The renderer has NO depth buffer, so paint
   order = layering; with variable distance, a farther monitor drawn later wrongly
   covered a nearer one. Fix: draw back-to-front (sort by z ascending) so a CLOSER
   monitor covers a farther one; ties (equal depth) break by a `lastSelectedTick`
   stamp so the most-recently-selected monitor sits on top of overlapping peers
   (select the other → it comes to front). `VirtualMonitor.lastSelectedTick` +
   `Renderer.selectionTick`, bumped in `selectMonitor`; `drawOrder` sort in `draw`.
   User: "the overlap is fixed."
3. **Off-centre monitors slid sideways on distance change.** A monitor with x≠0 (to
   the side) drifted left/right as its depth changed. Root cause: geometry — for an
   off-centre monitor you can't hold BOTH its world x/y AND its view position fixed
   while depth changes. Fix: `applyDepth` now DOLLIES the whole position (world x/y
   AND z scale by the depth ratio) in BOTH modes, so the monitor keeps its DIRECTION
   in the view (stays where you see it, like the centred monitor 1) and only its
   distance changes; keep-apparent additionally scales size. Its stored Position X/Y
   therefore scales with distance by design. User: "it works awesome."

## Composition (verified by construction; wear-test pending)

- **Curve:** bulge = `curveGain·curvature·contentExtent`, and `contentExtent ∝
  worldSize ∝ scale`. Keep-apparent scales `scale` by `k`, so the curve's physical
  radius scales with depth → **angular curvature constant**. ✓
- **Face-pitch:** `atan2(y, √(x²+z²))`. Keep-apparent scales `x,y,z` all by `k` →
  `atan2(ky, k√(x²+z²)) = atan2(y, √…)` → **pitch invariant**. Pure depth grows the
  denominator → pitch flattens (physically correct for a farther panel). ✓
- **Billboard:** rotation-only, independent of depth. ✓
- **Wall recenter (⌘⌥R):** rigid world-space x/y shift of all monitors → preserves
  each monitor's own `z` and all relative positions. ✓
- **Gaze-centred recenter (select+R / per-monitor):** `t = z/gaze.z` uses the
  monitor's OWN `z` → lands at its own depth, now per-monitor. ✓
- **Mirror-source monitors:** regular `VirtualMonitor`s with position/scale → depth
  applies identically. ✓

---

## Build

`BuildProject` → **BUILD SUCCEEDED** (2026-07-16), no errors/warnings introduced.

## Files touched

- `Renderer.swift` — depth tunables + `distanceKeepsApparentSize`; `applyDepth`,
  `changeSelectedDepth`, `changeSelectedDepthContinuous`, `setMonitorDepth`,
  `resetMonitorDepth`, `setDistanceKeepsApparentSize`, `announceDepth`.
- `ArrangementStore.swift` — schema v6 + `distanceKeepsApparentSize` (tolerant).
- `AppCommands.swift` — replaced debug `nudgeDepth` with `changeDepth`,
  `changeDepthContinuous`, `setMonitorDepth`, `resetMonitorDepth`,
  `setDistanceKeepsApparentSize`; `keepApparent(pure:)` helper.
- `EventTapController.swift` — `HotkeyAction.changeDepth`, `MoveModeKey.depth`,
  `depthScrollHandler`, ⌘⌥,/. matcher, ⇧+scroll & ⇧=/− Move-Mode routing.
- `AppDelegate.swift` — hotkey/move-mode dispatch, `depthScrollHandler` wiring,
  `distanceKeepsApparentSize` through all `Arrangement` sites + renderer configure,
  `MonitorSettings.depthMeters` + `SettingsSnapshot.distanceKeepsApparentSize`.
- `GameViewController.swift` — flipped ,/. to closer/farther via `changeDepth`.
- `SettingsModel.swift` / `SettingsView.swift` — Distance stepper + Reset per
  monitor, global Keep-apparent toggle, hotkey doc row.

---

## Wear-test — exit criteria (run on the glasses; pending)

- [ ] Gate 0: 4J-4 merged (done), bug logged (done).
- [ ] Push farther/closer via all three surfaces (⌘⌥,/. · Move-Mode ⇧scroll + ⇧=/− ·
      Settings stepper); apparent-size behaviour matches the chosen default; readable
      at both range ends (0.5× / 3×).
- [ ] Depth persists across relaunch + glasses replug; a layout slot captures it.
- [ ] Composition: curved monitor at 2× depth renders sanely; recenter (wall +
      per-monitor) preserves depths; face-pitch correct off-centre + at depth.
- [ ] No regression: Move Mode, resize, roll, portrait, mirror-source monitors
      (depth applies to them too).
- [ ] User verdict verbatim (incl. the apparent-size DEFAULT decision).

## Deferred / nice-to-have

- Soft "nearest/farthest comfortable distance" warning toast at the range ends
  (currently silent clamp).
- Identify overlay could annotate each monitor's × distance (toasts cover the
  "show depth when it changes" requirement today).
- Whole-wall distance dolly (4J4 item #4's second half) — move the whole rigid
  group's depth at once; not in this beta's per-monitor scope.

## Merge

After the wear-test passes and the user approves, fold `beta-5.2a-distance` → `main`
(never autonomously). Then the user runs the lean-parallax experiment (BETA52X,
model FABLE) on top of per-monitor depth.
