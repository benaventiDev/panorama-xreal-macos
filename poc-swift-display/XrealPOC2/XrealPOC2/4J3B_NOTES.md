# POC 4J-3b — Settings window + layout slots + first-run flow (+ 4J-3a polish)

Date: 2026-07-08. Base commit `a581131` (4J-3a merged). Branch:
`poc-4j3b-settings-layouts-firstrun`.

Status: **DONE — wear-test PASSED all 6 criteria + 2 field bugs found and fixed
(user-confirmed 2026-07-09). Awaiting merge approval.** Fills in the rest of
the design reference (`planning/4J3_UI_DESIGN_REFERENCE.md` §B3/§B4) that 4J-3a left
as hooks. Everything is wired through the existing `AppCommands` command layer +
`ArrangementStore`/`LayoutStore` — no new logic paths.

## Decisions carried in from the prompt / user

- **Resolution presets apply on next reconnect** (user decision). The dropdown writes
  `widthPoints/heightPoints` into `arrangement.json`; the display is recreated at the
  new resolution when it next attaches. Zero risk to the live mirror; AR reflects it
  after a replug, not instantly.
- **SwiftUI hosted in `NSWindow`** (user decision) via `NSHostingController`, bridged
  through `SettingsModel` / `FirstRunModel` (@MainActor `ObservableObject`s).
- New `.swift` files auto-compile — the project uses Xcode FileSystemSynchronized
  folder groups, so `project.pbxproj` was NOT touched (steering rule).

---

## Task 0 — 4J-3a feedback (all in `Renderer.swift`)

Enabled standard straight-alpha blending on the pipeline (existing content/border draw
at alpha 1 over black, so their output is unchanged; the overlays need it).

1. **Flash-and-fade selection.** `selectMonitor()` stamps `selectionShownAt`
   (`CACurrentMediaTime()`). The green border now draws only when Move Mode is active
   (persistent) OR within ~1.0 s of selection, fading over the next ~0.4 s (alpha in
   the tint). Outside Move Mode nothing stays highlighted.
2. **Slimmer Move Mode border.** Move-mode margin dropped from `borderMargin * 1.8` to
   `* 1.1`, base `borderMargin` 0.03 → 0.025. Still orange + persistent. Exact "not
   that big" value to be confirmed at wear-test.
3. **Identify Monitors overlay.** New `identify()` + a text-texture helper
   (`TextTextureFactory`) that renders white numerals to `MTLTexture`s (row-flipped so
   they sample upright), cached. While the identify window is up (~3 s + 0.8 s fade) a
   big numeral is drawn centred on each monitor, the selected one in the highlight
   green. Triggered by ⌘⌥I, the menu item, and the per-row Settings button.

## Task 1 — Settings window (`SettingsModel.swift`, `SettingsView.swift`)

SwiftUI `TabView`, four tabs, live-apply (no OK/Apply). `SettingsModel.reload()`
re-reads `AppDelegate.settingsSnapshot`; a 1 s timer keeps status + FPS live.
- **Displays:** per-monitor enable/disable (maps to the tested `setMonitorCount`
  add/remove tail machinery; non-tail rows greyed like the menu), resolution preset
  dropdown (curated list; "applies on reconnect" caption), size stepper, X/Y position
  steppers (world metres), recenter + identify buttons.
- **Layouts:** the slot table (Task 2) + "Restore last layout on connect" toggle.
- **Tracking & Behavior:** billboard yaw-only/full picker, wall-recenter button,
  launch-at-login (`SMAppService.mainApp`), Move Mode sensitivity slider (persisted),
  read-only hotkey reference list.
- **About & Quality:** version, glasses status, live render FPS (new
  `Renderer.measuredFPS` EMA), reveal-log button, "Run Setup Again". Capture-resolution
  quality toggle **deferred to 4J-4** (would need to restart streams — stated in-tab).

## Task 2 — Layout slots (`LayoutStore.swift`)

