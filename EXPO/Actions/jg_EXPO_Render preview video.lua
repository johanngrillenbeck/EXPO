-- @description EXPO Render preview video
-- @author Johann Grillenbeck
-- @about
--   # EXPO: Render preview video
--   Renders MP4 video previews from the Assembly's Video Preview ruler lane.
-- @links
--   GitHub https://github.com/johanngrillenbeck/EXPO
-- @changelog
--   Added action.
-- @noindex

local r = reaper
local TITLE = "EXPO - Render preview video"
local MB_OK = 0
local MB_OKCANCEL = 1
local MB_RESULT_OK = 1
local RENDER_RESAMPLE_MODE = 10 -- r8brain free, set through SWS projrenderresample
local VIDEO_LANE = "EXPO (Video Preview)"
local VIDEO_TRACK = "VIDEO"
local CUES_TRACK = "CUES"
local PREVIEW_TRACK = "CUES/Preview"
local FULLMIX_TRACK = "CUES/Full Mix"
local NEW_PROJECT_TAB_COMMAND_ID = 40859
local CLOSE_PROJECT_TAB_COMMAND_ID = 40860

local VIDEO_PREVIEW_RENDER = {
	width = 1280,
	height = 720,
	videoBitrate = 8000,
	audioBitrate = 320,
}

local function loadGlobal(fileName)
	local source = debug.getinfo(1, "S").source:match("^@(.+)$") or ""
	local actionDir = source:match("^(.*)[/\\]") or ""
	local root = actionDir:match("^(.*)[/\\][^/\\]+$") or actionDir
	local path = root .. "/Global/" .. fileName
	local ok, module = pcall(dofile, path)
	if ok and type(module) == "table" then
		return module
	end
	r.ShowMessageBox("Failed to load " .. path .. "\n\n" .. tostring(module), TITLE, MB_OK)
	return nil
end

local H = loadGlobal("jg_EXPO_Helper.lua")
local Messages = loadGlobal("jg_EXPO_Messages.lua")
local Render = loadGlobal("jg_EXPO_Render.lua")
if not (H and Messages and Render) then
	return
end

local source = debug.getinfo(1, "S").source:match("^@(.+)$") or ""
local ACTION_DIR = source:match("^(.*)[/\\]") or ""

local function stop(message)
	r.ShowMessageBox(message, TITLE, MB_OK)
end

local function confirm(message)
	return r.ShowMessageBox(message, TITLE, MB_OKCANCEL) == MB_RESULT_OK
end

local function displayName(path)
	return tostring(path or ""):gsub("\\", "/"):match("([^/]+)$") or tostring(path or "")
end

local function cueKey(cue)
	return H.normalizePath(cue.cueId) .. "|" .. cue.normalizedVersion
end

local function regionLabel(region)
	return (region.name ~= "" and region.name or "<unnamed>")
		.. string.format(
			" (%.3f to %.3f seconds)",
			region.startPos,
			region.endPos
		)
end

local function runAction(fileName)
	local ok, err = pcall(dofile, ACTION_DIR .. "/" .. fileName)
	if not ok then
		return false, tostring(err)
	end
	return true
end

------------------------------------------------------------------------------
-- Temporary project tabs
------------------------------------------------------------------------------

local function getOpenProjects()
	local projects = {}
	local index = 0
	while true do
		local project, path = r.EnumProjects(index)
		if not project then
			break
		end
		table.insert(projects, { project = project, path = path or "" })
		index = index + 1
	end
	return projects
end

local function findOpenProject(path)
	local wanted = H.normalizePath(path)
	for _, entry in ipairs(getOpenProjects()) do
		if H.normalizePath(entry.path) == wanted then
			return entry.project
		end
	end
	return nil
end

---Opens a project for a dependency action and returns whether a temporary tab was created.
---@param path string
---@param callerProject ReaProject
---@return ReaProject|nil project, boolean created, string|nil error, table|nil originalProjects
local function openProjectForAction(path, callerProject)
	local existing = findOpenProject(path)
	if existing then
		r.SelectProjectInstance(existing)
		return existing, false
	end

	local originalProjects = {}
	for _, entry in ipairs(getOpenProjects()) do
		originalProjects[entry.project] = true
	end

	r.Main_OnCommand(NEW_PROJECT_TAB_COMMAND_ID, 0)
	local temporaryProject = r.EnumProjects(-1)
	if not temporaryProject or originalProjects[temporaryProject] then
		if callerProject then
			r.SelectProjectInstance(callerProject)
		end
		return nil, false, "Could not safely create a temporary project tab."
	end

	r.Main_openProject("noprompt:" .. path)
	local openedProject = findOpenProject(path)
	if not openedProject then
		while true do
			local temporary = nil
			for _, entry in ipairs(getOpenProjects()) do
				if
					not originalProjects[entry.project]
					and entry.project ~= callerProject
					and r.IsProjectDirty(entry.project) == 0
				then
					temporary = entry.project
					break
				end
			end
			if not temporary then
				break
			end
			r.SelectProjectInstance(temporary)
			r.Main_OnCommand(CLOSE_PROJECT_TAB_COMMAND_ID, 0)
		end
		if callerProject then
			r.SelectProjectInstance(callerProject)
		end
		return nil, false, "Could not open the project:\n" .. tostring(path)
	end

	r.SelectProjectInstance(openedProject)
	return openedProject, true, nil, originalProjects
end

---Closes temporary project tabs unless one contains unsaved changes.
---@param project ReaProject|nil
---@param created boolean
---@param callerProject ReaProject|nil
---@param originalProjects table<ReaProject, boolean>|nil
---@return boolean success, string|nil error
local function closeProjectForAction(project, created, callerProject, originalProjects)
	if created then
		while true do
			local temporaryProject = nil
			if originalProjects then
				for _, entry in ipairs(getOpenProjects()) do
					if not originalProjects[entry.project] and entry.project ~= callerProject then
						temporaryProject = entry.project
						break
					end
				end
			elseif project then
				temporaryProject = project
			end

			if not temporaryProject then
				break
			end
			if r.IsProjectDirty(temporaryProject) ~= 0 then
				r.SelectProjectInstance(temporaryProject)
				return false, "The temporary project was modified and has been left open. Save it before closing the tab."
			end

			r.SelectProjectInstance(temporaryProject)
			r.Main_OnCommand(CLOSE_PROJECT_TAB_COMMAND_ID, 0)

			local stillOpen = false
			for _, entry in ipairs(getOpenProjects()) do
				if entry.project == temporaryProject then
					stillOpen = true
					break
				end
			end
			if stillOpen then
				r.SelectProjectInstance(temporaryProject)
				return false, "REAPER did not close the temporary project tab."
			end
			if not originalProjects then
				break
			end
		end
	end
	if callerProject then
		r.SelectProjectInstance(callerProject)
	end
	return true
