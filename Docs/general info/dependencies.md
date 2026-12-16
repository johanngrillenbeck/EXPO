---
title: Dependencies
layout: default
nav_order: 90
---

# Dependencies

## ReaImGui

[ReaImGui](https://codeberg.org/cfillion/reaimgui) is distributed via ReaPack through the default ReaTeam Extensions repository.

##  Ultraschall API
[The Ultraschall API](https://mespotin.uber.space/Ultraschall/US_Api_Functions.html) is used by the pre-mix STEM and full-mix-from-Cue actions to build REAPER's encoded WAV render-format string, and by the video-preview action to build the MPEG-4/H.264/AAC video render-format string. Render source, bounds, channels, sample rate, output paths, and render execution are configured through REAPER's native project API. Other actions may still have separate Ultraschall dependencies.