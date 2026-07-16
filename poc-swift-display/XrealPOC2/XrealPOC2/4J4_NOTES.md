# POC 4J-4 — Packaging: pre-flight sweep + dylib/portability fix + ad-hoc DMG

Date: 2026-07-11. Base commit `efa2a09` (main tip). Branch: `poc-4j4-packaging`.
Model: Opus. Target machine: user's **MacBook Air** (daily driver; this Mac Studio
is the dev box). No paid Apple Developer account → **ad-hoc signing, personal use**,
right-click→Open once.

App renamed **XrealPOC2 → Panorama** this session (product name, bundle id
`com.benaventi.Panorama`, version 1.0.0). Target name in the Xcode project stays
`XrealPOC2` (internal only); the built product is `Panorama.app`.

Status: **Parts B + C (build engineering) COMPLETE. Part A (physical wear-test) is
the user's to run — the ledger below is the ship-gate.** Never commit / merge until
the user confirms Part A + gives approval (git discipline ground rule).

---

## Part A — Pre-flight regression sweep (the rolled-forward debt ledger)

This is a **physical wear-test** — it requires the glasses on the head, real
displays to unplug/replug, and the user's eyes. It cannot be run from the coding
session. Run ONE systematic pass, record pass/fail per row, and watch
`/tmp/XrealPOC2.log` for the noted strings. **Any FAIL that isn't trivially fixable
→ stop and decide whether it blocks shipping.**

Setup each run: launch Panorama (menu-bar eyeglasses icon appears), glasses in SBS
(`+` button), `tail -f /tmp/XrealPOC2.log` in a Terminal on a real display.

| # | Item (and the historical debt it closes) | Steps | Watch / expected | Result |
|---|------------------------------------------|-------|------------------|--------|
| A1 | **Mirror source persists across relaunch; explicit mirror→own** (4J-3c c2 sub-checks) | Set Monitor 2 → Source = a real display (menu-bar Monitor 2 submenu or Settings→Displays). Quit + relaunch. Then set it back to Own. | On relaunch Monitor 2 comes up mirroring the real display (arrangement.json restores source). Back-to-own recreates the virtual, extended returns. `POC4J[config]` lines; no `guardian: un-mirror` fighting our own source. | _pending_ |
| A2 | **Unplug a mirrored source → auto-revert + toast; replug → re-selectable** (4J-3c c3) | Monitor 2 mirrors the LG. Unplug the LG. Then replug. | AR toast "…reverted to own"; Monitor 2 recreates its own virtual. `POC4J[config] monitor #2 mirror→own auto-revert`. After replug the LG is selectable again in the Source list. | _pending_ |
| A3 | **Fine roll: persists across relaunch; composes with billboard, recenter, curve, portrait (no wall skew)** (4J-3d c1) | Roll Monitor 2 a few° (⌘⌥[ / ⌘⌥]). Toggle billboard (B). ⌘⌥R recenter. Add curve. Rotate a monitor to portrait. Quit + relaunch. | `Monitor N roll: …°`. Roll survives relaunch (v4 arrangement). Wall recenter must NOT skew the roll (gravity-level wall — 4J-3g). Portrait + roll coexist. | _pending_ |
| A4a | **Layout slots** (save/apply/switch incl. portrait + curved + mirror combos) | Build a layout with a portrait monitor + a curved monitor + a mirror monitor. Save to slot 1. Switch to a plain slot. Switch back to slot 1. | Orientation + curve re-applied (`reconcileOrientationsToArrangement`). Known limit: applying a slot does NOT re-apply per-monitor *source* to already-present monitors (only count + placement) — arrangement.json restore on relaunch DOES restore source. | _pending_ |
| A4b | **Arrangement memory both sides** | Rearrange monitors in AR (Move Mode) and in macOS System Settings. Quit + relaunch. | AR positions restored (arrangement.json); macOS desktop layout restored per identity (4J-2b). | _pending_ |
| A4c | **Move Mode + identify overlay + wall/monitor recenter** | Enter Move Mode (drag + arrows). Trigger Identify Monitors. ⌘⌥R (wall) and select-a-monitor + R (per-monitor). | Move Mode border; identify overlay numbers; recenter toast + progress border (4J-3g); selected monitor lands dead-ahead, gravity-level. | _pending_ |
| A4d | **Glasses unplug/replug** | Unplug the glasses mid-session; wait; replug. | No crash (AV-1 immortal FFI thread); tracking resumes; displays restore. | _pending_ |
| A4e | **Simulated clamshell** (unplug BOTH real displays) and back (4J-3c A) | Unplug both externals. Then replug. | Desktop + menu bar land on Monitor 1; cursor reachable; Mission Control works; no 1 Hz livelock. `POC4I[pace] ZERO REAL DISPLAYS`; capture heartbeats `[capture:*]` continue. Replug → 2-monitor layout restored. **NB: real lid-close is validated ONLY on the Air (Part D).** | _pending_ |
| A4f | **Live resolution change** (4J-3f mode A) | Settings→Displays change Monitor 1 across presets incl. 5120×1440, several times. Ensure Apply Mode = Full rebuild (menu-bar selector — the Settings picker is unreliable, 4J-3f watch-item). | ~12–15 s rebuild; correct resolution; no wrong-panel/Monitor-3 ghost. `POST-RECREATE(+…s)` MIRROR-OK / WIN-OK. | _pending_ |
| A4g | **Quit → displays exactly pre-launch** | Note the pre-launch display arrangement. Run the app. Quit. | On quit, real displays return to exactly the pre-launch config; glasses back to normal; virtuals gone; IOPMAssertion released. | _pending_ |
| A5 | **User verdict** | — | Verbatim go/no-go on shipping to the Air. | _pending_ |