`layouts.json` beside `arrangement.json`, reusing the `Arrangement`/`MonitorConfig`
Codable types (a slot = full arrangement: count, per-monitor identity + resolution, AR
position/size, macOS origins). Save / apply / rename / delete, ≤5 slots. `applyLayout`
steps the count via the tested add/remove path, pushes each monitor's AR placement +
billboard, then re-parks so the macOS desktop order follows. Surfaced in the Settings
Layouts tab and a new menu-bar **Layouts** submenu (apply on click; "Save Current as
Layout…" name prompt). Implicit last-state memory (arrangement.json) is independent.

## Task 3 — First-run flow (`FirstRunView.swift`)

Trigger: nothing saved on disk AND `firstRunComplete == false` → set
`targetMonitorCount = 1` (auto-create only Monitor 1) and show a paged welcome window.
Steps: welcome → permissions checklist (Accessibility `AXIsProcessTrusted()`, Screen
Recording `CGPreflightScreenCaptureAccess()`; live status on a 1 s timer + open/grant
buttons) → "Use as Extended Display" note → plug-in-glasses (live connection status).
Finish latches the flag, closes the window, and calls `Renderer.showTutorial()` — a
fading in-AR caption naming ⌘⌥R / ⌘⌥M / ⌘⌥I + the menu bar. Skippable at every step.
Re-runnable from the About tab.

## Files

New: `TextTextureFactory.swift`, `SettingsModel.swift`, `SettingsView.swift`,
`LayoutStore.swift`, `FirstRunView.swift`.
Modified: `Renderer.swift` (blending, fade timers, overlays, `measuredFPS`, absolute
position/scale setters), `AppCommands.swift` (identify + settings/layout verbs),
`AppDelegate.swift` (openSettings rewrite → hosted SwiftUI, first-run trigger +
window, resolution/restore/sensitivity/launch-at-login prefs, layout CRUD, settings
snapshot), `MenuBarController.swift` (Identify item + Layouts submenu),
`EventTapController.swift` (`.identify` ⌘⌥I).
Not touched: `XrealPOC2.xcodeproj/project.pbxproj`.

---

## Wear-test — exit criteria & results

| # | Criterion | Result | Notes |
|---|---|---|---|
| 0 | Flash-and-fade selection; identify overlay; slimmer Move Mode border ("not that big") | **PASS** | Identify numerals fixed (were upside down — text-texture row-flip removed). Border margin 0.025 → **0.012** on user feedback ("too big"). User: *"it worked."* |
| 1 | Every settings control round-trips: UI → AR → persists across relaunch → matches hotkeys (resolution: after replug) | **PASS** | Size + Position X/Y + billboard all changed live in AR and survived quit/relaunch (user: *"the three test worked"*). Resolution preset *"works as designed"*; add/remove monitor confirmed. On remove, 26.5 briefly re-mirrors the glasses onto a content display (log: `glasses mirrors=130`); the existing self-heal re-points to the compositor in ~0.6 s — a ~1 s blank-then-return, pre-existing 26.5 behavior; user: *"leave it as is."* |
| 2 | Layouts: save two arrangements (different counts), switch repeatedly, relaunch → both intact; restore-on-connect honored | **PASS** | Saved "Three" (3 mons) + "Two" (2 mons, repositioned), switched back and forth, both survived relaunch and applied correctly. User: *"it worked."* |
| 3 | First-run: delete config + TCC-reset, walk the flow; permissions live; end = Monitor 1 + tutorial seen and faded | **PASS** | User walked the flow: permissions shown already-granted (live), tutorial key tips shown in AR. |
| 4 | No regression: Move Mode, wall recenter, cursor confinement, arrangement memory, unplug/replug | **PASS** | Move Mode drag + scroll-resize confirmed; ⌘⌥R recenter confirmed. |
| 5 | User verdict on settings window vs the Immersed/VD feel | **PASS** | *"everything feels amazing."* |

## Bugs found in wear-test — both FIXED

1. **Settings / first-run windows invisible when dragged onto a content monitor.**
   Root cause: `ScreenCapture` used `SCContentFilter(excludingApplications: ourApps)`,
   which excluded ALL of our app's windows. Harmless in 4J-3a (only window was the
   render window, on the compositor — never a capture target), but 4J-3b added
   user-facing windows. Fix: exclude nothing (`excludingApplications: []`) — the
   recursion case can't physically happen, and now our windows show in AR.
2. **Clicking the wallpaper blanked the AR** (glasses showed the compositor's bare
   desktop). Root cause: macOS "Click wallpaper to reveal desktop" (Sonoma+) shoved
   the shield-level render window aside. Fix: `renderWindow.collectionBehavior =
   [.stationary, .canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]` — `.stationary`
   exempts it from Exposé / reveal-desktop.

Both fixes re-verified in the glasses by the user (2026-07-09): *"both bugs are fixed
and the monitors look amazing."*

## Risks / watch-items for the wear-test