end

------------------------------------------------------------------------------
-- ReaImGui helpers
------------------------------------------------------------------------------

local IMGUI_REQUIRED = {
	"ImGui_CreateContext",
	"ImGui_Begin",
	"ImGui_End",
	"ImGui_Text",
	"ImGui_Checkbox",
	"ImGui_Button",
	"ImGui_SameLine",
	"ImGui_Separator",
}

local function ensureImgui()
	for _, functionName in ipairs(IMGUI_REQUIRED) do
		if type(r[functionName]) ~= "function" then
			stop(
				"ReaImGui is required for this action. Install or update ReaImGui, then run this action again."
			)
			return false
		end
	end
	return true
end

local function showChecklist(candidates, done)
	if not ensureImgui() then
		return
	end

	local ctx = r.ImGui_CreateContext("EXPO preview video cue selection")
	local selected = {}
	for _, candidate in ipairs(candidates) do
		selected[cueKey(candidate.cue)] = not candidate.outputExists
	end
	local finished = false
	local picked

	local function close(result)
		if finished then
			return
		end
		finished = true
		picked = result
	end

	local function statusText(candidate)
		local audio
		if candidate.audioAmbiguous then
			audio = "Multiple audio files"
		elseif candidate.audio then
			audio = candidate.audio.kind == "preview" and "Preview MP3" or "Full Mix"
		else
			audio = "Missing audio"
		end
		local placed = candidate.audio and (candidate.audio.placed and "placed" or "not placed") or "-"
		local video = candidate.videoDetected and "video OK" or "no video item"
		local output = candidate.outputExists and "MP4 exists" or "MP4 new"
		return audio .. ", " .. placed .. ", " .. video .. ", " .. output
	end

	local function frame()
		if finished then
			done(picked)
			return
		end
		local visible, open = r.ImGui_Begin(ctx, TITLE .. " - Select cues", true)
		if visible then
			r.ImGui_Text(ctx, "Select the cue video previews to render:")
			for _, candidate in ipairs(candidates) do
				local cue = candidate.cue
				local label = cue.cueId
					.. "_"
					.. cue.version
					.. "  |  "
					.. H.formatTimecode(candidate.region.startPos, false)
					.. " - "
					.. H.formatTimecode(candidate.region.endPos, false)
				r.ImGui_Text(ctx, label)
				r.ImGui_Text(ctx, "    " .. statusText(candidate))
				if not candidate.outputExists then
					local _, value = r.ImGui_Checkbox(ctx, "    Render##" .. cueKey(cue), selected[cueKey(cue)])
					selected[cueKey(cue)] = value
				end
			end
			if r.ImGui_Button(ctx, "Select all") then
				for _, candidate in ipairs(candidates) do
					if not candidate.outputExists then
						selected[cueKey(candidate.cue)] = true
					end
				end
			end
			r.ImGui_SameLine(ctx)
			if r.ImGui_Button(ctx, "Select none") then
				for _, candidate in ipairs(candidates) do
					selected[cueKey(candidate.cue)] = false
				end
			end
			r.ImGui_Separator(ctx)
			if r.ImGui_Button(ctx, "Render selected") then
				local result = {}
				for _, candidate in ipairs(candidates) do
					if not candidate.outputExists and selected[cueKey(candidate.cue)] then
						table.insert(result, candidate)
					end
				end
				close(result)
			end
			r.ImGui_SameLine(ctx)
			if r.ImGui_Button(ctx, "Cancel") then
				close(nil)
			end
		end
		r.ImGui_End(ctx)
		if not open and not finished then
			close(nil)
		end
		if finished then
			done(picked)
		else
			r.defer(frame)
		end
	end
	r.defer(frame)
end

local function waitForPredicate(description, predicate, done)
	if predicate() then
		done(true)
		return
	end
	if not ensureImgui() then
		done(false)
		return
	end

	local ctx = r.ImGui_CreateContext("EXPO preview video dependency wait")
	local finished = false
	local result = false

	local function close(value)
		if finished then
			return
		end
		finished = true
		result = value
	end

	local function frame()
		if finished then
			done(result)
			return
		end
		local visible, open = r.ImGui_Begin(ctx, TITLE .. " - Waiting", true)
		if visible then
			r.ImGui_Text(ctx, description)
			if r.ImGui_Button(ctx, "Cancel") then
				close(false)
			end
		end
		r.ImGui_End(ctx)
		if predicate() then
			close(true)
		end
		if not open and not finished then
			close(false)
		end
		if finished then
			done(result)
		else
			r.defer(frame)
		end
	end
	r.defer(frame)
end

------------------------------------------------------------------------------
-- Candidate inventory
------------------------------------------------------------------------------

local VIDEO_EXTENSIONS = {
	mp4 = true,
	mov = true,
	m4v = true,
	avi = true,
	mkv = true,
	webm = true,
	mxf = true,
	r3d = true,
	braw = true,
}

local function isVideoSource(source)
	if not source then
		return false
	end
	local sourceType = r.GetMediaSourceType(source)
	if type(sourceType) == "string" and sourceType:upper():find("VIDEO", 1, true) then
		return true
	end
	local path = r.GetMediaSourceFileName(source)
	local extension = type(path) == "string" and path:lower():match("%.([%a%d]+)$")
	return extension ~= nil and VIDEO_EXTENSIONS[extension] == true
end

local function hasVideoItemInRange(project, startPos, endPos)
	local track = H.getTrackByPath(VIDEO_TRACK)
	if not track then
		return false
	end
	for itemIndex = 0, r.CountTrackMediaItems(track) - 1 do
		local item = r.GetTrackMediaItem(track, itemIndex)
		local itemStart = r.GetMediaItemInfo_Value(item, "D_POSITION")
		local itemEnd = itemStart + r.GetMediaItemInfo_Value(item, "D_LENGTH")
		if itemEnd > startPos and itemStart < endPos then
			local take = r.GetActiveTake(item)
			local source = take and r.GetMediaItemTake_Source(take)
			if isVideoSource(source) then
				return true
			end
		end
	end
	return false