---

## Part B — Dylib embedding + portability (audit M3)

### Diagnosis (on the built product, BEFORE any change) — M3 headline REFUTED

The M3 fear was "cargo doesn't set `LC_ID_DYLIB` to `@rpath`, so the app loads the
dylib from the build tree and `cargo clean` breaks a shipped app." The built product
proves this is **already handled**:

| Check | Command | Result | Verdict |
|-------|---------|--------|---------|
| Rust dylib install name | `otool -D …/target/release/libxreal_imu.dylib` | `@rpath/libxreal_imu.dylib` | ✅ correct |
| How it's set (durable?) | `poc-rust-drivers/build.rs` | `cargo:rustc-cdylib-link-arg=-install_name @rpath/libxreal_imu.dylib` | ✅ baked into cargo build → **survives `cargo clean`** |
| App binary linkage | `otool -L Panorama.app/Contents/MacOS/<bin>` (Debug: `.debug.dylib`) | `@rpath/libxreal_imu.dylib` | ✅ resolves via rpath |
| Runpath | pbxproj `LD_RUNPATH_SEARCH_PATHS` | `@executable_path/../Frameworks` | ✅ |
| Embedded copy | `Contents/Frameworks/libxreal_imu.dylib`, `otool -D` | `@rpath/libxreal_imu.dylib` | ✅ self-contained |

**Conclusion:** a built `.app` is self-contained and does NOT reference
`poc-rust-drivers/target` at runtime. M3's install-name concern was resolved back in
POC 3A-Rust (`build.rs`). No `install_name_tool` step needed.

### Fix that WAS applied — project-tree portability (M3 item 3)

The pbxproj hard-coded `~/...` in four places; these break a checkout
on any other dev machine (they do NOT affect the shipped `.app`, which never
rebuilds). All made `$(SRCROOT)`-relative (`SRCROOT` = the Xcode project dir =
`poc-swift-display/XrealPOC2`; the Rust project is two levels up at
`../../poc-rust-drivers`):