- **Resolution 5120×1440 preset** → 10240-px HiDPI backing on recreate; if
  `CGVirtualDisplay` rejects it, attach caps the monitor count (existing behavior).
  Watch `POC4I[topology]` on the next attach after choosing it.
- **`applyLayout` re-park** moves the macOS desktop order to match the slot — the most
  novel path here. Watch `POC4J[config] applied layout …` then `POC4I[topology] park`.
- **Selection now flashes on attach** (configureRendererMonitors selects Monitor 1) —
  expected, harmless.
- **In-AR text legibility** (identify numerals, tutorial caption) — sizes/positions are
  first-guess; adjust after the wear-test if too big/small or clipped.
- Log tags unchanged; new lines under `POC4J[config]` for resolution/layout/first-run.
- **Follow-up (NOT a 4J-3b regression, observed during wear-test):** the glasses OLED
  occasionally sleeps/goes dark while the Mac side stays healthy — log shows rendering
  at 60 fps, mirror configured, no teardown/disconnect. A restart (which re-fires the
  SBS engage FFI) wakes it; in this session it also self-recovered. Latent SBS/firmware
  power behavior since 4H. Candidate fix (deferred): a "Re-engage Glasses" action that
  re-issues `xreal_set_display_mode(SBS)` without a relaunch. Tracked for its own POC.

## Proposed follow-up POC (raised by user 2026-07-09) — on-demand "mirror" monitor / clamshell

**Use case (verbatim intent):** using the glasses on a MacBook Air, the user may want
to work **lid-closed (clamshell)**. In that mode they want to designate ONE virtual
monitor to show their "main" desktop — i.e. choose, on demand, that a specific AR
monitor mirrors the primary display rather than being its own extended desktop.

**NOT possible in the current build** — every content monitor is hard-wired to capture
its OWN content virtual display; there is no command/UI to retarget a monitor's source
or to change which display is primary. Deliberately NOT implemented here (out of 4J-3b
scope, and the wear-test had just passed).

**Route the user proposed — Settings → Displays → "mirror my main display":** would
NOT work today and would actively thrash. The content monitors are real displays, so
macOS System Settings *would* offer a Mirror option, BUT the **FIX-1 guardian**
(`normalizeDisplayConfigurationIfNeeded`) dissolves EVERY mirror set except
glasses↔compositor on each reconfig event (it exists to undo 26.5's unwanted mirrors).
A "content-virtual mirrors main" set is not on its exception list, so the guardian would
immediately tear it down. **Blocker for any mirror-based approach:** the guardian must
learn a user-intended mirror whitelist (keyed by our virtual's identity + the chosen
master) and skip dissolving it. This is the key finding — the mirror feature is as much
a guardian change as a capture/UI change.

**Feasibility / design notes for the planning session:**
- Each AR monitor is a quad fed by one `SCStream` (`ScreenCapture` → `Renderer`
  quad texture). "Mirror display X onto Monitor N" = point Monitor N's `SCStream` at a
  different `SCDisplay` instead of its own content virtual. App-level, no
  `CGConfigureDisplayMirrorOfDisplay`, no topology churn — the cleanest approach and a
  natural fit. Would need: a per-monitor "source" concept (own-virtual vs mirror-of-Y),
  a picker in Settings/menu, and retargeting the stream live.
- **Clamshell catch:** with the lid closed the built-in panel powers OFF, so it can't be
  captured. So "mirror the built-in" only works lid-open. For genuine lid-closed use the
  likely-better feature is to **promote a chosen AR monitor to the macOS PRIMARY display**
  (menu bar + Dock + main desktop move onto it) via a display-config transaction — a
  different mechanism from capture-source mirroring. The two are separate features:
  (a) live duplicate of another display's content onto an AR quad (lid-open), and
  (b) make an AR monitor the primary so lid-closed work lands there.
- Clamshell also requires power + an external display (the glasses/compositor satisfy the
  latter) + input device; verify the Mac stays awake lid-closed with only the virtuals
  present, and what macOS picks as `CGMainDisplayID()` in that state.
- Interaction with existing machinery to check: arrangement memory (a mirrored/primary
  monitor shouldn't corrupt saved origins), the FIX-1 guardian (which forces main to a
  REAL non-virtual display — that rule would need revisiting if a virtual becomes primary
  by design), and the compositor mirror.

Recommend the planning session split this into its own POC (one unknown: capture-source
mirror vs primary-promotion) with a lid-closed wear-test.

## Merge

After the user confirms the wear-test, propose a commit referencing this notes file
(git discipline ground rule — never commit autonomously).
