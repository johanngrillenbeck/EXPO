---
title: Render Full Mix from Cue
layout: default
nav_order: 4
parent: Cue Scripts
---

# Render Full Mix from Cue

| Info and Status         |                |
| ----------------------- | -------------- |
| To be executed from     | Cue            |
| Spec'd                  | ✅              |
| Release version roadmap | v1             |
| Implemented             | ✅              |
| Depends on              | Ultraschall API (WAV format string only), ReaImGui, SWS |

**Script Logic:**
- Applies the Cue-project [render safety checks]({% link general info/render-safety-checks.md %}), including Cue/Assembly frame-rate matching and EXPO-region frame alignment.
- Parses region names on the EXPO Ruler Lane and matches them to the cue ID and version in the Cue project filename. In a multicue project, shows a checklist of matched regions; missing cues are reported and skipped.
- Confirms and applies any region naming/frame-alignment changes as one undoable operation. Selected regions are renamed to `<cueId>_<version> <start timecode> - <end timecode>`, matching the preview and pre-mix actions.
- Reads the Master track's channel count and renders each selected cue's master mix to `05_Delivery` as a 24-bit PCM WAV at 48 kHz. Multichannel masters are rendered without a stereo-fold-down warning; the Master channel count is the intended full-mix channel count.
- Sets the REAPER render resample config to r8brain free through SWS `SNM_SetIntConfigVar("projrenderresample", 10)` before each render. This config preference remains set after the script finishes.
- Uses REAPER's native project render settings and action `42230` ("Render project, using most recent render settings"). Ultraschall is used only to construct the WAV format string.
- Snapshots the current native render settings and project dirty state before rendering, then restores them after success or failure.
- Does not overwrite or silently increment existing files. Any existing full-mix file matching the same project prefix, cue, and version blocks rendering, including files from an earlier failed or misconfigured attempt.

## Filename construction

`[projectPrefix]_[cueId]_[version]_full-mix_TC-$starttc`

`$starttc` supplies the region start timecode in `HH.MM.SS.FF` format. The expected WAV path is checked before rendering, and the render is counted only if the exact expected file appears afterward.

## Full mix from Cue vs. full mix from STEMs

A full mix can be delivered either directly from the Cue project or built from the mixed STEMs in the Assembly project. These are alternative deliverables for a given cue/version and are not intended to co-exist in `05_Delivery`:

- Render from the Cue when no STEMs need to be delivered.
- Render pre-mix STEMs from the Cue and use the Assembly final export when STEMs must be delivered and the full mix must null with them.

Because EXPO never overwrites versioned deliverables, an existing full mix for the same cue/version blocks the alternate path. Bump the version or delete the existing file before switching approaches.

## Native render settings

Before each render, the action applies master-mix mode, custom frame-aligned bounds, 48 kHz, the Master track's channel count, the WAV format string, the output folder/pattern, and disables tails, normalization, dither, and adding output to the project. REAPER's "Do not render files that are likely silent" option remains enabled, so a cue that produces no audible output creates no file and is reported as an error.

**Limitations:** The native project API does not expose per-file render-stat sidecars (`outfile.render_stats.html`) or the offline render speed setting. Those options are not guaranteed by this implementation.
