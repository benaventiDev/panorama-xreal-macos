# POC 4J-2 — Multi-monitor (2–3 virtual monitors in space) + arrangement memory

Date: 2026-07-07. Base commit `ffee793` (4J-1 merged: cursor confinement +
global hotkeys). Branch: `poc-4j2-multimonitor`.

Status: **DONE — wear-test PASSED all criteria (user-confirmed 2026-07-07:
"they worked as expected they felt intuitive and great. So those 4 tests
passed"). Two bugs found & fixed during the wear-test (rounds 1–2 below).
Awaiting merge approval.**

## Headline

From one content monitor to N (default 3), each a floating quad on a virtual
wall, **with arrangement memory**: quit/relaunch (or unplug/replug) restores
every monitor's position and size exactly, zero manual rearranging. Direct
user ask: *"Id really like that the monitor arrangement has memory, cuz before
I had to rearrange the monitors every time."*

## Input scheme (user-confirmed before implementing)

Two decisions taken with the user up front:

1. **Selection + positioning — the spec's ⌘⌥ scheme.** All extend the single
   4J-1 event tap (one Accessibility grant, additive).

| Combo | Action |
|---|---|
| ⌘⌥1 / ⌘⌥2 / ⌘⌥3 | select monitor 1/2/3 (green highlight border) |
| ⌘⌥← ↑ → ↓ | nudge selected monitor along the wall (X/Y), 5 cm |
| ⌘⌥⇧ + arrow | coarse nudge, 25 cm |
| ⌘⌥= / ⌘⌥− | resize selected monitor (1.1× / 0.9×) |
| ⌘⌥R | recenter head tracking (whole wall) |
| ⌘⌥B | toggle billboard mode (global) |

   The plain unmodified keys (=/−/R/B/1/2/3/arrows/,/./[/]) still drive the
   same actions when the AR app itself is focused (GameViewController local
   monitor). Depth (,/.) still moves the selected monitor's Z — debug-only per
   the design feedback; production UX is X/Y on a fixed-depth wall.

2. **⌘⌥R stays GLOBAL head recalibration** (re-anchors the whole wall to the
   current head pose), NOT a per-monitor reposition. Chosen to preserve the
   drift-fix the user relies on and keep the world model simple. The plan's
   "Cmd+K+N per-monitor recenter" idea was consciously dropped in favor of
   this — repositioning is done with the nudge keys.

## What landed

### New file: `ArrangementStore.swift`

Codable persistence of the world-side layout.
- File: `~/Library/Application Support/<bundleID>/arrangement.json`
  (human-readable; pretty-printed, sorted keys).
- `load()` → nil on missing/corrupt (caller falls back to defaults; never a
  crash). `save()` is **debounced 0.4 s** (a burst of nudges = one write).
  `flush()` forces a synchronous write at teardown/quit so the last change
  can't be lost to a pending timer.

Config format (v1):
```json
{
  "version": 1,
  "monitorCount": 3,
  "billboardYawOnly": true,
  "monitors": [
    { "index": 1, "serial": 1, "widthPoints": 2560, "heightPoints": 1440,
      "x": 0.0, "y": 0.0, "z": -2.0, "scale": 1.0 },
    { "index": 2, "serial": 2, ... "x": 0.92, ... },
    { "index": 3, "serial": 3, ... "x": -0.92, ... }
  ]
}
```
`x/y/z` are WORLD metres (the AR placement); `serial`/`widthPoints`/
`heightPoints` capture the display identity + resolution. `monitorCount` is
authoritative on the next launch (dropping 3→2 is remembered).

**Two-sided memory.** The macOS side of the arrangement (which physical rects
the OS assigns the virtual displays, and that they aren't hijacked into
mirroring) is handled by the fixed per-display identities (probe 9) + the
FIX-1 guardian, exactly as in 4I. The JSON handles ONLY the world side. Both
must line up for a clean restore.

### `Renderer.swift` — single quad → N quads

- New `VirtualMonitor` (index, worldPosition, scale, aspect, capture). Renderer
  holds `monitors: [VirtualMonitor]` + `selectedIndex`. Head reference,
  billboard mode, IPD, prediction stay GLOBAL (one head, one wall).
- Quad geometry is now a **unit quad**; per-monitor world size is a
  non-uniform scale in the model matrix (`width = 0.45 m × aspect × userScale`,
  `height = 0.45 m × userScale`). Aspect derives from each display's resolution
  so text isn't distorted at any resolution (replaces 4I's hardcoded 32:9).
- **Selection highlight:** the selected monitor draws a vivid-green frame — a
  slightly larger (`+3 cm`) white quad tinted via a new fragment `tint`
  uniform, painted behind the content (no depth buffer, so paint order layers
  it). Persistent while selected (clearer during a nudge session than a brief
  flash).
- Per-monitor mutators act on the selected monitor: `nudgeSelected`,
  `adjustSelectedScale`, `selectMonitor`. `recenter`/`toggleBillboardMode`
  stay global. `onArrangementChanged` fires on every persistable change so
  AppDelegate saves (debounced). Draw loop = for each eye → for each monitor →
  (border if selected) + content.

