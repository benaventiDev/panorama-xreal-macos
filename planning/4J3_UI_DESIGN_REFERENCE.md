# 4J3 — UI Design Reference: Immersed & Virtual Desktop Patterns for the Xreal Mac App

Research date: 2026-07-08.
Goal: model our menu-bar app + settings window + in-AR interaction on Immersed and Virtual Desktop, taking only what maps to our feature set (3DoF, see-through AR, 3 world-locked virtual monitors, keyboard+mouse only, no in-AR pointer).

Confidence markers: **VERIFIED** = official doc / store listing / vendor site. **REPORTED** = reviews, community guides, video descriptions, user blogs.

---

## A. Per-app findings

### A1. Immersed (Quest / Vision Pro / Visor; desktop agent on Mac, Windows, Linux)

**Monitor add/remove & counts**
- Free "Starter" tier: up to **3 virtual screens**; Pro (paid): up to **5 virtual screens**. — VERIFIED (immersed.com/modes pricing page)
- Screen count is the primary paywall lever; resolution is the secondary one (see below). — VERIFIED
- Virtual displays are enabled either from the **desktop Agent** or via an **"Add Screen" (+) button inside the headset app**; both surfaces can create/remove screens. — VERIFIED (immersed.com/faq)
- On Vision Pro: up to 4 virtual + 1 mirrored physical = 5 total; 2 extras free, other 2 behind a $50 IAP. — REPORTED (UploadVR hands-on, May 2024)

**Resolutions offered**
- Fixed **preset list**, not free-form: Starter = 1440x900, 1366x768, 1280x1024, 1280x854, 1280x720; Pro adds 2560x1440, 3200x1800, 3840x2160. — VERIFIED (pricing page)
- Virtual monitors spawn at a low default (~1400x900) and users are advised to raise them in settings; resolution is set per-monitor from an in-headset **Menu > Settings > Monitors** panel. — REPORTED (user blog, justinwlin.netlify.app)

**Positioning / resizing screens (in headset)**
- Screens are "unlocked" for arrangement via a **quick menu toggle (edit/arrange mode)**, then grabbed and dragged with controller trigger or hand pinch; size is adjusted with a grab-and-pull/stretch gesture. — REPORTED (YouTube "Tips & Tricks — Move Screens Around", ZyberVR comparison, video summaries)
- Screens sit in a **snap grid by default and move as a group**; they can be **ungrouped** for individual placement. — REPORTED
- Per-screen **curved vs flat toggle** and curvature adjustment. — REPORTED
- Positioning on Vision Pro was described as "janky and imprecise" — direct manipulation of world-locked screens is hard even with 6DoF hand tracking; a lesson in favor of discrete/precise controls. — REPORTED (UploadVR)

**Recentering / reset**
- Dedicated **"Reset Positions"** action that snaps all screens back to a default arrangement in front of the user (has its own official Tips & Tricks video). — REPORTED (Immersed YouTube)

**Layout memory**
- **"Screen Configuration Slots"**: multiple named/numbered saved monitor arrangements, switchable from the in-headset Settings > Monitors panel (e.g. "widescreen center + Mac screen side" vs another layout per workflow). — REPORTED (Immersed YouTube "Screen Configuration Slots"; user blog confirms saving multiple monitor configurations)

**Desktop Agent (computer side)**
- Agent is a small background app (menu-bar item on macOS) whose jobs are: pairing/connection, enabling virtual displays, and stream-quality settings. — VERIFIED that agent exists and is the setup surface (immersed.com/setup: "install the Immersed Desktop Agent… Complete set up on the agent"); menu-bar placement REPORTED.
- Agent-side settings observed by users: **Super-sampling (0–10)**, **Retina quality (0–10** — renders 1x…2x pixel density, each step costs latency), **Encode quality (low/med/high/highest** — affects bandwidth/latency, not sharpness), **Virtual mouse toggle** (reduces input latency), Wi-Fi Direct connection mode. — REPORTED (user blog)
- FAQ topics confirm the agent handles: audio routing to headset (Mac), webcam forwarding, firewall guidance, virtual display enablement, troubleshooting black screens / mouse-edge sticking. — VERIFIED (FAQ headings)

