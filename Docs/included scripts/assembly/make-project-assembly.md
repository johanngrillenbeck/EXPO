---
title: Make project ASSEMBLY
layout: default
nav-order: 1
parent: Assembly Scripts
---

# Make project Assembly

| Info and Status         |          |
| ----------------------- | -------- |
| To be executed from     | Assembly |
| Release version roadmap | v1       |
| Implemented             | ✅        |

Validates the current project against the EXPO Assembly project requirements and repairs fixable project-level issues. Requires SWS for project settings and render resample mode.

**Project settings:**
1. Sets the project sample rate to 48000 Hz.
2. Sets the project start measure to 1.
3. Sets the project BPM to 120.
4. Sets the render resample mode to r8brain free.
5. Asks for confirmation before setting the project start time to `00:59:56:00` (4 seconds before `01:00:00:00`). Choosing No keeps the current start time, which is useful when the project is already aligned to a timecode that does not start at the first hour.

**Checks and repairs:**
1. The project is saved inside the `02_Assembly` folder with a `[prefix]_Assembly.rpp` filename.
2. The EXPO project folder tree exists.
3. The `VIDEO`, `CUES`, `CUES/Preview` and `CUES/Full Mix` tracks exist; missing tracks are created.
4. The `EXPO (Video Preview)` and `EXPO (Final Audio)` ruler lanes exist with the `Time` timebase; missing or incorrectly configured lanes are repaired.
5. The project timebase is `Time`.
6. The current project framerate is displayed for reference.

Path, folder-tree and filename issues that cannot be fixed automatically must be resolved manually.