| Setting | Before | After |
|---------|--------|-------|
| dylib `PBXFileReference` (pbxproj:49) | abs path, `sourceTree = "<absolute>"` | `path = "../../poc-rust-drivers/target/release/libxreal_imu.dylib"`, `sourceTree = SOURCE_ROOT` |
| Run Script "Build Rust dylib" (pbxproj:272) | `cd ~/.../poc-rust-drivers` | `cd ${SRCROOT}/../../poc-rust-drivers` |
| `HEADER_SEARCH_PATHS` (Debug+Release) | abs `/…/include` | `$(SRCROOT)/../../poc-rust-drivers/include` |
| `LIBRARY_SEARCH_PATHS` (Debug+Release) | abs `/…/target/release` | `$(SRCROOT)/../../poc-rust-drivers/target/release` |

`grep ~ project.pbxproj` → none. `plutil -lint project.pbxproj` → OK.

### Proof — moved build tree (M3 item 4)

Ran against the signed Release `Panorama.app`. Renamed
`poc-rust-drivers/target` → `target.moved`, then inspected the bundle with the
build tree gone, then restored:

```
binary runpath (LC_RPATH):        @executable_path/../Frameworks
build tree present after move:    NO (target gone)
embedded dylib still present:     Contents/Frameworks/libxreal_imu.dylib  (895472 bytes)
embedded dylib id:                @rpath/libxreal_imu.dylib
build tree restored after:        yes
```

Resolution chain, fully independent of the build tree: the binary imports
`@rpath/libxreal_imu.dylib`; `@rpath` = `@executable_path/../Frameworks`; the file
exists at `Contents/Frameworks/libxreal_imu.dylib`. **A shipped `.app` never touches
`poc-rust-drivers/target`.** This is the conclusive load-path proof.