**Onboarding / first-run**
- Flow: download agent on computer → sign in (email magic link / Google) → agent walks through setup → put on headset, app discovers the computer on LAN and pairs. FAQ has a dedicated ONBOARDING category. — VERIFIED (setup page + FAQ structure)

**Upgrade gating**
- Free tier is fully useful (3 screens, standard resolutions); Pro unlocks more screens, higher resolutions, more environments and collaboration. Gating happens at the "add 4th screen" / "pick premium resolution" moments. — VERIFIED (pricing page)

**Not applicable to us (Immersed)**: environments/cafés/space stations, avatars, public co-working rooms, screen-sharing/collaboration, webcam Persona forwarding, hand tracking, Visor headset ecosystem.

### A2. Virtual Desktop (Meta Quest; Streamer app on Windows & macOS)

**Multi-monitor support**
- Up to **3 monitors on Quest 3** (2 on Quest 2/Pro, 1 on Quest 1); mix of physical + spawned virtual monitors. — REPORTED (comprehensive community guide, vrdiscord.com; corroborated by UploadVR)
- macOS streamer (rewritten 2025) natively **spawns up to 3 virtual monitors on Mac** and outperforms Apple's Mac Virtual Display in framerate/latency. — VERIFIED (UploadVR reporting dev statements + hands-on)
- Resolution caps: single monitor up to 3840x2160 (Quest 3), multiple monitors capped lower (2560x1440 each); "Use Optimal Resolution" checkbox locks to headset-optimal vs native. Bitrate budget is **shared across active monitors** (120 → 60 → 40 Mbps). — REPORTED (vrdiscord guide)

**In-headset monitor management — the key UX pattern**
- **Above-monitor control bar** (appears on click/pinch above a screen): **Head Lock** (billboard analogue), **Transparency**, **Reset View** ("resets view of monitor to where you look"), **Adjust Height**, **Adjust Distance**, **Adjust Curve**, **Adjust Size** — i.e. per-monitor placement is done with **discrete sliders/steppers, not free drag**. — REPORTED (vrdiscord guide with screenshots)
- **Below-monitor bar**: SBS video options, **Switch Monitor** (choose which desktop shows on the primary virtual screen), **Add Monitor**, **Remove Monitor**, Show Keyboard. — REPORTED
- Controller grip button = press-and-hold to move/resize screens (direct-manipulation alternative to the sliders). — REPORTED
- **"Arrange monitors on recenter"** option: recentering also re-lays-out the multi-monitor arrangement in front of you — recenter doubles as "bring my whole wall to me". — REPORTED (arvrtips)

**Desktop Streamer app (computer side)**
- Slim utility (system-tray on Windows; menu-bar utility on macOS) with tabbed sections: **Accounts** (paired headset usernames, up to 4), **Bindings** (global hotkeys), **Options** (Video / Audio / Game / System groups), **Media**, **About** (system + encoder diagnostics, "check for interfering apps", update check). — REPORTED (vrdiscord guide; SourceForge listing confirms Mac menu-bar utility + frame rate/bitrate/encoding/resolution settings)
- **Global keyboard bindings** exposed on the computer: `Shift+Win+A` = switch monitor, `Shift+Win+D` = toggle VR mode. Precedent for a small, discoverable hotkey table in the desktop app. — REPORTED
- System options: Start with OS, Start minimized in tray, ask-for-access on new device, lock computer on disconnect, Reset to Defaults button. — REPORTED
- In-headset settings taxonomy: tabs for **Computers / Environments / Games / Settings / Streaming / Input**; quality ladder presets (Potato→Godlike) that pick resolution by GPU; frame-rate picker; codec/bitrate. — REPORTED