end

local function refreshCandidate(candidate, project, root, prefix)
	local cue = candidate.cue
	local outputFolder = root .. "/04_Previews"
	local deliveryFolder = root .. "/05_Delivery"

	candidate.stem = prefix .. "_" .. cue.cueId .. "_" .. cue.version .. "_preview"
	candidate.outputFileName = candidate.stem .. ".mp4"
	candidate.outputPath = outputFolder .. "/" .. candidate.outputFileName
	candidate.videoConflicts = H.findVideoPreviewConflicts(outputFolder, prefix, cue)
	candidate.outputExists = #candidate.videoConflicts > 0

	candidate.previewFiles = H.findPreviewVersionConflicts(outputFolder, prefix, cue)
	candidate.fullMixFiles = H.findFullMixVersionConflicts(deliveryFolder, prefix, cue)
	candidate.audioAmbiguous = #candidate.previewFiles > 1 or #candidate.fullMixFiles > 1

	local previewTrack = H.getTrackByPath(PREVIEW_TRACK)
	local fullMixTrack = H.getTrackByPath(FULLMIX_TRACK)

	local laneName = H.normalizeVersion(cue.version)

	local function describeAudio(path, kind, trackPath, track)
		if not path then
			return nil
		end
		local laneIndex = nil
		if track and math.floor(r.GetMediaTrackInfo_Value(track, "I_FREEMODE") or 0) == 2 then
			laneIndex = H.getVersionLaneIndex(track, laneName)
		end
		local items = track and H.findSourceItemsOnTrack(project, track, path) or {}
		local placedOnVersionLane = false
		if laneIndex then
			for _, item in ipairs(items) do
				local itemLane = math.floor(r.GetMediaItemInfo_Value(item, "I_FIXEDLANE") or -1)
				local itemStart = r.GetMediaItemInfo_Value(item, "D_POSITION")
				local itemEnd = itemStart + r.GetMediaItemInfo_Value(item, "D_LENGTH")
				local overlapsRegion =
					itemEnd > candidate.region.startPos and itemStart < candidate.region.endPos
				if itemLane == laneIndex and overlapsRegion then
					placedOnVersionLane = true
					break
				end
			end
		end
		return {
			path = path,
			kind = kind,
			trackPath = trackPath,
			track = track,
			items = items,
			placed = placedOnVersionLane,
			laneIndex = laneIndex,
		}
	end

	candidate.previewAudio = describeAudio(candidate.previewFiles[1], "preview", PREVIEW_TRACK, previewTrack)
	candidate.fullMixAudio = describeAudio(candidate.fullMixFiles[1], "fullmix", FULLMIX_TRACK, fullMixTrack)
	candidate.audio = candidate.previewAudio or candidate.fullMixAudio
	candidate.audioAlt = candidate.audio == candidate.previewAudio and candidate.fullMixAudio or candidate.previewAudio
	candidate.videoDetected = hasVideoItemInRange(project, candidate.region.startPos, candidate.region.endPos)
end

---Builds candidates from the Video Preview ruler lane, optionally limited to cue keys.
---@param project ReaProject
---@param root string
---@param prefix string
---@param cueFilter table<string, boolean>|nil
---@return table[]|nil candidates, string|nil error
local function buildCandidates(project, root, prefix, cueFilter)
	local regions = H.getRegionsOnRulerLane(VIDEO_LANE, project)
	local candidates, invalid, duplicates = {}, {}, {}
	local seen = {}

	for _, region in ipairs(regions) do
		local parsed = H.parseCueRegionName(region.name)
		if not parsed then
			table.insert(invalid, region)
		else
			local cue = {
				cueId = parsed.cueId,
				version = parsed.version,
				normalizedVersion = parsed.normalizedVersion,
			}
			local key = cueKey(cue)
			if cueFilter and not cueFilter[key] then
				-- This region belongs to a cue that is outside the current Cue project scope.
			elseif seen[key] then
				duplicates[key] = duplicates[key] or {}
				table.insert(duplicates[key], region)
			else
				seen[key] = true
				local candidate = { region = region, cue = cue }
				refreshCandidate(candidate, project, root, prefix)
				table.insert(candidates, candidate)
			end
		end
	end

	if #invalid > 0 then
		local lines = {}
		for _, region in ipairs(invalid) do
			table.insert(lines, "- " .. regionLabel(region))
		end
		return nil,
			"Every region on the "
				.. VIDEO_LANE
				.. " lane must be named <cueId>_<version>. Fix these regions before rendering:\n\n"
				.. table.concat(lines, "\n")
	end

	for _, regionsForCue in pairs(duplicates) do
		local lines = {}
		for _, region in ipairs(regionsForCue) do
			table.insert(lines, "- " .. regionLabel(region))
		end
		return nil,
			"Multiple regions on the "
				.. VIDEO_LANE
				.. " lane map to the same cue/version:\n\n"
				.. table.concat(lines, "\n")
	end

	return candidates
end

local function filterCues(cues)
	local filter = {}
	for _, cue in ipairs(cues) do
		filter[cueKey(cue)] = true
	end
	return filter
end

local function mapSelected(candidates, selectedKeys)
	local byKey, selected, missing = {}, {}, {}
	for _, candidate in ipairs(candidates) do
		byKey[cueKey(candidate.cue)] = candidate
	end
	for key in pairs(selectedKeys) do
		if byKey[key] then
			table.insert(selected, byKey[key])
		else
			table.insert(missing, key)
		end
	end
	table.sort(selected, function(a, b)
		return a.region.startPos < b.region.startPos
	end)
	return selected, missing
end

local function candidatesCoverCues(candidates, cues)
	local available = {}
	for _, candidate in ipairs(candidates) do
		available[cueKey(candidate.cue)] = true
	end
	for _, cue in ipairs(cues) do
		if not available[cueKey(cue)] then
			return false, cue
		end
	end
	return true
end

------------------------------------------------------------------------------
-- Dependency actions
------------------------------------------------------------------------------