### `Shaders.metal`

Fragment shader gains `constant float4 &tint [[buffer(0)]]` and returns
`tex.sample(...) * tint`. (1,1,1,1) for content; highlight color × 1×1 white
texture for the border. One pipeline paints both.

### `AppDelegate.swift`

- `contentDisplay` → `contentDisplays: [CGVirtualDisplay]` (index-ordered);
  `screenCapture` → `screenCaptures: [ScreenCapture]` (one per monitor).
- Each content monitor: `productID 0x0002`, **distinct serial (1/2/3)** →
  distinct vendor/product/serial identity → macOS keeps each monitor's
  arrangement side independently (probe 9). Compositor unchanged
  (product 0x0001).
- Attach flow: create the compositor, then **one content display per pass**
  (settle delay each) up to `targetMonitorCount`, then park all, mirror, build
  the render window, configure the renderer's quads, and start **one SCK stream
  per monitor**. Creation failure at monitor N **caps** the count and proceeds
  with what came up (records it).
- **Park:** content monitors parked side-by-side to the right of the real
  displays (each must stay cursor-reachable — the user drags windows onto
  them); compositor parked in the far corner beyond them, Y-offset for
  corner-diagonal non-adjacency (the 4J-1 structural mitigation, still on top
  of the event-tap confinement). One `.permanently` transaction; success
  requires every per-display rc (the 4I rc=1001-inside-rc=0 trap).
- **Config lifecycle:** load (or default) at launch → `targetMonitorCount`
  from saved count (capped at `maxMonitors`) → apply to renderer at attach →
  save debounced on every nudge/resize/billboard change → flush at
  teardown/quit.
- Teardown releases all N content displays + compositor inside the
  autoreleasepool (probe 10), stops all streams, flushes the arrangement first.

### `EventTapController.swift`

Added `selectMonitor(Int)` and `nudge(dx,dy,coarse)` to `HotkeyAction`. The
matcher now allows Shift **only** for arrows (coarse); every other ⌘⌥ key still
rejects Shift so ⌘⌥⇧<key> passes through to other apps. Control still rejected.

### `ScreenCapture.swift`

`start(contentDisplayID:captureScale:label:)` — `captureScale` parameterizes
the native-pixel multiplier (2 = HiDPI backing, the 4I default; **drop to 1**
if 3 streams overrun bandwidth — one-line change). `label` ("Monitor 1"…) tags
every log line so the 3 streams are distinguishable. Per-instance already; no
structural change.

## Defaults & the capture-cost tradeoff (the spec's flagged risk)

- **3 monitors, 2560×1440 HiDPI each, captured at native 2× (5120×2880).**
  16:9 QHD ("three normal monitors") rather than 4I's single 32:9 ultrawide —
  a natural multi-monitor desk on the wall. Default layout: monitor 1 centered,
  2 to the right, 3 to the left, ~0.92 m apart at 2 m depth (~66° total FoV).
