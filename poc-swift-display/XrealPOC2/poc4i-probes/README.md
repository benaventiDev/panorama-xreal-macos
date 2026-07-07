# POC 4I probe CLI

Throwaway probe harness from the 2026-07-07 POC 4I probe session — kept
because several subcommands double as repair tools for this machine's
recurring display-arrangement scramble. Evidence and verdicts:
`../POC4I_PROBE_NOTES.md`.

Build:

    swiftc -O probes.swift -import-objc-header CGVirtualDisplayPrivate.h \
        -framework CoreGraphics -framework AppKit -framework ScreenCaptureKit \
        -o probes

Subcommands (see `./probes` for usage):

| Command | Purpose |
|---|---|
| `list` | dump CG online/active lists, NSScreen, mirror state |
| `fixlg` | set the LG main display back to 3840x2160@60 (it silently reverts to 50 Hz) |
| `unmirror-glasses` | break "glasses mirror something" scramble, restore SBS mode + origin |
| `unmirror` | break "Samsung mirrors something" scramble, restore its mode + origin |
| `samsungmode` / `glassesmode` | force a display back to its native mode (two-step kick) |
| `create W H hidpi hold [rates] [vend prod ser]` | create a virtual display, dump modes |
| `sck W H hidpi [two]` | SCK capture test incl. FB17797423 two-display repro attempt |
| `sckenum` | just list SCShareableContent displays |
| `identity phase1\|phase2\|phase3` | arrangement-persistence / un-hijack tests |
| `teardown` | scoped-release termination test |
| `captureseq [b]` | CGDisplayCapture sequencing probe (needs glasses) |
| `mirror [hold] [W H]` | mirror glasses onto a virtual, dump enumerations (needs glasses) |