local function previewFilesPresent(root, prefix, cue)
	return #H.findPreviewVersionConflicts(root .. "/04_Previews", prefix, cue) > 0
end

---Runs the preview-audio action for each Cue project that contains the requested cues.
---@param cues table[]
---@param ctx table
---@param callerProject ReaProject
---@param done fun(ok: boolean, error: string|nil)
local function runPreviewAudioForCues(cues, ctx, callerProject, done)
	local groups, order = {}, {}
	for _, cue in ipairs(cues) do
		local paths = H.findCueProjectForVersion(ctx.root, cue.cueId, cue.version)
		if #paths == 0 then
			done(false, "Could not find a Cue project for " .. cue.cueId .. "_" .. cue.version .. " in 03_Cues.")
			return
		end
		if #paths > 1 then
			local names = {}
			for _, path in ipairs(paths) do
				table.insert(names, displayName(path))
			end
			done(
				false,
				"Multiple Cue projects contain "
					.. cue.cueId
					.. "_"
					.. cue.version
					.. ":\n\n"
					.. table.concat(names, "\n")
					.. "\n\nResolve the duplicate Cue projects before rendering."
			)
			return
		end
		local path = paths[1]
		if not groups[path] then
			groups[path] = { path = path, cues = {} }
			table.insert(order, groups[path])
		end
		table.insert(groups[path].cues, cue)
	end

	local groupIndex = 1

	local function allFilesPresent(group)
		for _, cue in ipairs(group.cues) do
			if not previewFilesPresent(ctx.root, ctx.prefix, cue) then
				return false
			end
		end
		return true
	end

	local function processNextGroup()
		if groupIndex > #order then
			done(true)
			return
		end

		local group = order[groupIndex]
		groupIndex = groupIndex + 1

		local project, created, openError, originalProjects =
			openProjectForAction(group.path, callerProject)
		if not project then
			done(false, openError)
			return
		end

		local actionOk, actionError = runAction("jg_EXPO_Render preview audio.lua")
		if not actionOk then
			closeProjectForAction(project, created, callerProject, originalProjects)
			done(false, "The preview audio action failed:\n\n" .. tostring(actionError))
			return
		end

		local function finishGroup()
			local closeOk, closeError = closeProjectForAction(
				project,
				created,
				callerProject,
				originalProjects
			)
			if not closeOk then
				done(false, closeError)
				return
			end
			if not allFilesPresent(group) then
				local missing = {}
				for _, cue in ipairs(group.cues) do
					if not previewFilesPresent(ctx.root, ctx.prefix, cue) then
						table.insert(missing, cue.cueId .. "_" .. cue.version)
					end
				end
				done(false, "Preview audio was not created for:\n\n" .. table.concat(missing, "\n"))
				return
			end
			processNextGroup()
		end

		if allFilesPresent(group) then
			finishGroup()
		else
			waitForPredicate(
				"Waiting for the preview audio render to finish.\n\nFinish or cancel the preview audio action, then continue here.",
				function()
					return allFilesPresent(group)
				end,
				function(ok)
					if not ok then
						closeProjectForAction(project, created, callerProject, originalProjects)
						done(false, "Cancelled while waiting for the preview audio render.")
						return
					end
					finishGroup()
				end
			)
		end
	end

	processNextGroup()
end

---Resolves missing audio files and placement for the selected candidates.
---@param selectedKeys table<string, boolean>
---@param ctx table
---@param done fun(candidates: table[]|nil, error: string|nil)
local function resolveSelectedDependencies(selectedKeys, ctx, done)
	local promptedRender = false
	local promptedPlace = false

	local function evaluate()
		local candidates, buildError = buildCandidates(
			ctx.assemblyProject,
			ctx.root,
			ctx.prefix,
			ctx.startedFrom == "Cue" and ctx.cueFilter or nil
		)
		if not candidates then
			done(nil, buildError)
			return
		end

		local selected, missing = mapSelected(candidates, selectedKeys)
		if #missing > 0 then
			done(nil, "One or more selected video-preview regions no longer exist. Run Place cues or refresh the regions, then try again.")
			return
		end

		for _, candidate in ipairs(selected) do
			if candidate.outputExists then
				local names = {}
				for _, path in ipairs(candidate.videoConflicts) do
					table.insert(names, displayName(path))
				end
				done(
					nil,
					"Video preview already exists for "
						.. candidate.cue.cueId
						.. "_"
						.. candidate.cue.version
						.. ":\n\n"
						.. table.concat(names, "\n")
						.. "\n\nEXPO will not overwrite or increment versioned files. Save the Cue/Assembly with a new version or delete the existing MP4 manually."
				)
				return
			end
			if candidate.audioAmbiguous then
				done(
					nil,
					"Multiple audio files match "
						.. candidate.cue.cueId
						.. "_"
						.. candidate.cue.version
						.. ". Keep only one preview MP3 and one full-mix WAV for that version, then try again."
				)
				return
			end
		end

		local missingAudio, missingAudioLabels = {}, {}
		for _, candidate in ipairs(selected) do
			if not candidate.audio then
				table.insert(missingAudio, candidate.cue)
				table.insert(missingAudioLabels, candidate.cue.cueId .. "_" .. candidate.cue.version)
			end
		end

		if #missingAudio > 0 then
			if promptedRender then
				done(
					nil,
					"Preview audio is still missing for:\n\n" .. table.concat(missingAudioLabels, "\n")
				)
				return
			end
			if
				not confirm(
					"Preview audio is missing for:\n\n"
						.. table.concat(missingAudioLabels, "\n")
						.. "\n\nRender preview audio now?"
				)
			then
				done(nil, "Preview audio is required before rendering a video preview:\n\n" .. table.concat(missingAudioLabels, "\n"))
				return
			end
			promptedRender = true
			runPreviewAudioForCues(missingAudio, ctx, ctx.assemblyProject, function(ok, errorMessage)
				if not ok then
					done(nil, errorMessage)
					return
				end
				evaluate()
			end)
			return
		end

		local notPlaced, notPlacedLabels = {}, {}
		for _, candidate in ipairs(selected) do
			if not candidate.audio.placed or not candidate.audio.laneIndex then
				table.insert(notPlaced, candidate)
				table.insert(notPlacedLabels, candidate.cue.cueId .. "_" .. candidate.cue.version)
			end
		end

		if #notPlaced > 0 then
			if promptedPlace then
				done(
					nil,
					"Audio is still not placed in the Assembly for:\n\n" .. table.concat(notPlacedLabels, "\n")
				)
				return
			end
			if
				confirm(
					"Audio exists in the EXPO folder tree but is not placed in the Assembly for:\n\n"
						.. table.concat(notPlacedLabels, "\n")
						.. "\n\nRun Place cues now?"
				)
			then
				promptedPlace = true
				local ok, errorMessage = runAction("jg_EXPO_Place cues.lua")
				if not ok then
					done(nil, "Place cues failed:\n\n" .. tostring(errorMessage))
					return
				end
				evaluate()
				return
			end

			local unresolved = {}
			for _, candidate in ipairs(notPlaced) do
				local alternate = candidate.audioAlt
				if alternate and alternate.placed and alternate.laneIndex then
					candidate.audio = alternate
				else
					table.insert(unresolved, candidate.cue.cueId .. "_" .. candidate.cue.version)
				end
			end
			if #unresolved > 0 then
				done(
					nil,
					"Audio is not placed in the Assembly for:\n\n" .. table.concat(unresolved, "\n")
				)
				return
			end
			promptedPlace = true
		end

		done(selected)
	end

	evaluate()