> The one remaining belt-and-suspenders check — launch the built app with `target`
> moved and confirm **IMU live** — needs the glasses connected (IMU only streams with
> hardware present) and a clean machine (a second app instance would fight the running
> one's guardian). It is therefore folded into the user's hands-on session as ledger
> item A4d's companion: with the glasses on and `poc-rust-drivers/target` renamed,
> launch `/Applications/Panorama.app` → tracking should be live. Restore `target` after.
> NB during this session the pre-rename **Debug `XrealPOC2.app` was running** (pid
> 74047) and no glasses were attached, so the live launch was not safe to do here.

---

## Part C — App identity + DMG

- **Name:** Panorama · **Bundle id:** `com.benaventi.Panorama` · **Version:** 1.0.0
  (`MARKETING_VERSION`) · **Min macOS:** 26.0 (`MACOSX_DEPLOYMENT_TARGET`) ·
  **LSUIElement:** yes (runtime `NSApp.setActivationPolicy(.accessory)`,
  AppDelegate.swift) · **Icon:** generated glasses-glyph placeholder (all 10 mac
  slots in `Assets.xcassets/AppIcon.appiconset`).
- User-visible name strings updated to "Panorama": Settings window title,
  first-run welcome, IOPMAssertion name.

### Build + signing artifacts (done this session)

- **Build:** `xcodebuild -project XrealPOC2.xcodeproj -scheme XrealPOC2 -configuration
  Release -derivedDataPath /tmp/PanoramaRelease CODE_SIGNING_ALLOWED=NO clean build`
  → `** BUILD SUCCEEDED **`. Product: `Panorama.app` (module name Panorama).
- **Verified identity in the built Info.plist:** `CFBundleName=Panorama`,
  `CFBundleIdentifier=com.benaventi.Panorama`, `CFBundleShortVersionString=1.0.0`,
  `LSMinimumSystemVersion=26.0`, `CFBundleIconName=AppIcon`. Icon compiled
  (`AppIcon.icns` + `Assets.car`).
- **Release binary → dylib:** `otool -L` → `@rpath/libxreal_imu.dylib` (non-stub,
  unlike Debug's `.debug.dylib`).
- **Ad-hoc signing (per-component, no hardened runtime so the ad-hoc dylib loads
  without library-validation friction):**
  ```
  codesign --force -s - Panorama.app/Contents/Frameworks/libxreal_imu.dylib
  codesign --force -s - Panorama.app
  ```
  `codesign -v --deep --strict` → *valid on disk; satisfies its Designated
  Requirement*. `codesign -dvv` → `Signature=adhoc`, `TeamIdentifier=not set`.
- **`spctl -a -vv` → rejected** — EXPECTED and correct for an ad-hoc, unnotarized
  build. This is exactly why first launch needs **right-click → Open** (Part D step 3).

### DMG (done this session)

- Recipe (versioned here; artifact is gitignored under `dist/`):
  ```
  APP=/tmp/PanoramaRelease/Build/Products/Release/Panorama.app
  STAGE=$(mktemp -d)
  ditto "$APP" "$STAGE/Panorama.app"          # ditto preserves the signature
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "Panorama 1.0.0" -srcfolder "$STAGE" -ov -format UDZO \
      dist/Panorama-1.0.0.dmg
  ```
- **Artifact:** `dist/Panorama-1.0.0.dmg` (1.8 MB). Verified by mounting: contains
  `Panorama.app` (`codesign -v --deep --strict` → OK inside the DMG) + `Applications`
  symlink → `/Applications`.

### Fresh-machine first-run simulation (user step — needs glasses + interactive grants)

Could not be completed headlessly: it launches the app and walks the permission
wizard + glasses + Monitor 1 + tutorial (this is also the real exercise of 4J-3b's
first-run). Recipe for the user to run ON THIS MAC (or a fresh macOS user account):

```
# 0. Quit the old running instance first (it's the pre-rename Debug XrealPOC2).
osascript -e 'quit app "XrealPOC2"'   # or kill pid; avoid two guardians
# 1. Reset any prior TCC grants for the new bundle id (clean first-run):
tccutil reset All com.benaventi.Panorama
# 2. Install from the DMG:
open dist/Panorama-1.0.0.dmg          # drag Panorama.app onto Applications
# 3. First launch: right-click /Applications/Panorama.app -> Open -> Open.
# 4. Walk the wizard: Screen Recording grant -> Accessibility grant -> connect
#    glasses -> Monitor 1 auto-creates -> tutorial. Confirm AR goes live.
```
_Result:_ _pending user run (folds into the Part A session)._

---

## Part D — MacBook Air handoff checklist (user executes; not run here)

> **STOP-gate:** the private virtual-display API is verified on **macOS 26.5 only**.
> Before anything, check the Air's version: `sw_vers -productVersion`. If it is not
> **26.x**, STOP and report back to the planning session — do not install.

1. **Copy the DMG** to the Air (`dist/Panorama-1.0.0.dmg`). Open it (double-click).
2. **Install:** drag `Panorama.app` onto the `Applications` symlink in the DMG window.
3. **First launch (ad-hoc / unnotarized) — macOS 26 flow:** double-clicking (and
   even right-click→Open) is blocked with *"Panorama could not be opened / could not
   verify Panorama is free of malware."* This is normal for ad-hoc signing. On
   **macOS 26 the right-click→Open bypass was removed** — instead:
   (a) dismiss the dialog; (b) System Settings → **Privacy & Security** → scroll to
   **Security** → *"Panorama was blocked…"* → click **Open Anyway** → authenticate;
   (c) if it prompts again, click **Open**. macOS remembers it; later launches are
   normal. Terminal equivalent if the button is absent:
   `xattr -dr com.apple.quarantine /Applications/Panorama.app && open /Applications/Panorama.app`
4. **Grant permissions** (first-run wizard walks these):
   - **Screen Recording** (System Settings → Privacy & Security → Screen Recording)
     — required for ScreenCaptureKit capture. Toggle Panorama on; it may ask to quit
     & reopen.
   - **Accessibility** (Privacy & Security → Accessibility) — required for the global
     hotkeys + cursor confinement (single `CGEventTap`). Toggle Panorama on.
5. **One-time "Extended Display" setting:** connect the glasses; when macOS asks
   "How do you want to use Air 2 Pro?" choose **Use as: Extended Display**, and set
   it as the per-display default (System Settings → Displays). After this, connects
   skip the dialog and auto-setup runs to AR-live in ~2 s (POC 4F finding).
6. **First clamshell test (ON POWER — mains, not battery):** with Panorama running
   and glasses on, close the lid. Expect the desktop + menu bar to land on Xreal
   Monitor 1, cursor reachable, no livelock. Reopen the lid → 2-monitor layout
   restored. (This is the real-hardware validation the Studio could only simulate by
   unplugging both externals — 4J-3c A4e.)
7. **If anything misbehaves:** capture `/tmp/XrealPOC2.log` (the app logs there) and
   send it to the planning session. Note the exact step + what the glasses showed.
   Useful markers: `POC4I[pace] ZERO REAL DISPLAYS`, `guardian:`, `[capture:*]`,
   `POST-RECREATE`.

Display-config note (carry from AV-6 / dev-machine memory): the LG main must stay at
60 Hz on the Studio; on the Air the built-in panel is the reference — the MTKView
pacing item (PACE-1) is deferred to 4J-5, watch for judder if the Air's panel isn't
60 Hz.

---

## Field feedback — Air first-run (2026-07-11): 4J-5 first-run-UX TODOs

**Milestone:** Panorama installed from the DMG and ran end-to-end on a *fresh*
MacBook Air (macOS 26.x) — ad-hoc unblock (Privacy & Security → Open Anyway),
glasses in Extended Display, AR live. User: "Perfect it worked." First-run UX
feedback captured below for **4J-5**.

1. **Full uninstall / factory-reset.** Need a way to completely wipe the app +
   permissions + saved state to redo the install from scratch.
   - Dev recipe (works today):
     ```
     osascript -e 'quit app "Panorama"'
     rm -rf /Applications/Panorama.app
     tccutil reset All com.benaventi.Panorama                 # Screen Recording + Accessibility grants
     defaults delete com.benaventi.Panorama 2>/dev/null       # UserDefaults incl. first-run-seen flag
     rm -rf ~/Library/Application\ Support/com.benaventi.Panorama   # arrangement.json + layouts.json
     ```
   - Product TODO: a menu-bar **"Reset Panorama…"** action that clears
     UserDefaults + the Application Support dir and re-triggers the first-run wizard.
     (An app can't revoke its own TCC grants — the reset UI should link the user to
     Privacy & Security for that, or note that `tccutil` is the manual step.)

2. **First-run ordering + wrong-mode repair.**
   - The "**Use as: Extended Display**" guidance appeared **too late**. It must be one
     of the *first* wizard steps (before/at glasses-connect), not after other steps —
     it's the gating macOS setup (POC 4F).
   - Handle the mistake case: if the user picks the wrong mode (Mirror / Window)
     the app should **detect it and show a repair card** — "Your glasses are set to
     Mirror; open System Settings → Displays → Air 2 Pro → Use as: Extended Display"
     — so a wrong choice is recoverable without reinstalling.

3. **Dev/prod build split + permission-gated AR states.** During first-run, after
   granting the **first** permission (likely **Accessibility** for the CGEventTap —
   hotkeys/cursor confinement) but **before** Screen Recording was granted, the
   glasses showed the old **"POC 4" dev/test scene**, with no explanation of why
   capture wasn't working. TODOs:
   - (a) **Separate dev vs main behavior** (a Release-only compile flag / xcconfig /
     scheme — "like a `.env` for dev vs main"): the **POC-4 test scene shows only in
     dev**, never in the shipped app.
   - (b) In the **production** build, when Screen Recording is not yet granted, the AR
     view should show a **clear, actionable message** instead of the POC-4 scene —
     e.g. "Screen Recording permission needed — grant it in System Settings → Privacy
     & Security, then **restart Panorama**." (SCK Screen-Recording grants generally
     don't take effect until app restart, so the copy must say restart.)
   - (c) Two permission prompts were seen (order: first ≈ Accessibility, then Screen
     Recording). Consider labeling each in the wizard so the user knows which is which
     and what each unlocks.

4. **Distance control (promote depth to a real feature).** Requested by the user:
   move a monitor **closer/farther** — distinct from resize. The capability already
   exists as a debug-only nudge (`AppCommands.nudgeDepth`, `,`/`.` keys, 0.10 m step;
   default wall at `wallDepth = -2.0` m; `minQuadZ` near-clamp) but is AR-focus-only
   and not in the UI. TODO:
   - Expose **per-monitor distance** AND **whole-wall distance** (dolly the whole rigid
     group) via global hotkeys + a Settings slider, persisted like position/size.
   - Keep a **comfort near-limit** (fixed-focus optics → too close = vergence/
     accommodation strain; POC 2/3 found ~2 m comfortable). Consider a soft warning
     near the limit.
   - Clarify in UI copy that distance changes *depth feel + angular size + FoV usage*,
     whereas size changes only apparent bigness at a fixed distance.

5. **About section (do at public release).** Add an "About Panorama" surface
   (menu-bar item → panel, or a Settings → About tab) with: app name + version
   (1.0.0), "Developed by <the user>", and a link to the GitHub repo. Not a public
   repo yet — wire the real repo URL + author name when the project is released
   publicly. Include the placeholder-icon note / any credits as needed then.

6. **Open-source readiness (before public release).**
   - (a) **Generalize the glasses PID match.** The IMU driver only binds to the
     user's unit: `poc-rust-drivers/vendor/ar-drivers/src/nreal_air.rs` hardcodes
     `PID = 0x0432` (VID `0x3318`), patched from upstream `ar-drivers-rs`'s `0x0424`
     (strict-equality match in `open_vid_pid_endpoint`). Other Air 2 Pro firmwares /
     Xreal models have different PIDs → NotFound for anyone else. Fix per POC1_NOTES:
     match a **list of known PIDs** (or VID + product-string "XREAL Air 2 Pro")
     rather than a single constant. Do this before release or every non-dev user
     hits the same wall.
   - (b) **Licensing + attribution.** The project vendors/patches third-party code:
     `ar-drivers-rs` (badicsalex; PID + mag-emit patches applied),
     `fusion-ahrs` (port of xioTechnologies/Fusion, MIT), and a ~23-line iron-calib
     function ported from the Linux nreal driver. Preserve upstream LICENSE files in
     `vendor/…`, add a NOTICE/README crediting each, mark our patches, and add the
     project's own LICENSE. Note the private `CGVirtualDisplay` API (fine for direct
     distribution, not App Store).
   - (c) **File the upstream PR** to `badicsalex/ar-drivers-rs` widening the PID
     matcher (pending since POC 1) — reduces our fork delta before open-sourcing.

7. **Grey out resolution for mirror monitors** (UX polish, not a bug). When a
   monitor's Source = mirror a real display, its **resolution follows the mirrored
   display** — the user shouldn't be able to change it. Disable/grey out the
   Resolution control (Settings → Displays row + menu-bar Resolution submenu) for
   `.mirror` monitors, with a tooltip ("Resolution follows the mirrored display").
   Own monitors keep the control. (Mirror source already forces capture scale 1× and
   aspect from the real display — this just makes the UI reflect that.)

8. **Pitch head-follow — root cause UNCONFIRMED.** Air first-run: the wall entered a
   state where looking up/down made the monitors follow the head (pitch), while yaw
   stayed world-locked. It *looked like* full billboard mode, but **we cannot confirm
   that was the cause** — it could be something else (stale/tilted head-tracking
   reference, a stuck mode, or a view-transform edge case). An **app restart cleared
   it** (restart resets `billboardMode` to the `.yawOnly` default — it isn't
   persisted). It was not diagnosable live, so the real prerequisite is **better
   logging (item #10)** with wall-clock timestamps: next time it happens the user notes
   the time, and we correlate against the log. Candidate code sites if it IS billboard:
   `Renderer.swift` draw() `renderRot = rollFree(headMetal * yawOnly(refMetal).inverse)`,
   billboard switch ~L864–871, `facePitch` L681/940; toggle at `toggleBillboardMode()`.
   Sub-TODO regardless of cause: make the **billboard toggle a reliable global control**
   (global hotkey + menu-bar/Settings toggle that works regardless of focus) so a user
   can never get stuck in a facing mode they can't leave; show current mode + a toast.

10. **Logging overhaul (diagnosis enabler — do this before chasing #8).** Current
    logging is a custom `poc4jLog`/`poc4iLog` appending tagged lines to
    `/tmp/XrealPOC2.log`: no levels, no easy on/off, and **lines lack wall-clock
    timestamps**. User wants:
    - (a) a real logging wrapper/library with **easy runtime enable/disable + verbosity
      levels** (user preference: **verbose by default — "the more logs the better"**);
    - (b) **wall-clock timestamp (incl. the hour, e.g. `HH:MM:SS`) on every line**, so
      the user can say "the bug happened ~around HH:MM" and we correlate;
    - (c) keep the file sink (`/tmp/…`) and consider `os.Logger`/OSLog unified logging
      so it's also visible in Console.app; a menu-bar "Reveal log" / verbosity toggle.
    - Options: Apple `swift-log`, `OSLog`/`os.Logger`, or CocoaLumberjack.
    - Also rename the log file + tags `XrealPOC2` → `Panorama` (post-rename hygiene).
    This is the prerequisite for diagnosing #8 and other worn-only intermittent issues.

9. **Spectator / capture view (for demo videos).** User wants to record what they see
   through the glasses — one eye is enough. Doable and clean: the SBS render is two
   1920×1080 rectilinear eye views (no distortion mesh needed on Air optics), so one
   half is presentable as-is. Options, best→quickest:
   - (a) **Mono spectator window** (recommended): a normal resizable macOS window
     rendering a single-eye (or dedicated mono) camera of the same head-tracked scene;
     record it with QuickTime / ⌘⇧5 / OBS (mic + webcam for a presenter cut). Standard
     "VR spectator view."
   - (b) **In-app recording:** capture one eye's Metal texture per frame →
     `AVAssetWriter` → `.mp4`, toggled from the menu. Most polished, more work.
   - (c) **No-code today:** screen-record the **compositor virtual display** (carries
     the SBS frame; visible to SCK/QuickTime even though the glasses are hidden) and
     crop to the left 1920×1080 half in a video editor.

## Backlog bugs

**BUG (reported 2026-07-13 → Beta 5.1): app unresponsive to glasses connect after
~1 day running idle.** The user left Panorama running for a day (the Mac presumably
slept in between), then plugged the glasses in — the app did nothing (no AR, no
auto-setup). A relaunch would presumably fix it, but a long-lived agent must survive
this. **Suspected sleep/wake territory** — audit AV-3 / H6 candidates: (a) the SCK
capture stream dying across sleep and not being restarted on wake; (b) the display
reconfiguration listener (`CGDisplayRegisterReconfigurationCallback`) not firing or
being torn down across wake; (c) timers (pacing / heartbeat) not surviving wake.
Prerequisite for diagnosis is the logging overhaul (item #10) with wall-clock
timestamps + an `NSWorkspace` sleep/wake notification trace. Log tail: **not saved**
from the affected machine (no `/tmp/XrealPOC2.log` captured this session) — next
recurrence, grab the tail around the connect attempt and attach it here.

## Merge

After Part A passes and the user approves, propose folding `poc-4j4-packaging` to
`main` with a message referencing this notes file (never commit autonomously). The
DMG artifact lives in `dist/` (gitignored); the build recipe is versioned here.

### Merge decision (2026-07-16, Beta 5.2a gate 0)

**The formal Part A ledger is DEFERRED.** The packaging work (Parts B + C) has been
**field-validated by daily use on the Studio + the Air since 2026-07-11** — the app
installs from the DMG, runs end-to-end, tracking live ("Perfect it worked", Air
first-run). Daily field use stands as **informal validation**; the systematic
row-by-row Part A sweep is **deferred to Beta 5.0/5.1**. On that basis
`poc-4j4-packaging` is merged to `main` (user-approved) so Beta 5.2a
(per-monitor distance) can branch from a clean main. The Part A table above stays as
the eventual formal ship-gate to run before a public/wider release.
