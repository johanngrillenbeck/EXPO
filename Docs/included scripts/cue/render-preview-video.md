---
title: Render preview video
layout: default
nav_order: 7
parent: Cue Scripts
---

# Render preview video

| Info and Status         |                |
| ----------------------- | -------------- |
| To be executed from     | Assembly or Cue |
| Spec'd                  | ✅              |
| Release version roadmap | v1             |
| Implemented             | ✅              |
| Depends on              | Ultraschall API (video format string only), ReaImGui, SWS |

**Script Logic:**
- Builds the render candidates from regions on the Assembly's `EXPO (Video Preview)` ruler lane. Region names must be `<cueId>_<version>` (for example `1m01_v03`).
- When started from a Cue project, scopes the run to the cue/version(s) in the current Cue project filename.
- Checks both the EXPO folder tree and the Assembly project for the required music:
    - Preview MP3 in `04_Previews` placed on `CUES/Preview`
    - Full-mix WAV in `05_Delivery` placed on `CUES/Full Mix`
    - Preview audio is preferred; the full mix is used as a fallback.
- Prompts for the missing dependency and executes the existing action rather than duplicating its logic:
    - No audio file on disk → “Render preview audio now?” loads `jg_EXPO_Render preview audio.lua`.
    - Audio exists but is not placed in the Assembly → “Run Place cues now?” loads `jg_EXPO_Place cues.lua`.
    - If the preview-audio action defers its multicue checklist, the video action waits for the expected MP3 and lets the user cancel the wait.
- Applies the Cue-project render safety checks where applicable, including frame alignment of the Video Preview region. Alignment changes are confirmed and applied as one undoable operation; the region name is not changed.
- Isolates the selected audio with the version lanes created by Place cues:
    - The target version lane on `CUES/Preview` or `CUES/Full Mix` is set to play exclusively.
    - The other CUES child tracks are muted temporarily.
    - The `VIDEO` track is left unmuted so its dialogue audio is included in the final mix. Video items and video lanes are not modified.
    - Track faders, pan, item volumes, item mutes, and video lane selection are left untouched.
- Renders through REAPER's native render action using the project's master mix, custom frame-aligned bounds, stereo, 48 kHz and the `..._preview.mp4` filename. The documented Windows Media MPEG-4 format is used when available:
    - H.264, 2000 kbps
    - AAC, 320 kbps
    - 1280 × 720
    - FPS from the project
- Sets REAPER's render resample config to r8brain free through SWS `SNM_SetIntConfigVar("projrenderresample", 10)` before each render. This config preference remains set after the script finishes.
- Refuses to overwrite or auto-increment an existing `..._preview.mp4`. The user must bump the version or delete the old file.
- Snapshots and restores the native render settings, project dirty state, track mute/solo state, and lane-play state after success or failure. Each render is counted only if the exact expected MP4 appears as a new file.
- If the selected full mix or the Assembly master is multichannel, asks the user to confirm that a stereo fold-down has already been applied. Otherwise it falls back to a placed preview MP3 when possible.
- Renders one MP4 per selected cue/version. A continuous multi-cue video is deferred to v2.

**Native render settings:** The action uses REAPER's native project render settings and action `42230` (“Render project, using most recent render settings”). It applies master-mix mode, custom frame-aligned bounds, stereo, 48 kHz, the MP4 format string, the output folder/pattern, and disables tails, normalization, dither, and adding output to the project. `RENDER_ADDTOPROJ = 0` is used so REAPER does not skip a video render as “likely silent”. The exact target path is verified through `RENDER_TARGETS` before rendering.

**Under the hood:**
- Calls REAPER's native render action after setting and reading back the project render settings.
- Uses Ultraschall's `CreateRenderCFG_WMF` for the MPEG-4/H.264/AAC format string only; falls back to `CreateRenderCFG_QTMOVMP4_Video` if WMF is unavailable.
- Uses `H.getVersionLaneIndex`, `H.setLanePlayExclusive`, and `H.getLanePlayState` to select the version lane and restore the previous lane playback state.
- Loads the sibling EXPO actions with `dofile` so the existing scripts remain the single implementation of preview-audio rendering and cue placement.