end

------------------------------------------------------------------------------
-- Rendering
------------------------------------------------------------------------------

local function getCuesChildren(project, cuesTrack)
	local children = {}
	for trackIndex = 0, r.CountTracks(project) - 1 do
		local track = r.GetTrack(project, trackIndex)
		if r.GetParentTrack(track) == cuesTrack then
			table.insert(children, track)
		end
	end
	return children
end

local function snapshotTrackState(project, videoTrack, cuesTrack)
	local state = {
		active = true,
		project = project,
		videoTrack = videoTrack,
		videoMute = r.GetMediaTrackInfo_Value(videoTrack, "B_MUTE"),
		cuesTrack = cuesTrack,
		cuesMute = r.GetMediaTrackInfo_Value(cuesTrack, "B_MUTE"),
		children = {},
		solos = {},
	}
	for trackIndex = 0, r.CountTracks(project) - 1 do
		local track = r.GetTrack(project, trackIndex)
		table.insert(state.solos, {
			track = track,
			solo = r.GetMediaTrackInfo_Value(track, "I_SOLO"),
		})
	end
	for _, track in ipairs(getCuesChildren(project, cuesTrack)) do
		table.insert(state.children, {
			track = track,
			mute = r.GetMediaTrackInfo_Value(track, "B_MUTE"),
			lanes = H.getLanePlayState(track),
		})
	end
	return state
end

local function applyIsolation(state, candidate)
	if not candidate.audio or not candidate.audio.track then
		return false, "The selected audio track is unavailable."
	end

	for _, entry in ipairs(state.solos) do
		if entry.solo ~= 0 then
			r.SetMediaTrackInfo_Value(entry.track, "I_SOLO", 0)
		end
	end

	r.SetMediaTrackInfo_Value(state.videoTrack, "B_MUTE", 0)
	r.SetMediaTrackInfo_Value(state.cuesTrack, "B_MUTE", 0)

	local targetTrack = candidate.audio.track
	local targetFound = false
	for _, child in ipairs(state.children) do
		if child.track == targetTrack then
			targetFound = true
			r.SetMediaTrackInfo_Value(child.track, "B_MUTE", 0)
		else
			r.SetMediaTrackInfo_Value(child.track, "B_MUTE", 1)
		end
	end
	if not targetFound then
		return false, "The selected audio track is not a direct child of the CUES folder."
	end

	local laneOk, laneError = H.setLanePlayExclusive(targetTrack, candidate.audio.laneIndex)
	r.UpdateTimeline()
	return laneOk, laneError
end

local function restoreTrackState(state)
	if not state or not state.active then
		return true
	end
	local errors = {}
	for _, entry in ipairs(state.solos) do
		r.SetMediaTrackInfo_Value(entry.track, "I_SOLO", entry.solo)
	end
	r.SetMediaTrackInfo_Value(state.videoTrack, "B_MUTE", state.videoMute)
	r.SetMediaTrackInfo_Value(state.cuesTrack, "B_MUTE", state.cuesMute)
	for _, child in ipairs(state.children) do
		r.SetMediaTrackInfo_Value(child.track, "B_MUTE", child.mute)
		local laneOk, laneError = H.restoreLanePlayState(child.track, child.lanes)
		if not laneOk then
			table.insert(errors, laneError)
		end
	end
	r.UpdateTimeline()
	if #errors == 0 then
		state.active = false
		return true
	end
	return false, table.concat(errors, "\n")
end

local function configureVideoRender(project, candidate, renderString, outputFolder)
	local numbers = {
		RENDER_SETTINGS = 0, -- master mix
		RENDER_BOUNDSFLAG = 0, -- custom start/end bounds
		RENDER_CHANNELS = 2,
		RENDER_SRATE = 48000,
		RENDER_STARTPOS = candidate.alignedStart,
		RENDER_ENDPOS = candidate.alignedEnd,
		RENDER_TAILFLAG = 0,
		RENDER_TAILMS = 0,
		RENDER_ADDTOPROJ = 0, -- do not add to project and do not skip likely-silent video renders
		RENDER_DITHER = 0,
		RENDER_NORMALIZE = 0,
	}
	local strings = {
		RENDER_FILE = outputFolder:gsub("[/\\]+$", ""),
		RENDER_PATTERN = candidate.stem,
		RENDER_FORMAT = renderString,
		RENDER_FORMAT2 = "",
	}
	return Render.applyNativeRenderSettings(project, numbers, strings)
end

