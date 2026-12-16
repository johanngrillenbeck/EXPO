---
title: Workflow
layout: default
nav_order:
---

# Render safety checks

## Renders from Cue Projects
- Checks if current project is valid Cue
- Checks if current Cue Project and Assembly Project have the same FPS setting.
- Iterates through all regions on EXPO Ruler Lane to check if their start and end points are on a whole frame number, moves start forward or end backward if necessary.

**Only for MP3 previews**:
If the master has more than two channels, requires confirmation that stereo fold-down has already been applied. Automatic temporary fold-down is deferred to v2.
The preview action renders the master mix using REAPER's native render action, snapshots/restores native render settings and dirty state, and requires the exact expected MP3 to appear as a new file. Both native render actions use SWS `SNM_SetIntConfigVar("projrenderresample", 10)` to set r8brain free before rendering; this REAPER config preference remains set afterward. Full-speed offline mode is not exposed through the native project render settings used here.

**For video previews**:
Video previews are rendered from the Assembly project's `EXPO (Video Preview)` ruler lane. Each region must be named `<cueId>_<version>`. Before rendering, EXPO verifies that the required music exists in the folder tree and is placed in the Assembly:
- a preview MP3 on `CUES/Preview`, or
- a full-mix WAV on `CUES/Full Mix`.

Preview audio is preferred; the full mix is the fallback. If the audio file is missing, EXPO offers to run the preview-audio action. If the file exists but is not placed, EXPO offers to run Place cues. Existing video-preview MP4s are never overwritten or auto-incremented.

The selected version lane is set to play exclusively. Other CUES child tracks are muted temporarily. The `VIDEO` track is left unmuted so its dialogue audio is included; video items and video lanes are not modified. If the VIDEO track itself is muted, it is temporarily unmuted for the render. If the selected full mix or the Assembly master is multichannel, the user must confirm that a stereo fold-down has already been applied.

The native Video Preview region is aligned to whole frames before rendering. Alignment changes are confirmed and applied as one undoable operation; the region is not renamed with timecode.

**For pre-mix Bus Track STEMs**:
Pre-mix Bus Track STEMs are rendered directly from the selected tracks (not "via Master") with the channel count of the Master Channel. This is the Cue-project exception to the six-channel convention for mixed STEMs and Assembly full mixes.

**For full mixes rendered from Cue**:
A full mix rendered directly from a Cue project uses the Master track's channel count and is written to `05_Delivery` as a 24-bit PCM WAV. Multichannel masters are rendered as-is; no stereo-fold-down confirmation is required. The action follows the same EXPO Ruler Lane selection, frame alignment and no-overwrite rules as the other Cue renders. A Cue full mix and an Assembly full mix for the same cue/version are alternative deliverables and are not intended to co-exist in `05_Delivery`.

### Cue selection behavior
- Aborts if the EXPO lane has no regions, if regions cannot be unambiguously associated with cues in the project filename, or if multiple regions map to the same cue/output.
- In a multicue project, shows matched cues and missing-cue warnings in a ReaImGui checklist. Missing cues are skipped; selected matched cues can still be rendered.
- Treats leading-zero version variants (for example `v01` and `v1`) as the same version. Existing preview, pre-mix STEM, or full-mix files are never overwritten or silently incremented; a conflict aborts and asks the user to check the version index.