- **Watch during the wear-test:** 3 simultaneous 5120×2880 SCK streams are the
  main unknown. Capture textures are zero-copy (IOSurface via
  CVMetalTextureCache), so the cost is WindowServer compositing + delivering 3
  HiDPI virtual displays at 60 Hz, not GPU sampling. If fps/cadence degrades:
  first dial `contentCaptureScale` 2 → 1 (halves each stream's pixels); if
  still too heavy, drop `defaultMonitorCount`/`maxMonitors` to 2. Both are
  one-liners; record which was needed.

## SCK routing re-check (FB17797423) — TO RECORD during wear-test

4 displays live (compositor + 3 content). Probes only cleared 2 virtuals on
26.5. Each stream logs a first-frame routing check
(`POC4I[capture][Monitor N] routing OK/MISMATCH`). Wear-test: put a
different-colored full-screen window on each monitor; confirm each glass quad
shows ITS display. If routing breaks at N, the count self-caps — record N.

## Wear-test — exit criteria & results (PASSED, user participating)

| # | Criterion | Result | Notes / user verbatim |
|---|---|---|---|
| 1 | 3 monitors in space, each showing its own captured content, world-locked | PASS | *"it worked and it looks beautiful to have the 3 monitors."* All 3 came up live (`mirror path LIVE` t≈12 s, all streams routed t≈22 s). |
| 2 | Select + move + resize each monitor via hotkeys with any app focused | PASS | *"⌘⌥1/2/3 as well as moving and resizing the monitors"* worked; config shows monitors 2 & 3 resized ~1.3× and repositioned. |
| 3 | **Memory test:** arrange → quit → relaunch → identical, zero fixes | PASS | *"they are in the same place I put them with the arrows, that is good."* `arrangement.json` written on every change, no failures. |
| 4 | SCK routing correct at full monitor count (4 virtuals live) | PASS | All 3 streams `routing OK — first frame 5120x2880 matches content display`; no MISMATCH. **FB17797423 did NOT reproduce at 4 virtuals (compositor + 3 content).** Confirmed by dragging a Chrome window across all 3 — each shows its own content. |
| 5 | Teardown/quit restores real displays, N virtuals released | PASS | Quit/relaunch cycle clean across the session; teardown releases 3 content + compositor in the autoreleasepool. |
| 6 | No regression: cursor confinement, world-lock, frame cadence | PASS | World-lock/quality *"beautiful"*; cadence under 3-stream load below. Confinement + hotkeys unchanged from 4J-1. |

Follow-up (not a criterion, user-requested): the macOS desktop layout now
mirrors the AR order (park by AR x) — dragging windows *"worked as expected
they felt intuitive and great."*

### Per-stream perf (3 × 2560×1440 HiDPI captured at native 5120×2880)

Callback cadence under the full 3-stream load (AV6 `timing` lines): **mean
~17.1 ms, p99 ~27 ms, occasional max ~48 ms** (≈ one dropped vsync slot).
Slightly jitterier than single-monitor 4I (mean 16.7 / p99 ~19), but
user-graded imperceptible (*"beautiful"*, world-lock held). Native 2× capture
of 3 streams is sustainable on the M2 Max. If the p99 ever bothers: dial
`contentCaptureScale` 2→1 (halves each stream's pixels). `presented` timing
remains blind on the virtual (known mirror-path limitation, AV-6).

Log: `/tmp/XrealPOC2.log`. New tags: `POC4J[config]` (arrangement load/save,
target count) alongside `POC4I[topology|mirror|capture]` and
`POC4J[tap|confine|hotkey]`. Per-stream capture lines carry `[Monitor N]`.

## Wear-test round 1 (2026-07-07) — attach wedged, one bug found & fixed

First run never reached the glasses: they came up as an SBS extended display
and the app appeared to do nothing. Log (`/tmp/XrealPOC2.log`) showed attach
stalled right after "content virtual #1 created" — no #2/#3, no park, no
mirror — while the MTKView kept drawing to the (hidden) storyboard window
(healthy AV6 cadence, `presented: no samples` as expected on a virtual).

Root cause: **26.5 hijacks the glasses into mirroring each virtual display as
it's created** (`id=3 … mirrors=58` after the compositor, then `mirrors=59`
after content #1 — the same systematic scramble the Samsung suffers). With the
glasses mirror-slaved to the 2560px content display, attach's Step 2 SBS gate
(`CGDisplayPixelsWide(glasses) != 3840`) read 2560, concluded SBS had dropped,
and returned every pass forever — attach never progressed past monitor #1.

Fix: **gate the Step 2 SBS check on `compositorDisplay == nil`.** The glasses'
width is only meaningful before we start creating virtuals; once creation has
begun, SBS is already engaged and the width can't be trusted (the glasses may
be transiently mirror-slaved to a content display). Attach now runs to
completion; Step 6 authoritatively points the glasses at the compositor at the
end (the transient content hijacks in between are harmless and overridden), and
the self-heal block re-asserts it if a later scramble moves it. The guardian
deliberately still does NOT dissolve glasses ← own-virtual mirrors (dissolving
them per-creation caused slow whack-a-mole convergence for no correctness gain
— Step 6 + self-heal own that relationship). Builds clean; re-test pending.

## Wear-test round 2 (2026-07-07) — world-side memory PASSED; desktop order polished

Rebuilt launch came up beautifully: 3 monitors in space, ⌘⌥1/2/3 selection +
move + resize all working, and the **world-side arrangement restored exactly**
across quit/relaunch (user: *"they are in the same place I put them with the
arrows, that is good"*) — the headline requirement. `arrangement.json` confirmed
written on every change, no save failures.

One follow-up: the **macOS-side** desktop layout (System Settings → Displays)
was stable run-to-run but didn't match the AR layout — the content monitors
were parked in creation order (1-2-3 left→right) regardless of where the user
placed them in AR, so dragging a window "to the right monitor" was unintuitive.
Fix: park now orders the content monitors left→right by their **AR world x**
(from the loaded arrangement), so the desktop strip mirrors the glasses view.
The order reflects the layout at launch time (a mid-session AR move re-syncs on
the next launch — re-parking live would flicker; deliberately not done).

## What 4J-3 / 4J-4 inherit

- First-run wizard should explain the multi-monitor layout + the ⌘⌥ control
  scheme (selection numbers, nudge arrows, coarse Shift). The 4I "what are
  these extra monitors in System Settings" confusion now multiplies by N.
- Cursor confinement still guards only the compositor rect; the N content
  monitors are intentionally reachable (drag targets). If accidental window
  drops onto a content monitor's *unused* area become an issue, revisit.
- Config UI (add/remove monitor, pick resolution) is still hotkey/JSON-only —
  no GUI. Resolution is fixed per build (2560×1440); the JSON carries per-
  monitor resolution fields already, so variable sizes are a small follow-up.
- Telemetry gap unchanged (no glass-side presentation timing under mirror;
  AV-6 reports CPU cadence only).
- The capture-scale/monitor-count knobs are the perf escape hatch; if the
  wear-test forced a change, that's the number to revisit when the pacing fix
  (CVDisplayLink on the glasses) lands.