local function verifyVideoRenderState(project, candidate, outputFolder, renderString)
	local activeProject = r.EnumProjects(-1)
	if activeProject ~= project then
		return false, "The active project changed before rendering."
	end

	local expectedNumbers = {
		RENDER_SETTINGS = 0,
		RENDER_BOUNDSFLAG = 0,
		RENDER_CHANNELS = 2,
		RENDER_SRATE = 48000,
		RENDER_STARTPOS = candidate.alignedStart,
		RENDER_ENDPOS = candidate.alignedEnd,
		RENDER_TAILFLAG = 0,
		RENDER_TAILMS = 0,
		RENDER_ADDTOPROJ = 0,
		RENDER_DITHER = 0,
		RENDER_NORMALIZE = 0,
	}
	for key, expected in pairs(expectedNumbers) do
		local actual = r.GetSetProjectInfo(project, key, 0, false)
		if type(actual) ~= "number" or math.abs(actual - expected) > 1e-7 then
			return false, key .. " is " .. tostring(actual) .. "; expected " .. tostring(expected) .. "."
		end
	end

	local expectedStrings = {
		RENDER_FILE = outputFolder:gsub("[/\\]+$", ""),
		RENDER_PATTERN = candidate.stem,
		RENDER_FORMAT = renderString,
		RENDER_FORMAT2 = "",
	}
	for key, expected in pairs(expectedStrings) do
		local _, actual = r.GetSetProjectInfo_String(project, key, "", false)
		if actual ~= expected then
			return false,
				key .. " was not retained: expected '" .. expected .. "', found '" .. tostring(actual) .. "'."
		end
	end

	local _, targets = r.GetSetProjectInfo_String(project, "RENDER_TARGETS", "", false)
	local expectedTarget = H.normalizePath(candidate.outputPath)
	local found = false
	for target in tostring(targets or ""):gmatch("[^;]+") do
		target = target:gsub("^%s+", ""):gsub("%s+$", "")
		if H.normalizePath(target) == expectedTarget then
			found = true
			break
		end
	end
	if not found then
		return false,
			"REAPER's render target is not the expected MP4 path:\n\nExpected:\n"
				.. candidate.outputPath
				.. "\n\nReported targets:\n"
				.. tostring(targets)
	end
	return true
end

local function confirmRegionAlignment(selected, frameRate)
	local edits, changed = {}, {}
	for _, candidate in ipairs(selected) do
		candidate.alignedStart, candidate.alignedEnd, candidate.alignmentChanged =
			H.alignRegionToFrames(candidate.region.startPos, candidate.region.endPos, frameRate)
		if candidate.alignedEnd <= candidate.alignedStart then
			return false, "Frame alignment would make this region empty or invalid:\n\n" .. regionLabel(candidate.region)
		end
		if candidate.alignmentChanged then
			table.insert(edits, {
				region = candidate.region,
				startPos = candidate.alignedStart,
				endPos = candidate.alignedEnd,
			})
			table.insert(changed, candidate)
		end
	end
	if #edits == 0 then
		return true
	end

	local summary = {
		"Apply the following frame-aligned Video Preview region bounds before rendering? This is one undoable operation and will remain even if a render is cancelled or fails.",
	}
	for _, candidate in ipairs(changed) do
		table.insert(
			summary,
			string.format(
				"\n- %s\n  %.6f–%.6f → %.6f–%.6f seconds",
				regionLabel(candidate.region),
				candidate.region.startPos,
				candidate.region.endPos,
				candidate.alignedStart,
				candidate.alignedEnd
			)
		)
	end
	if not confirm(table.concat(summary)) then
		return false, "Cancelled before applying frame-aligned region bounds."
	end

	local ok, errorMessage = H.applyRegionEdits(edits, "EXPO: Align preview video regions")
	if not ok then
		return false, "Could not apply the confirmed region edits.\n\n" .. tostring(errorMessage)
	end
	for _, candidate in ipairs(changed) do
		candidate.region.startPos = candidate.alignedStart
		candidate.region.endPos = candidate.alignedEnd
	end
	return true
end

local function confirmMultichannel(selected)
	local multichannel = {}
	for _, candidate in ipairs(selected) do
		if candidate.audio.kind == "fullmix" then
			local channels = H.getMediaFileChannelCount(candidate.audio.path) or 0
			if channels > 2 then
				table.insert(
					multichannel,
					candidate.cue.cueId .. "_" .. candidate.cue.version .. " (" .. tostring(channels) .. " channels)"
				)
			end
		end
	end

	local master = r.GetMasterTrack(0)
	local masterChannels = math.floor(r.GetMediaTrackInfo_Value(master, "I_NCHAN") or 0)
	local masterIsMultichannel = masterChannels > 2
	if masterIsMultichannel and #multichannel == 0 then
		table.insert(multichannel, "Master track (" .. tostring(masterChannels) .. " channels)")
	end

	if #multichannel == 0 then
		return true
	end

	if
		confirm(
			"The video preview is rendered as stereo, but the following source is multichannel:\n\n"
				.. table.concat(multichannel, "\n")
				.. "\n\nHas a stereo fold-down already been applied? Continue only if the mix is ready to render as stereo."
		)
	then
		return true
	end

	if masterIsMultichannel then
		return false, "A stereo fold-down was not confirmed for the multichannel Master track."
	end

	local unresolved = {}
	for _, candidate in ipairs(selected) do
		if candidate.audio.kind == "fullmix" then
			local alternate = candidate.previewAudio
			if alternate and alternate.placed and alternate.laneIndex then
				candidate.audio = alternate
			else
				table.insert(unresolved, candidate.cue.cueId .. "_" .. candidate.cue.version)
			end
		end
	end
	if #unresolved > 0 then
		return false, "A stereo fold-down was not confirmed for:\n\n" .. table.concat(unresolved, "\n")
	end
	return true
end