**Not applicable to us (VD)**: PCVR game streaming, environments, passthrough/desk portal, controllers/hand tracking, body/eye/face tracking, SSW, codecs-over-WiFi concerns (we're wired DisplayPort).

### A3. Mac-side AR comparators

**XREAL Nebula for Mac** (discontinued predecessor of exactly our product; binary is in this repo at `nebula-re/`)
- 3 virtual displays (1 mirror + 2 extended); per-display **size 45"–154"**, **distance 1.5m–9m**, optional rotation to portrait; 3DoF world-locked. — REPORTED (GSMArena coverage of official update)
- Shipped as a Mac app with a **menu-bar plugin** (`MenuBarPlugin.bundle` inside the app — verified locally in repo). Pattern: menu-bar first, main window only for setup/arrangement.
- Community feedback complained about input-focus switching between displays — our "glasses hidden from macOS" design already sidesteps this. — REPORTED (XREAL forum)

**Apple Mac Virtual Display (Vision Pro)** — the platform-native benchmark
- Connect from Control Center; **one** virtual screen with aspect presets: Standard 16:9, **Wide 21:9, Ultrawide 32:9** (wraps around you) instead of multiple monitors. — VERIFIED (Apple Support)
- Resize by pinch-dragging the **corner window bar**; move nearer/farther like any visionOS window; **press-and-hold Digital Crown recenters everything** — a single hardware-adjacent global recenter gesture. — VERIFIED (Apple Support)
- Take-away: Apple validates (a) few, large, curved ultrawide surfaces over many small ones (matches our 5120x1440 monitors), (b) one universal recenter action, (c) aspect-ratio presets instead of raw resolution entry.

---

## B. Extracted intersection → proposed UI

Our constraints: mouse/keyboard only (pointer lives on the desktops), 3DoF yaw-pitch-roll head pose, fixed depth wall, up to 3 monitors at 5120x1440, arrangement memory already implemented, hotkeys already exist.

### B1. Control-metaphor decision

Both apps separate **"use mode"** (screens locked, you work) from **"arrange mode"** (screens unlocked, you place them). Immersed uses an explicit unlock toggle; VD uses hold-grip or the above-monitor bar. Since we have no in-AR pointer, we adopt:

- **Move Mode** (toggled by hotkey and from the menu bar): the selected monitor gets a visible highlight/border in AR; **arrow keys / mouse movement drive yaw-pitch placement** on the wall; modifier+arrows (or scroll wheel) = size; Tab / number keys cycle selection; Enter/Esc commits/cancels; screens the mouse would normally control are frozen while Move Mode is active. This is the keyboard analogue of VD's grab-and-hold and Immersed's unlock-then-drag.
- **Discrete controls beat free drag** on this hardware: VD's height/distance/curve/size sliders and Apple's aspect presets both exist because free 3D dragging is imprecise (Immersed's Vision Pro drag was called "janky" even with hand tracking). Every Move Mode operation must also be reachable as a stepper in the settings window (numeric fields + sliders), so arrangement is fully possible without ever entering AR-side manipulation.
- **In-AR HUD strip** (our analogue of VD's above-monitor bar): while Move Mode is on, render a small world-locked caption under the selected monitor showing its name and the active key bindings. No pointer needed — it's display-only.

### B2. Menu-bar menu (the daily surface — pattern: both streamers are tray/menu-bar-first)

```
[Glasses icon — filled when connected, hollow when not]
──────────────────────────────
Status: Xreal Air 2 Pro — Connected (72 Hz)   [or "Not detected"]
──────────────────────────────
Virtual Monitors
  ✓ Monitor 1  (5120x1440)          ⌥⌘1
  ✓ Monitor 2  (5120x1440)          ⌥⌘2
  ✗ Monitor 3  — Add                ⌥⌘3
──────────────────────────────
Recenter View                        ⌥⌘R      ← VD "Reset View" + Apple Crown-hold
Move Mode                            ⌥⌘M      ← Immersed unlock / VD grip-hold
Billboard Mode (yaw-follow)          ⌥⌘B      ← VD "Head Lock" analogue
──────────────────────────────
Layouts                               ▸        ← Immersed "Screen Configuration Slots"
  ✓ Desk — 3 across
    Couch — single center
    Save Current as Layout…
──────────────────────────────
Pause Streaming / Disconnect
Settings…                            ⌘,
Quit
```

Rationale per line: per-monitor checkmark toggles = Immersed's Add Screen (+) / VD's Add/Remove Monitor; Recenter as the most prominent single action = universal across all four references; Layouts submenu = Immersed slots; Status line = VD Streamer's Computers tab reduced to one line.

### B3. Settings window — tabs and controls

Taxonomy borrowed from VD Streamer (Options groups + About diagnostics) crossed with Immersed's agent settings. Four tabs:

**1. Displays**
- List of the 3 virtual monitors: enable/disable, name, resolution preset dropdown (curated list à la Immersed — e.g. 5120x1440 HiDPI, 3840x1080, 2560x1440 — not free-form), HiDPI toggle.
- Per-monitor placement steppers: **Yaw (°), Pitch (°), Size (virtual inches or scale %)** — and, if wall depth ever becomes per-monitor, Distance. Mirrors VD's Adjust Height/Distance/Size sliders and Nebula's 45–154" / 1.5–9m ranges.
- "Reset positions to default" button (Immersed Reset Positions).

**2. Layouts**
- Saved arrangements table (name, monitor count, last used) with Save current / Apply / Rename / Delete; "Restore last layout on connect" checkbox; optionally "Recenter also re-applies layout" (VD's *arrange monitors on recenter*).
- Records both AR positions and the macOS display arrangement — call that out in the UI ("Saves AR placement + macOS monitor order").

**3. Tracking & Behavior**
- Recenter behavior: instant vs animated; what recenter does (yaw only vs yaw+pitch).
- Billboard mode default on/off; billboard smoothing/deadband slider.
- Startup: **Launch at login**, **Start hidden in menu bar** (VD System settings), auto-connect when glasses plugged in, action on unplug (pause vs remove displays).
- Hotkeys editor: table of all global shortcuts with rebind (VD Bindings tab).

**4. Quality & About**
- Render quality: supersampling / render-scale slider with a plain-language latency warning (Immersed Retina-quality lesson: label the cost, e.g. "Higher = sharper text, more GPU"); refresh-rate selector if the glasses expose one; FoV-fit or size-calibration nudge.
- Diagnostics à la VD About: glasses model + firmware, connection state, current render FPS, dropped-frame counter, "copy diagnostics" button, check-for-updates.
- Reset all settings to defaults.

### B4. First-run flow (composite of Immersed agent onboarding + VD ask-for-access)

1. Launch → single window, 3–4 steps, menu-bar icon appears immediately.
2. **Permissions step**: Screen Recording (if needed for capture), Accessibility/Input Monitoring (for global hotkeys), driver/DriverKit approval for virtual displays — each with a live green check and a "Open System Settings" button (Immersed FAQ devotes many entries to exactly these failure modes; surface them proactively).
3. **Connect glasses step**: detect Xreal over USB-C, show model + firmware, confirm "hide glasses display from macOS" behavior.
4. **First monitor step**: spawn Monitor 1 centered, prompt user to put glasses on, then a full-screen overlay teaches the three core hotkeys (Recenter, Move Mode, Add Monitor) — the AR equivalent of Immersed's guided setup.
5. Finish → window closes, everything else lives in the menu bar. Re-runnable from Settings ("Run setup again").

### B5. Defaults borrowed
- New monitors spawn centered-front at a sane size, slightly offset from existing ones (both apps).
- Default arrangement = gentle arc facing the user (VD curve default; our "wall" already approximates this).
- Free/logical cap of 3 monitors is consistent with VD-on-Quest-3 and Immersed Starter — no gating needed for a hobby app, but the "Add Monitor" slot pattern (visible but empty 3rd slot) is worth keeping for discoverability.

---

## C. Explicitly NOT taken (design boundary)

- **Immersive environments / skyboxes / cafés / planets** — see-through AR; the real world is the environment.
- **Avatars, co-working rooms, collaboration, screen sharing** — single-user local tool; needs servers and social stack.
- **Hand tracking / VR controllers / gaze-pinch input** — Xreal Air 2 Pro has no cameras-for-hands or controllers; mouse+keyboard only.
- **Passthrough / desk portal / greenscreen config** — meaningless on transparent optics.
- **PCVR game streaming, codecs, bitrate, Wi-Fi tabs (VD Streaming tab, Immersed encode/Wi-Fi-Direct)** — we are wired DisplayPort, no video-over-IP; the whole network-quality settings cluster disappears.
- **6DoF placement (height/distance per monitor, walk-around)** — 3DoF only; keep placement to yaw/pitch/size on a fixed-depth wall.
- **Body/eye/face tracking forwarding (VD)** — hardware doesn't exist here.
- **Subscription/pro gating & accounts** — hobby app; no login, no tiers (noting the pattern only for possible future resolution-preset gating).
- **In-headset virtual keyboard** — physical keyboard is always present.
- **Webcam/Persona forwarding (Immersed)** — out of scope.

---

## D. Open design questions (genuinely build-changing)

1. **Move Mode input**: should the mouse drive monitor placement while in Move Mode (capture the pointer, hide it from the desktops), or arrows/keys only? Mouse-capture is much faster but requires swallowing events from the frozen desktops.
2. **Recenter scope**: recenter the whole wall as a rigid group (Apple/VD model, plays best with layout memory), or only the selected monitor? And should recenter optionally re-apply the saved layout (VD's "arrange monitors on recenter")?
3. **Settings window tech + tone**: native SwiftUI settings (Ventura-style tabbed) vs a single scrolling window? Affects how the per-monitor steppers and layouts table are built.
4. **Per-monitor curvature/pitch**: is the "virtual wall" staying strictly cylindrical/flat at fixed depth, or do we want VD-style per-monitor curve/height controls now? This decides whether placement state is (yaw, size) or (yaw, pitch, size, curve).
5. **First-run virtual display creation**: auto-create Monitor 1 on first connect (Immersed-style instant gratification) or ask before creating any virtual display (VD-style ask-for-access conservatism)? Matters because creating displays reshuffles the user's macOS window layout.

---

## E. Sources

**Immersed**
- Pricing/tiers/resolutions (VERIFIED): https://immersed.com/modes
- FAQ — agent, virtual displays, multi-monitor, onboarding categories (VERIFIED): https://immersed.com/faq
- Setup/download flow (VERIFIED): https://immersed.com/setup
- Agent settings, retina/encode quality, saved monitor configs (REPORTED): https://justinwlin.netlify.app/blog/immersed-settings/
- Official Tips & Tricks videos — Move Screens Around, Reset Positions, Screen Configuration Slots (REPORTED): https://www.youtube.com/watch?v=u19e3wf-nq8 , https://www.youtube.com/watch?v=De2WO2L78eQ , https://www.youtube.com/watch?v=xI-aceKGDGk
- Vision Pro hands-on, monitor counts, IAP gating, janky positioning (REPORTED): https://www.uploadvr.com/immersed-for-apple-vision-pro-virtual-extra-mac-monitors/
- Quest store listing: https://www.meta.com/experiences/immersed/2849273531812512/
- Screen manipulation/curvature/snap-grid tips (REPORTED): https://zybervr.com/blogs/news/immersed-vs-virtual-desktop-the-ultimate-guide-to-vr-productivity-tools
- (Official Zendesk "Screens" help article is now offline: https://immersed.zendesk.com/hc/en-us/articles/7296242794253-Screens)

**Virtual Desktop**
- Official site / streamer download: https://www.vrdesktop.net/
- Comprehensive interface + streamer guide, above/below-monitor bars, settings taxonomy, bindings, resolution caps (REPORTED, screenshot-backed): https://vrdiscord.com/guides/quest-wireless/virtualdesktop.html
- macOS streamer rewrite, 3 native virtual monitors on Mac (VERIFIED reporting): https://www.uploadvr.com/virtual-desktop-macos-streamer-update/
- Multi-monitor rollout: https://www.uploadvr.com/virtual-desktop-multiple-monitors-update/
- Best-settings guide incl. "arrange monitors on recenter" (REPORTED): https://arvrtips.com/virtual-desktop-on-meta-quest/
- Mac streamer as menu-bar utility (REPORTED): https://sourceforge.net/app/virtual-desktop-streamer/mac/

**Mac-side comparators**
- Apple Mac Virtual Display official guide — Control Center, resize bar, Digital Crown recenter (VERIFIED): https://support.apple.com/guide/apple-vision-pro/use-mac-virtual-display-tan357ede966/visionos and https://support.apple.com/en-us/118521
- visionOS 2.2 Wide/Ultrawide modes (VERIFIED reporting): https://9to5mac.com/2024/11/04/visionos-2-2-adds-new-wide-and-ultrawide-settings-for-mac-virtual-display/
- Nebula for Mac virtual displays — sizes/distances (REPORTED): https://www.gsmarena.com/xreal_updates_its_nebula_for_mac_app_with_virtual_display_and_virtual_cinema_support-news-59096.php
- Nebula feedback thread (REPORTED): https://community.xreal.com/t/macos-nebula-feedback/3835
- Nebula menu-bar plugin verified locally in this repo: `nebula-re/Nebula for Mac.app/Contents/PlugIns/MenuBarPlugin.bundle`