local function renderSelected(selected, ctx, ultraschallApi)
	local videoTrack = H.getTrackByPath(VIDEO_TRACK)
	local cuesTrack = H.getTrackByPath(CUES_TRACK)
	if not videoTrack or not cuesTrack then
		stop("The Assembly is missing its VIDEO or CUES track.")
		return
	end

	local frameRate = r.TimeMap_curFrameRate(ctx.assemblyProject)
	local videoRenderString, renderError, encoder = Render.createVideoRenderString(ultraschallApi, {
		width = VIDEO_PREVIEW_RENDER.width,
		height = VIDEO_PREVIEW_RENDER.height,
		fps = frameRate,
		videoBitrate = VIDEO_PREVIEW_RENDER.videoBitrate,
		audioBitrate = VIDEO_PREVIEW_RENDER.audioBitrate,
	})
	if not videoRenderString then
		stop(renderError)
		return
	end

	local multichannelOk, multichannelError = confirmMultichannel(selected)
	if not multichannelOk then
		stop(multichannelError)
		return
	end

	local alignmentOk, alignmentError = confirmRegionAlignment(selected, frameRate)
	if not alignmentOk then
		stop(alignmentError)
		return
	end

	local outputFolder = ctx.root .. "/04_Previews"
	local renderSettingsState, settingsError = Render.snapshotNativeRenderSettings(ctx.assemblyProject)
	if not renderSettingsState then
		stop("Could not snapshot the current REAPER render settings. No render was started.\n\n" .. tostring(settingsError))
		return
	end

	local trackState = snapshotTrackState(ctx.assemblyProject, videoTrack, cuesTrack)
	local restoreRegistered = false
	r.atexit(function()
		if not restoreRegistered then
			restoreTrackState(trackState)
			Render.restoreNativeRenderSettings(renderSettingsState)
		end
	end)

	local rendered, failed, unexpected = {}, {}, {}
	local ok, errorMessage = xpcall(function()
		for _, candidate in ipairs(selected) do
			local isolationOk, isolationError = applyIsolation(trackState, candidate)
			if not isolationOk then
				error(candidate.outputFileName .. "\n  " .. tostring(isolationError))
			end

			local configured, configureError =
				configureVideoRender(ctx.assemblyProject, candidate, videoRenderString, outputFolder)
			if not configured then
				error(candidate.outputFileName .. "\n  " .. tostring(configureError))
			end

			local verified, verifyError =
				verifyVideoRenderState(ctx.assemblyProject, candidate, outputFolder, videoRenderString)
			if not verified then
				error("Not rendering because the pre-render state is unexpected.\n\n" .. tostring(verifyError))
			end

			local resampleOk, resampleError = Render.setRenderResampleMode(RENDER_RESAMPLE_MODE)
			if not resampleOk then
				error(candidate.outputFileName .. "\n  " .. tostring(resampleError))
			end

			local filesBefore = Render.snapshotDirectoryFiles(outputFolder)
			local renderOk, renderActionError = pcall(r.Main_OnCommand, Render.NATIVE_RENDER_ACTION_ID, 0)
			if not renderOk then
				error("REAPER's native render action failed: " .. tostring(renderActionError))
			end

			local newMp4Files = Render.collectNewFiles(outputFolder, filesBefore, "mp4")
			local expectedKey = H.normalizePath(candidate.outputFileName)
			local expectedCreated = false
			for _, path in ipairs(newMp4Files) do
				local fileName = path:gsub("\\", "/"):match("([^/]+)$") or path
				if H.normalizePath(fileName) == expectedKey then
					expectedCreated = true
					table.insert(rendered, fileName)
				else
					table.insert(unexpected, fileName)
				end
			end
			if not expectedCreated then
				error(
					"The exact expected video preview was not created (the render may have been cancelled):\n"
						.. candidate.outputFileName
				)
			end
			if #unexpected > 0 then
				error("REAPER created unexpected or incremented MP4 files:\n" .. table.concat(unexpected, "\n"))
			end
		end
	end, debug.traceback)

	restoreRegistered = true
	local restoreOk, restoreError = restoreTrackState(trackState)
	local settingsOk, settingsRestoreError = Render.restoreNativeRenderSettings(renderSettingsState, restoreOk)

	if not ok then
		table.insert(failed, tostring(errorMessage))
	end
	if not restoreOk then
		table.insert(failed, "Could not restore temporary track mute and lane state:\n" .. tostring(restoreError))
	end
	if not settingsOk then
		table.insert(failed, "Could not restore the original REAPER render settings:\n" .. tostring(settingsRestoreError))
	end

	local summary = {}
	if #failed > 0 then
		table.insert(
			summary,
			"Rendering stopped after an error. Confirmed region edits and completed renders have been kept."
		)
	end
	if #rendered > 0 then
		table.insert(summary, "Rendered video previews:\n" .. table.concat(rendered, "\n"))
	else
		table.insert(summary, "No video previews were rendered.")
	end
	if #unexpected > 0 then
		table.insert(summary, "Unexpected files:\n" .. table.concat(unexpected, "\n"))
	end
	if #failed > 0 then
		table.insert(summary, "Errors:\n" .. table.concat(failed, "\n\n"))
	end
	if encoder == "qtmovmp4" then
		table.insert(summary, "Note: the Windows Media (WMF) encoder was unavailable, so the QT/MOV/MP4 encoder was used.")
	end
	stop(table.concat(summary, "\n\n"))
end

------------------------------------------------------------------------------
-- Entry flows
------------------------------------------------------------------------------

local function finishFlow(ctx)
	if not ctx then
		return
	end
	if ctx.assemblyCreated and ctx.assemblyProject then
		local ok, errorMessage = closeProjectForAction(
			ctx.assemblyProject,
			true,
			ctx.originalProject,
			ctx.assemblyOriginalProjects
		)
		if not ok then
			stop(errorMessage)
		end
	elseif ctx.originalProject then
		r.SelectProjectInstance(ctx.originalProject)
	end
end

local function runFromAssembly()
	local valid, report = H.validateAssembly()
	if not valid then
		local manual, fixable = Messages.collectIssues(report)
		local detail = Messages.buildIssueText(manual, fixable)
		if detail == "" then
			detail = "The current project does not pass EXPO Assembly validation."
		end
		stop(detail)
		return
	end

	local project, projectPath = r.EnumProjects(-1)
	local root = H.getExpoRoot(projectPath)
	if not root then
		stop("Could not determine the EXPO project root from the Assembly path.")
		return
	end

	local ctx = {
		startedFrom = "Assembly",
		originalProject = project,
		originalPath = projectPath,
		root = root,
		prefix = report.prefix,
		assemblyProject = project,
		assemblyCreated = false,
	}
	local ultraschallApi = select(1, Render.loadUltraschall({}))
	if not ultraschallApi then
		stop("Ultraschall API could not be loaded. Install it via ReaPack or check the installation, then run this action again.")
		return
	end

	local candidates, buildError = buildCandidates(project, root, report.prefix, nil)
	if not candidates then
		stop(buildError)
		return
	end
	if #candidates == 0 then
		stop(
			"No regions were found on the "
				.. VIDEO_LANE
				.. " lane. Run Place cues first or create a region named <cueId>_<version>."
		)
		return
	end

	showChecklist(candidates, function(selected)
		if not selected or #selected == 0 then
			return
		end
		local selectedKeys = {}
		for _, candidate in ipairs(selected) do
			selectedKeys[cueKey(candidate.cue)] = true
		end
		resolveSelectedDependencies(selectedKeys, ctx, function(resolved, dependencyError)
			if not resolved then
				stop(dependencyError)
				return
			end
			renderSelected(resolved, ctx, ultraschallApi)
		end)
	end)
end

local function runFromCue()
	local report = H.cueRenderPreflight(Messages, TITLE)
	if not report then
		return
	end

	local parsed, parseError = H.cueOrMulticue()
	if not parsed then
		stop("Could not parse the Cue project filename.\n\n" .. tostring(parseError))
		return
	end

	local project, projectPath = r.EnumProjects(-1)
	local root = H.getExpoRoot(projectPath)
	if not root then
		stop("Could not determine the EXPO project root from the Cue path.")
		return
	end

	local assemblyPath = root .. "/02_Assembly/" .. parsed.prefix .. "_Assembly.rpp"
	if not r.file_exists(assemblyPath) then
		stop("The paired Assembly project is missing:\n" .. assemblyPath)
		return
	end

	local ultraschallApi = select(1, Render.loadUltraschall({}))
	if not ultraschallApi then
		stop("Ultraschall API could not be loaded. Install it via ReaPack or check the installation, then run this action again.")
		return
	end
	local ctx = {
		startedFrom = "Cue",
		originalProject = project,
		originalPath = projectPath,
		root = root,
		prefix = parsed.prefix,
		assemblyPath = assemblyPath,
		assemblyProject = nil,
		assemblyCreated = false,
		cueFilter = filterCues(parsed.cues),
	}

	local function openAssembly(done)
		local openedProject, created, openError, originalProjects =
			openProjectForAction(assemblyPath, ctx.originalProject)
		if not openedProject then
			done(false, openError)
			return
		end
		ctx.assemblyProject = openedProject
		ctx.assemblyCreated = created
		ctx.assemblyOriginalProjects = originalProjects
		local valid, assemblyReport = H.validateAssembly()
		if not valid then
			local manual, fixable = Messages.collectIssues(assemblyReport)
			local detail = Messages.buildIssueText(manual, fixable)
			if detail == "" then
				detail = "The paired Assembly project does not pass EXPO Assembly validation."
			end
			done(false, detail)
			return
		end
		done(true)
	end

	local function afterAudio()
		openAssembly(function(assemblyOk, assemblyError)
			if not assemblyOk then
				stop(assemblyError)
				finishFlow(ctx)
				return
			end

			local candidates, buildError = buildCandidates(
				ctx.assemblyProject,
				ctx.root,
				ctx.prefix,
				ctx.cueFilter
			)
			if not candidates then
				stop(buildError)
				finishFlow(ctx)
				return
			end

			local covered, missingCue = candidatesCoverCues(candidates, parsed.cues)
			if not covered then
				if
					not confirm(
						"No Video Preview region was found for "
							.. missingCue.cueId
							.. "_"
							.. missingCue.version
							.. ".\n\nRun Place cues now to create/update the region?"
					)
				then
					stop("The Cue project has no matching Video Preview region. Run Place cues and try again.")
					finishFlow(ctx)
					return
				end
				local placeOk, placeError = runAction("jg_EXPO_Place cues.lua")
				if not placeOk then
					stop("Place cues failed:\n\n" .. tostring(placeError))
					finishFlow(ctx)
					return
				end
				candidates, buildError = buildCandidates(
					ctx.assemblyProject,
					ctx.root,
					ctx.prefix,
					ctx.cueFilter
				)
				if not candidates then
					stop(buildError)
					finishFlow(ctx)
					return
				end
				covered, missingCue = candidatesCoverCues(candidates, parsed.cues)
				if not covered then
					stop(
						"Place cues did not create a Video Preview region for "
							.. missingCue.cueId
							.. "_"
							.. missingCue.version
							.. "."
					)
					finishFlow(ctx)
					return
				end
			end

			showChecklist(candidates, function(selected)
				if not selected or #selected == 0 then
					finishFlow(ctx)
					return
				end
				local selectedKeys = {}
				for _, candidate in ipairs(selected) do
					selectedKeys[cueKey(candidate.cue)] = true
				end
				resolveSelectedDependencies(selectedKeys, ctx, function(resolved, dependencyError)
					if not resolved then
						stop(dependencyError)
						finishFlow(ctx)
						return
					end
					renderSelected(resolved, ctx, ultraschallApi)
					finishFlow(ctx)
				end)
			end)
		end)
	end

	local missingAudio, missingLabels = {}, {}
	for _, cue in ipairs(parsed.cues) do
		local hasPreview = previewFilesPresent(root, parsed.prefix, cue)
		local hasFullMix = #H.findFullMixVersionConflicts(root .. "/05_Delivery", parsed.prefix, cue) > 0
		if not hasPreview and not hasFullMix then
			table.insert(missingAudio, cue)
			table.insert(missingLabels, cue.cueId .. "_" .. cue.version)
		end
	end

	if #missingAudio > 0 then
		if
			not confirm(
				"Preview audio is missing for:\n\n"
					.. table.concat(missingLabels, "\n")
					.. "\n\nRender preview audio now?"
			)
		then
			stop("Preview audio is required before rendering a video preview:\n\n" .. table.concat(missingLabels, "\n"))
			return
		end
		runPreviewAudioForCues(missingAudio, ctx, ctx.originalProject, function(ok, errorMessage)
			if not ok then
				stop(errorMessage)
				return
			end
			afterAudio()
		end)
	else
		afterAudio()
	end
end

local function main()
	local project, projectPath = r.EnumProjects(-1)
	if not project or not projectPath or projectPath == "" then
		stop("Save the current project before rendering a video preview.")
		return
	end

	local normalizedPath = projectPath:gsub("\\", "/")
	local projectFolder = normalizedPath:match("^.*/([^/]+)/[^/]+$")
	if projectFolder == "02_Assembly" then
		runFromAssembly()
	elseif projectFolder == "03_Cues" then
		runFromCue()
	else
		stop("Run this action from an EXPO Assembly project in 02_Assembly or a Cue project in 03_Cues.")
	end
end

main()
