-- @description EXPO Helper
-- @author Johann Grillenbeck
-- @about
--   # EXPO Helper
--   Common functions to avoid duplication across EXPO scripts.
-- @links
--   GitHub https://github.com/johanngrillenbeck/EXPO
-- @changelog
--   Added script.
-- @noindex

local r = reaper

local H = {}

-------------------------------------------------------------------------------
-- EXPO v1 project spec
-------------------------------------------------------------------------------

local expoTree = {
	{ name = "01_Footage" },
	{ name = "02_Assembly" },
	{
		name = "03_Cues",
		children = {
			{ name = "03-01_Exports" },
			{ name = "03-02_SWS-Snapshots" },
		},
	},
	{ name = "04_Previews" },
	{ name = "05_Delivery" },
}

local expoProjectFolders = {
	["02_Assembly"] = true,
	["03_Cues"] = true,
}

-- For Assembly Projects:

local expoMinimumTracksAssembly = {
	{ name = "VIDEO" },
	{
		name = "CUES",
		children = {
			{ name = "Preview" },
			{ name = "Full Mix" },
		},
	},
}
local expoMinimumRulerLanesAssembly = {
	{ name = "EXPO (Video Preview)", timebase = "time" },
	{ name = "EXPO (Final Audio)", timebase = "time" },
}

-- For Cue Projects:

local expoMinimumTracksCue = {} -- currently none!
local expoMinimumRulerLanesCue = {
	{ name = "EXPO", timebase = "time" },
}

-------------------------------------------------------------------------------
-- EXPO v1 project validation report
-------------------------------------------------------------------------------

---@class ExpoReport
---@field valid boolean Overall validation status
---@field projectType "Assembly"|"Cue" The detected or expected project type
---@field prefix string|nil Project prefix (e.g. "TF")
---@field validExpoTree boolean|nil
---@field validProjectFolder boolean|nil
---@field validFileName boolean|nil
---@field missingFolders string[]
---@field missingTracks string[]
---@field missingRulerLanes string[]
---@field wrongTimebaseRulerLanes string[] Prescribed lanes that exist but are not on timebase "time"
---@field validTimebase boolean|nil Assembly-only: project timebase is "time"
---@field projectTimebase number|nil Assembly-only raw PROJECT_TIMEBASE (0=time, 1=beats pos/len/rate, 2=beats pos only)
---@field projectSampleRate number|nil
---@field usesProjectSampleRate boolean|nil
---@field validSampleRate boolean|nil
---@field projectStartMeasureOffset number|nil Assembly-only raw projmeasoffs (0 = measure 1)
---@field validStartMeasure boolean|nil
---@field projectBpm number|nil
---@field validBpm boolean|nil
---@field renderResampleMode number|nil
---@field validRenderResample boolean|nil
---@field frameRate number
---@field dropFrame boolean
---at some point: add version parsing here (v2, v04, v3.5, etc.)

---@param projectType "Assembly"|"Cue"
---@return ExpoReport
local function createExpoReport(projectType)
	---@type ExpoReport
	return {
		valid = true,
		projectType = projectType,
		prefix = nil,
		validExpoTree = nil,
		validProjectFolder = nil,
		validFileName = nil,
		missingFolders = {},
		missingTracks = {},
		missingRulerLanes = {},
		wrongTimebaseRulerLanes = {},
		validTimebase = nil,
		projectTimebase = nil,
		projectSampleRate = nil,
		usesProjectSampleRate = nil,
		validSampleRate = nil,
		projectStartMeasureOffset = nil,
		validStartMeasure = nil,
		projectBpm = nil,
		validBpm = nil,
		renderResampleMode = nil,
		validRenderResample = nil,
		frameRate = 0,
		dropFrame = false,
	}
end

-------------------------------------------------------------------------------
-- Folder structure parsing functions
-------------------------------------------------------------------------------
-- Naming convention:
-- "Path" for a whole string of directories like C:/Projects/Film_01/03_Cues/XY_1m01_v01.rpp
-- "Folder" for just the folder name like "03_Cues".

---@return string | nil
local function getProjectPath()
	local _, projectPath = reaper.EnumProjects(-1)
	if not projectPath or projectPath == "" then
		return nil
	else
		projectPath = projectPath:gsub("\\", "/")
		return projectPath
	end
end

local function parseProjectPath(projectPath)
	local parentPath, filename = projectPath:match("^(.+)/([^/]+)$")
	if not parentPath then
		return nil, nil, nil
	end
	local expoRoot, folder = parentPath:match("^(.+)/([^/]+)$")
	return expoRoot, folder, filename
end

local function getSubfolders(path)
	local folders = {}
	local i = 0
	while true do
		local folder = reaper.EnumerateSubdirectories(path, i)
		if not folder then
			break
		end
		folders[folder] = true
		i = i + 1
	end
	return folders
end

---check if path folder tree is valid against table, return first missing folder
---@param path string
---@param tree table
---@return boolean valid, string|nil missingFolder
local function isValidTree(path, tree)
	local folders = getSubfolders(path)
	for _, folder in ipairs(tree) do
		if not folders[folder.name] then
			return false, folder.name -- a way to not break here but keep iterating so we don't stop at the first missing folder?
		end
		if folder.children then
			local childPath = path .. "/" .. folder.name
			local valid = isValidTree(childPath, folder.children)
			if not valid then
				return false, folder.children
			end
		end
	end
	return true
end

-------------------------------------------------------------------------------
-- Project structure validation functions
-------------------------------------------------------------------------------

local minimumTracksByType = { Assembly = expoMinimumTracksAssembly, Cue = expoMinimumTracksCue }
local minimumRulerLanesByType = { Assembly = expoMinimumRulerLanesAssembly, Cue = expoMinimumRulerLanesCue }
local rulerLaneTimebaseValues = { time = 0 } -- RULER_LANE_TIMEBASE values
local SET_PROJECT_TIMEBASE_TIME_COMMAND_ID = 43461
local UNSELECT_ALL_TRACKS_COMMAND_ID = 40297

-- EXPO Assembly project settings.
local ASSEMBLY_SAMPLE_RATE = 48000
local ASSEMBLY_SAMPLE_RATE_TOLERANCE = 0.5
local ASSEMBLY_START_MEASURE_OFFSET = 0 -- REAPER stores measure 1 as offset 0
local ASSEMBLY_BPM = 120
local ASSEMBLY_BPM_TOLERANCE = 0.0001
local ASSEMBLY_START_TIME_TC = "00:59:56:00" -- 4 seconds before 01:00:00:00
local ASSEMBLY_START_TIME_FALLBACK_SECONDS = 3596
local ASSEMBLY_START_TIME_TOLERANCE = 0.0005
local RENDER_RESAMPLE_R8BRAIN_FREE = 10 -- SWS projrenderresample value
local INT_CONFIG_SENTINEL = 2147483647
local DOUBLE_CONFIG_SENTINEL = 1e300

---@class ExpoTrackInfo
---@field index number 0-based track index
---@field name string
---@field path string Full path like "CUES/Preview"
---@field isFolder boolean

---@return ExpoTrackInfo[]
local function getTracks()
	local tracks = {}
	local stack = {}
	for i = 0, reaper.CountTracks(0) - 1 do
		local track = reaper.GetTrack(0, i)
		local _, name = reaper.GetTrackName(track)
		local depth = reaper.GetMediaTrackInfo_Value(track, "I_FOLDERDEPTH")
		local path = #stack > 0 and (table.concat(stack, "/") .. "/" .. name) or name
		table.insert(tracks, { index = i, name = name, path = path, isFolder = depth == 1 })
		if depth == 1 then
			table.insert(stack, name)
		elseif depth < 0 then
			for _ = 1, -depth do
				table.remove(stack)
			end
		end
	end
	return tracks
end

---Maps each full track path to its track info; the first track with a given path wins.
---@return table<string, ExpoTrackInfo>
local function getTrackPaths()
	local paths = {}
	for _, track in ipairs(getTracks()) do
		if paths[track.path] == nil then
			paths[track.path] = track
		end
	end
	return paths
end

---Appends the path of every spec track that is missing (or not a folder although it has children).
local function collectMissingTracks(spec, parentPath, trackPaths, missing)
	for _, entry in ipairs(spec) do
		local path = parentPath ~= "" and (parentPath .. "/" .. entry.name) or entry.name
		local track = trackPaths[path]
		if track == nil or (entry.children and not track.isFolder) then
			table.insert(missing, path)
		end
		if entry.children then
			collectMissingTracks(entry.children, path, trackPaths, missing)
		end
	end
end

---Extra tracks are allowed; only the prescribed ones are checked.
---@param projectType "Assembly"|"Cue"
---@return boolean, string[] missingTracks Full paths like "CUES/Preview"
local function containsMinimumTracks(projectType)
	local missingTracks = {}
	collectMissingTracks(minimumTracksByType[projectType] or {}, "", getTrackPaths(), missingTracks)
	return #missingTracks == 0, missingTracks
end

---@class ExpoRulerLane
---@field index number
---@field guid string
---@field name string
---@field timebase number

---@return ExpoRulerLane[]
local function scanRulerLanes()
	local lanes = {}
	local seen = {}
	local count = reaper.GetSetProjectInfo(0, "RULER_LANE_COUNT", 0, false)
	-- the index base is undocumented, so probe 0..count and skip slots that hold no lane
	for i = 0, count do
		local _, guid = reaper.GetSetProjectInfo_String(0, "RULER_LANE_GUID:" .. i, "", false)
		if guid ~= "" and not seen[guid] then
			seen[guid] = true
			local _, name = reaper.GetSetProjectInfo_String(0, "RULER_LANE_NAME:" .. i, "", false)
			table.insert(lanes, {
				index = i,
				guid = guid,
				name = name,
				timebase = reaper.GetSetProjectInfo(0, "RULER_LANE_TIMEBASE:" .. i, 0, false),
			})
		end
	end
	return lanes
end

---Maps lane name to lane; the first lane with a given name wins.
---@return table<string, ExpoRulerLane>
local function getRulerLanes()
	local lanes = {}
	for _, lane in ipairs(scanRulerLanes()) do
		if lanes[lane.name] == nil then
			lanes[lane.name] = lane
		end
	end
	return lanes
end

---Extra lanes are allowed; only the prescribed ones are checked.
---@param projectType "Assembly"|"Cue"
---@return boolean, string[] missingRulerLanes, string[] wrongTimebaseRulerLanes
local function containsMinimumRulerLanes(projectType)
	local missingRulerLanes = {}
	local wrongTimebaseRulerLanes = {}
	local lanes = getRulerLanes()

	for _, lane in ipairs(minimumRulerLanesByType[projectType] or {}) do
		local existing = lanes[lane.name]
		if existing == nil then
			table.insert(missingRulerLanes, lane.name)
		elseif existing.timebase ~= rulerLaneTimebaseValues[lane.timebase] then
			table.insert(wrongTimebaseRulerLanes, lane.name)
		end
	end
	return #missingRulerLanes == 0 and #wrongTimebaseRulerLanes == 0, missingRulerLanes, wrongTimebaseRulerLanes
end

-------------------------------------------------------------------------------
-- Project setting helpers
-------------------------------------------------------------------------------

---@param varname string
---@return number|nil
local function getIntConfigVar(varname)
	if type(reaper.SNM_GetIntConfigVar) == "function" then
		local ok, value = pcall(reaper.SNM_GetIntConfigVar, varname, INT_CONFIG_SENTINEL)
		if ok and type(value) == "number" and value ~= INT_CONFIG_SENTINEL then
			return value
		end
	end
	if type(reaper.get_config_var_string) == "function" then
		local ok, retval, text = pcall(reaper.get_config_var_string, varname)
		if ok and retval and type(text) == "string" then
			return tonumber(text)
		end
	end
	return nil
end

---@param varname string
---@return number|nil
local function getDoubleConfigVar(varname)
	if type(reaper.SNM_GetDoubleConfigVar) == "function" then
		local ok, value = pcall(reaper.SNM_GetDoubleConfigVar, varname, DOUBLE_CONFIG_SENTINEL)
		if ok and type(value) == "number" and value ~= DOUBLE_CONFIG_SENTINEL then
			return value
		end
	end
	if type(reaper.get_config_var_string) == "function" then
		local ok, retval, text = pcall(reaper.get_config_var_string, varname)
		if ok and retval and type(text) == "string" then
			return tonumber(text)
		end
	end
	return nil
end

---@return number|nil
local function getProjectBpm()
	if type(reaper.TimeMap_GetTimeSigAtTime) == "function" then
		local ok, _, _, bpm = pcall(reaper.TimeMap_GetTimeSigAtTime, 0, 0)
		if ok and type(bpm) == "number" then
			return bpm
		end
	end
	if type(reaper.Master_GetTempo) == "function" then
		local ok, bpm = pcall(reaper.Master_GetTempo)
		if ok and type(bpm) == "number" then
			return bpm
		end
	end
	return nil
end

---Returns true when the SWS functions needed for assembly project settings are available.
---@return boolean
function H.hasSwsConfigApi()
	return type(reaper.SNM_SetIntConfigVar) == "function"
		and type(reaper.SNM_SetDoubleConfigVar) == "function"
		and type(reaper.SNM_GetIntConfigVar) == "function"
end

---Returns the target project start offset in seconds for 00:59:56:00 at the current framerate.
---@return number
local function getAssemblyStartTimeSeconds()
	if type(reaper.parse_timestr_len) == "function" then
		local ok, seconds = pcall(reaper.parse_timestr_len, ASSEMBLY_START_TIME_TC, 0, 5)
		if ok and type(seconds) == "number" and seconds > 0 then
			return seconds
		end
	end
	return ASSEMBLY_START_TIME_FALLBACK_SECONDS
end

---Returns the project start time offset in seconds.
---@return number
function H.getProjectStartTimeOffset()
	return reaper.GetProjectTimeOffset(0, false)
end

---Returns true when the project start time is already 00:59:56:00.
---@return boolean
function H.isProjectStartTimeAtDefault()
	return math.abs(H.getProjectStartTimeOffset() - getAssemblyStartTimeSeconds()) <= ASSEMBLY_START_TIME_TOLERANCE
end

-------------------------------------------------------------------------------
-- Check if current project is a valid Assembly Project according to the EXPO 1.0 spec
-------------------------------------------------------------------------------

---@return boolean isValid, ExpoReport report
function H.validateAssembly()
	local isValid = true
	local report = createExpoReport("Assembly")

	-- framerate is only reported (no "right" value for an Assembly alone), so read it before any early return
	report.frameRate, report.dropFrame = reaper.TimeMap_curFrameRate(0)

	-- get paths and catch nil exceptions (project not saved, folder levels not deep enough, etc.)
	local projectPath = getProjectPath()
	if not projectPath then
		report.valid = false
		report.validExpoTree = false
		report.missingFolders = { "projectPath" }
		return false, report
	end
	local expoRoot, projectFolder, fileName = parseProjectPath(projectPath)
	if not (expoRoot and projectFolder and fileName) then
		report.valid = false
		report.validExpoTree = false
		table.insert(report.missingFolders, "expoRoot")
		return false, report
	end

	-- is parent folder "02_Assembly"?
	if projectFolder ~= "02_Assembly" then
		report.valid = false
		report.validProjectFolder = false
		table.insert(report.missingFolders, "projectFolder") -- in outputReport, if type = assembly and missingFolder = projectFolder, output "Assembly Project must reside in Folder 02_Assembly." Same for Cue and 03_Cues.
	else
		report.validProjectFolder = true
	end

	-- validate fileName and output prefix
	local prefix = fileName:match("^([^_]+)_Assembly%.rpp$")
	if not prefix then
		report.valid = false
		report.validFileName = false
	else
		report.validFileName = true
		report.prefix = prefix
	end

	-- expoRoot is only meaningful if the project sits in the right folder, so otherwise validExpoTree stays nil
	if report.validProjectFolder then
		if not isValidTree(expoRoot, expoTree) then
			report.valid = false
			report.validExpoTree = false
			-- at some point: insert missing folders list, but that needs a new tree validation function.
		else
			report.validExpoTree = true
		end
	end

	local hasTracks, missingTracks = containsMinimumTracks("Assembly")
	report.missingTracks = missingTracks
	if not hasTracks then
		report.valid = false
	end

	local hasLanes, missingLanes, wrongTimebaseLanes = containsMinimumRulerLanes("Assembly")
	report.missingRulerLanes = missingLanes
	report.wrongTimebaseRulerLanes = wrongTimebaseLanes
	if not hasLanes then
		report.valid = false
	end

	report.projectTimebase = reaper.GetSetProjectInfo(0, "PROJECT_TIMEBASE", 0, false)
	report.validTimebase = report.projectTimebase == 0
	if not report.validTimebase then
		report.valid = false
	end

	report.projectSampleRate = reaper.GetSetProjectInfo(0, "PROJECT_SRATE", 0, false)
	report.usesProjectSampleRate = reaper.GetSetProjectInfo(0, "PROJECT_SRATE_USE", 0, false) == 1
	report.validSampleRate = report.usesProjectSampleRate
		and math.abs(report.projectSampleRate - ASSEMBLY_SAMPLE_RATE) <= ASSEMBLY_SAMPLE_RATE_TOLERANCE
	if not report.validSampleRate then
		report.valid = false
	end

	report.projectStartMeasureOffset = getIntConfigVar("projmeasoffs")
	if report.projectStartMeasureOffset ~= nil then
		report.validStartMeasure = report.projectStartMeasureOffset == ASSEMBLY_START_MEASURE_OFFSET
		if not report.validStartMeasure then
			report.valid = false
		end
	end

	report.projectBpm = getProjectBpm()
	if report.projectBpm ~= nil then
		report.validBpm = math.abs(report.projectBpm - ASSEMBLY_BPM) <= ASSEMBLY_BPM_TOLERANCE
		if not report.validBpm then
			report.valid = false
		end
	end

	report.renderResampleMode = getIntConfigVar("projrenderresample")
	if report.renderResampleMode ~= nil then
		report.validRenderResample = report.renderResampleMode == RENDER_RESAMPLE_R8BRAIN_FREE
		if not report.validRenderResample then
			report.valid = false
		end
	end

	isValid = report.valid
	return isValid, report
end

-------------------------------------------------------------------------------
-- Fix functions
-------------------------------------------------------------------------------

---@param index number
---@param name string
---@return MediaTrack
local function insertTrack(index, name)
	reaper.InsertTrackAtIndex(index, false)
	local track = reaper.GetTrack(0, index)
	reaper.GetSetMediaTrackInfo_String(track, "P_NAME", name, true)
	return track
end

---Makes every spec track exist at its prescribed path. Plain tracks are created at the top, folders at the
---end. Spec names are reserved, so a track with a child's name found anywhere else is moved into the folder
---(first positions, in spec order) instead of being duplicated. Spec nesting is at most two levels.
---@param spec table
local function fixTracks(spec)
	-- moving tracks goes through the track selection, so keep the user's
	local savedSelection = {}
	for i = 0, reaper.CountSelectedTracks(0) - 1 do
		table.insert(savedSelection, reaper.GetSelectedTrack(0, i))
	end

	for _, entry in ipairs(spec) do
		if not entry.children then
			if not getTrackPaths()[entry.name] then
				insertTrack(0, entry.name)
			end
		else
			if not getTrackPaths()[entry.name] then
				insertTrack(reaper.CountTracks(0), entry.name)
			end

			-- reverse order so the children end up in spec order right below the folder
			for i = #entry.children, 1, -1 do
				local childPath = entry.name .. "/" .. entry.children[i].name
				-- indices shift after every move, so look everything up again
				local tracks = getTracks()
				local trackPaths = getTrackPaths()

				if not trackPaths[childPath] then
					local candidate
					for _, track in ipairs(tracks) do
						if track.name == entry.children[i].name then
							candidate = reaper.GetTrack(0, track.index)
							break
						end
					end
					candidate = candidate or insertTrack(reaper.CountTracks(0), entry.children[i].name)

					-- makePrevFolder=1 also turns the preceding track into a folder if it isn't one
					reaper.SetOnlyTrackSelected(candidate)
					reaper.ReorderSelectedTracks(trackPaths[entry.name].index + 1, 1)
				end
			end
		end
	end

	reaper.Main_OnCommand(UNSELECT_ALL_TRACKS_COMMAND_ID, 0)
	for _, track in ipairs(savedSelection) do
		reaper.SetTrackSelected(track, true)
	end
end

---Inserts a lane, names it, and moves it to the top of the ruler.
---@param name string
---@param timebase number
local function createRulerLane(name, timebase)
	local known = {}
	for _, lane in ipairs(scanRulerLanes()) do
		known[lane.guid] = true
	end

	-- The descriptor suffix is the desired insertion position; value -1 inserts a new lane.
	reaper.GetSetProjectInfo(0, "RULER_LANE_ORDER:0", -1, true)

	-- Find the inserted lane by GUID because lane indices may shift during insertion.
	local created, top
	for _, lane in ipairs(scanRulerLanes()) do
		if not known[lane.guid] then
			created = lane
		end
		if top == nil or lane.index < top then
			top = lane.index
		end
	end
	if not created then
		return
	end

	reaper.GetSetProjectInfo_String(0, "RULER_LANE_NAME:" .. created.index, name, true)
	reaper.GetSetProjectInfo(0, "RULER_LANE_TIMEBASE:" .. created.index, timebase, true)
	if created.index ~= top then
		reaper.GetSetProjectInfo(0, "RULER_LANE_ORDER:" .. created.index, top, true)
	end
end

---@param report ExpoReport
local function fixRulerLanes(report)
	local specByName = {}
	for _, lane in ipairs(minimumRulerLanesByType[report.projectType]) do
		specByName[lane.name] = rulerLaneTimebaseValues[lane.timebase]
	end

	-- reverse order so the lanes end up in spec order at the top
	for i = #report.missingRulerLanes, 1, -1 do
		local name = report.missingRulerLanes[i]
		createRulerLane(name, specByName[name])
	end

	local lanes = getRulerLanes()
	for _, name in ipairs(report.wrongTimebaseRulerLanes) do
		reaper.GetSetProjectInfo(0, "RULER_LANE_TIMEBASE:" .. lanes[name].index, specByName[name], true)
	end
end

---@param varname string
---@param value number
---@return boolean success, string|nil error
local function setIntConfigVar(varname, value)
	if type(reaper.SNM_SetIntConfigVar) ~= "function" then
		return false, "SWS SNM_SetIntConfigVar is unavailable. Install or enable SWS."
	end
	local ok, result = pcall(reaper.SNM_SetIntConfigVar, varname, value)
	if not ok or result == false then
		return false, "Could not set REAPER config variable " .. varname .. " to " .. tostring(value) .. "."
	end
	local actual = getIntConfigVar(varname)
	if actual ~= nil and actual ~= value then
		return false,
			string.format(
				"REAPER did not retain %s: expected %s, got %s.",
				varname,
				tostring(value),
				tostring(actual)
			)
	end
	return true
end

---@param varname string
---@param value number
---@return boolean success, string|nil error
local function setDoubleConfigVar(varname, value)
	if type(reaper.SNM_SetDoubleConfigVar) ~= "function" then
		return false, "SWS SNM_SetDoubleConfigVar is unavailable. Install or enable SWS."
	end
	local ok, result = pcall(reaper.SNM_SetDoubleConfigVar, varname, value)
	if not ok or result == false then
		return false, "Could not set REAPER config variable " .. varname .. " to " .. tostring(value) .. "."
	end
	local actual = getDoubleConfigVar(varname)
	if actual ~= nil and math.abs(actual - value) > 0.0001 then
		return false,
			string.format(
				"REAPER did not retain %s: expected %s, got %s.",
				varname,
				tostring(value),
				tostring(actual)
			)
	end
	return true
end

---@param sampleRate number
---@return boolean success, string|nil error
local function setProjectSampleRate(sampleRate)
	local currentRate = reaper.GetSetProjectInfo(0, "PROJECT_SRATE", 0, false)
	local currentUse = reaper.GetSetProjectInfo(0, "PROJECT_SRATE_USE", 0, false)
	if currentUse == 1 and math.abs(currentRate - sampleRate) <= ASSEMBLY_SAMPLE_RATE_TOLERANCE then
		return true
	end
	local ok, err = pcall(function()
		reaper.GetSetProjectInfo(0, "PROJECT_SRATE", sampleRate, true)
		reaper.GetSetProjectInfo(0, "PROJECT_SRATE_USE", 1, true)
	end)
	if not ok then
		return false, "Could not set project sample rate to " .. tostring(sampleRate) .. " Hz: " .. tostring(err)
	end
	local actualRate = reaper.GetSetProjectInfo(0, "PROJECT_SRATE", 0, false)
	local actualUse = reaper.GetSetProjectInfo(0, "PROJECT_SRATE_USE", 0, false)
	if actualUse ~= 1 or math.abs(actualRate - sampleRate) > ASSEMBLY_SAMPLE_RATE_TOLERANCE then
		return false,
			string.format(
				"REAPER did not retain project sample rate %s Hz (use project sample rate: %s, actual: %s Hz).",
				tostring(sampleRate),
				tostring(actualUse),
				tostring(actualRate)
			)
	end
	return true
end

---@param bpm number
---@return boolean success, string|nil error
local function setProjectBpm(bpm)
	local current = getProjectBpm()
	if current ~= nil and math.abs(current - bpm) <= ASSEMBLY_BPM_TOLERANCE then
		return true
	end
	if type(reaper.SetCurrentBPM) ~= "function" then
		return false, "REAPER SetCurrentBPM is unavailable."
	end
	local ok, err = pcall(reaper.SetCurrentBPM, 0, bpm, false)
	if not ok then
		return false, "Could not set project BPM to " .. tostring(bpm) .. ": " .. tostring(err)
	end
	local actual = getProjectBpm()
	if actual == nil or math.abs(actual - bpm) > ASSEMBLY_BPM_TOLERANCE then
		return false,
			string.format("REAPER did not retain project BPM %s: got %s.", tostring(bpm), tostring(actual))
	end
	return true
end

---@param seconds number
---@return boolean success, string|nil error
local function setProjectStartTime(seconds)
	if math.abs(H.getProjectStartTimeOffset() - seconds) <= ASSEMBLY_START_TIME_TOLERANCE then
		return true
	end
	local ok, err = setDoubleConfigVar("projtimeoffs", seconds)
	if not ok then
		return false, err
	end
	local actual = H.getProjectStartTimeOffset()
	if math.abs(actual - seconds) > ASSEMBLY_START_TIME_TOLERANCE then
		return false,
			string.format("REAPER did not retain project start time offset %s: got %s.", tostring(seconds), tostring(actual))
	end
	return true
end

---Applies the Assembly project settings and records any settings that could not be changed.
---@param report ExpoReport
---@param options table Options: setStartTime boolean to also set project start time to 00:59:56:00
---@param errors string[]
---@return boolean changed
local function fixAssemblyProjectSettings(report, options, errors)
	local changed = false
	local function apply(ok, err)
		if ok then
			changed = true
		else
			table.insert(errors, err or "Could not update an Assembly project setting.")
		end
	end

	if report.validSampleRate == false then
		apply(setProjectSampleRate(ASSEMBLY_SAMPLE_RATE))
	end
	if report.validStartMeasure == false then
		apply(setIntConfigVar("projmeasoffs", ASSEMBLY_START_MEASURE_OFFSET))
	end
	if report.validBpm == false then
		apply(setProjectBpm(ASSEMBLY_BPM))
	end
	if report.validRenderResample == false then
		apply(setIntConfigVar("projrenderresample", RENDER_RESAMPLE_R8BRAIN_FREE))
	end
	if options.setStartTime == true and not H.isProjectStartTimeAtDefault() then
		apply(setProjectStartTime(getAssemblyStartTimeSeconds()))
	end
	return changed
end

---Fixes what the report flags as project-level issues, then validates again.
---@param report ExpoReport|nil Result of H.validateAssembly(); validated here if omitted
---@param options table|nil Options: setStartTime boolean to also set project start time to 00:59:56:00
---@return boolean isValid, ExpoReport report Fresh report after the fixes, string[] errors Settings that failed to apply
function H.makeValidAssembly(report, options)
	if not report then
		_, report = H.validateAssembly()
	end
	options = options or {}
	local errors = {}

	reaper.Undo_BeginBlock2(0)
	reaper.PreventUIRefresh(1)

	if report.validTimebase == false then
		reaper.Main_OnCommand(SET_PROJECT_TIMEBASE_TIME_COMMAND_ID, 0)
	end
	local settingsChanged = fixAssemblyProjectSettings(report, options, errors)
	fixRulerLanes(report)
	if #report.missingTracks > 0 then
		fixTracks(minimumTracksByType[report.projectType])
	end

	reaper.PreventUIRefresh(-1)
	reaper.TrackList_AdjustWindows(false)
	reaper.UpdateArrange()
	reaper.UpdateTimeline()
	reaper.Undo_EndBlock2(0, "EXPO: Make project Assembly", -1)
	if settingsChanged then
		reaper.MarkProjectDirty(0)
	end

	local isValid, newReport = H.validateAssembly()
	return isValid, newReport, errors
end

-------------------------------------------------------------------------------
-- Check if current project is a valid Cue Project according to the EXPO 1.0 spec
-------------------------------------------------------------------------------

---@return boolean isValid, ExpoReport report
function H.validateCue()
	local report = createExpoReport("Cue")

	-- Framerate is informational for Cue projects, but is included in every report.
	report.frameRate, report.dropFrame = reaper.TimeMap_curFrameRate(0)

	local projectPath = getProjectPath()
	if not projectPath then
		report.valid = false
		report.validExpoTree = false
		report.missingFolders = { "projectPath" }
		return false, report
	end

	local expoRoot, projectFolder, fileName = parseProjectPath(projectPath)
	if not (expoRoot and projectFolder and fileName) then
		report.valid = false
		report.validExpoTree = false
		table.insert(report.missingFolders, "expoRoot")
		return false, report
	end

	if projectFolder ~= "03_Cues" then
		report.valid = false
		report.validProjectFolder = false
		table.insert(report.missingFolders, "projectFolder")
	else
		report.validProjectFolder = true
	end

	-- Require only the project prefix and .rpp extension; Cue ID/version parsing is out of scope.
	local prefix = fileName:match("^([^_]+)_[^/]*%.rpp$")
	if not prefix then
		report.valid = false
		report.validFileName = false
	else
		report.validFileName = true
		report.prefix = prefix
	end

	-- The root tree is meaningful only when the project is in its prescribed folder.
	if report.validProjectFolder then
		if not isValidTree(expoRoot, expoTree) then
			report.valid = false
			report.validExpoTree = false
		else
			report.validExpoTree = true
		end
	end

	local hasLanes, missingLanes, wrongTimebaseLanes = containsMinimumRulerLanes("Cue")
	report.missingRulerLanes = missingLanes
	report.wrongTimebaseRulerLanes = wrongTimebaseLanes
	if not hasLanes then
		report.valid = false
	end

	-- Cue projects may use any project timebase; only the EXPO lane is constrained.
	return report.valid, report
end

---Fixes missing or incorrectly timed Cue ruler lanes, then validates again.
---@param report ExpoReport|nil Result of H.validateCue(); validated here if omitted
---@return boolean isValid, ExpoReport report Fresh report after the fixes
function H.makeValidCue(report)
	if not report then
		_, report = H.validateCue()
	end

	reaper.Undo_BeginBlock2(0)
	reaper.PreventUIRefresh(1)
	fixRulerLanes(report)
	reaper.PreventUIRefresh(-1)
	reaper.TrackList_AdjustWindows(false)
	reaper.UpdateArrange()
	reaper.Undo_EndBlock2(0, "EXPO: Make project Cue", -1)

	return H.validateCue()
end

-------------------------------------------------------------------------------
-- Cue / Assembly framerate preflight
-------------------------------------------------------------------------------

local NEW_PROJECT_TAB_COMMAND_ID = 40859
local CLOSE_PROJECT_TAB_COMMAND_ID = 40860
local FRAME_RATE_TOLERANCE = 0.001

---Normalizes a project path for comparisons across Windows slash/case variants.
---@param path string
---@return string
local function normalizeProjectPath(path)
	path = path:gsub("\\", "/"):gsub("/+$", "")
	if reaper.GetOS():match("Win") then
		path = path:lower()
	end
	return path
end

---Returns currently open projects as { project, path } records.
---@return table[]
local function getOpenProjects()
	local projects = {}
	local index = 0
	while true do
		local project, path = reaper.EnumProjects(index)
		if not project then
			break
		end
		table.insert(projects, { project = project, path = path or "" })
		index = index + 1
	end
	return projects
end

---Finds a currently open project by its full path.
---@param path string
---@param projects table[]|nil
---@return ReaProject|nil project
local function findOpenProject(path, projects)
	local wanted = normalizeProjectPath(path)
	for _, entry in ipairs(projects or getOpenProjects()) do
		if normalizeProjectPath(entry.path) == wanted then
			return entry.project
		end
	end
	return nil
end

---Closes only project tabs created after the given snapshot, never the caller's tabs.
---@param originalProjects table<ReaProject, boolean>
---@param callerProject ReaProject
---@return boolean success, string|nil error
local function closeTemporaryProjectTabs(originalProjects, callerProject)
	while true do
		local temporaryProject
		for _, entry in ipairs(getOpenProjects()) do
			if not originalProjects[entry.project] then
				temporaryProject = entry.project
				break
			end
		end
		if not temporaryProject then
			break
		end

		-- A temporary tab should remain clean. Never discard changes if REAPER or
		-- another script has modified it unexpectedly.
		if reaper.IsProjectDirty(temporaryProject) ~= 0 then
			if callerProject then
				reaper.SelectProjectInstance(callerProject)
			end
			return false, "A temporary project tab became modified and was left open."
		end
		reaper.SelectProjectInstance(temporaryProject)
		reaper.Main_OnCommand(CLOSE_PROJECT_TAB_COMMAND_ID, 0)
		local stillOpen = false
		for _, entry in ipairs(getOpenProjects()) do
			if entry.project == temporaryProject then
				stillOpen = true
				break
			end
		end
		if stillOpen then
			if callerProject then
				reaper.SelectProjectInstance(callerProject)
			end
			return false, "REAPER did not close the temporary project tab."
		end
	end

	if callerProject and reaper.EnumProjects(-1) ~= callerProject then
		reaper.SelectProjectInstance(callerProject)
	end
	if callerProject and reaper.EnumProjects(-1) ~= callerProject then
		return false, "Could not restore the original Cue project tab."
	end
	return true
end

---Compares a Cue project's FPS/drop-frame mode with its paired saved Assembly project.
---This function is silent and suitable for render/export preflight; callers should proceed only when result.matches is true.
---@return table result Fields: status, matches, cuePath, assemblyPath, cueFrameRate, assemblyFrameRate, cueDropFrame, assemblyDropFrame
function H.compareCueAssemblyFrameRate()
	local result = {
		status = "invalid_cue_project",
		matches = nil,
		cuePath = nil,
		assemblyPath = nil,
		cueFrameRate = nil,
		assemblyFrameRate = nil,
		cueDropFrame = nil,
		assemblyDropFrame = nil,
	}

	local cueProject, cuePath = reaper.EnumProjects(-1)
	if not cueProject or not cuePath or cuePath == "" then
		result.status = "cue_not_saved"
		return result
	end

	cuePath = cuePath:gsub("\\", "/")
	result.cuePath = cuePath
	local expoRoot, projectFolder, fileName = parseProjectPath(cuePath)
	local prefix = fileName and fileName:match("^([^_]+)_")
	if not (expoRoot and projectFolder == "03_Cues" and prefix) then
		return result
	end

	local assemblyPath = expoRoot .. "/02_Assembly/" .. prefix .. "_Assembly.rpp"
	result.assemblyPath = assemblyPath
	result.cueFrameRate, result.cueDropFrame = reaper.TimeMap_curFrameRate(cueProject)
	if not reaper.file_exists(assemblyPath) then
		result.status = "assembly_missing"
		return result
	end

	local originalProjects = {}
	local openProjects = getOpenProjects()
	for _, entry in ipairs(openProjects) do
		originalProjects[entry.project] = true
	end

	local assemblyProject = findOpenProject(assemblyPath, openProjects)
	if assemblyProject then
		if reaper.IsProjectDirty(assemblyProject) ~= 0 then
			result.status = "assembly_needs_save"
			return result
		end
		result.assemblyFrameRate, result.assemblyDropFrame = reaper.TimeMap_curFrameRate(assemblyProject)
	else
		-- Create a known-safe destination tab before loading the Assembly. This
		-- prevents Main_openProject from replacing the Cue tab regardless of the
		-- user's "open projects in tabs" preference.
		local ok, probeError = xpcall(function()
			reaper.Main_OnCommand(NEW_PROJECT_TAB_COMMAND_ID, 0)
			local temporaryProject = reaper.EnumProjects(-1)
			if not temporaryProject or originalProjects[temporaryProject] then
				result.status = "temporary_tab_failed"
				return
			end

			reaper.Main_openProject("noprompt:" .. assemblyPath)
			assemblyProject = findOpenProject(assemblyPath)
			if not assemblyProject then
				result.status = "assembly_load_failed"
				return
			end
			if reaper.IsProjectDirty(assemblyProject) ~= 0 then
				result.status = "assembly_needs_save"
				return
			end
			result.assemblyFrameRate, result.assemblyDropFrame = reaper.TimeMap_curFrameRate(assemblyProject)
		end, debug.traceback)

		if not ok then
			result.status = "assembly_load_failed"
			result.detail = probeError
		end

		local cleanupCallOk, cleanupOk, cleanupError = pcall(closeTemporaryProjectTabs, originalProjects, cueProject)
		if not cleanupCallOk or not cleanupOk then
			if not cleanupCallOk then
				pcall(reaper.SelectProjectInstance, cueProject)
			end
			result.status = "cleanup_failed"
			result.detail = cleanupCallOk and cleanupError or cleanupOk
			return result
		end
		if
			not ok
			or not assemblyProject
			or result.status == "temporary_tab_failed"
			or result.status == "assembly_load_failed"
			or result.status == "assembly_needs_save"
		then
			return result
		end
	end

	result.matches = math.abs(result.cueFrameRate - result.assemblyFrameRate) <= FRAME_RATE_TOLERANCE
		and result.cueDropFrame == result.assemblyDropFrame
	result.status = result.matches and "match" or "mismatch"
	return result
end

-------------------------------------------------------------------------------
-- Check if current Cue project is a Multicue Project according to the EXPO 1.0 spec
-------------------------------------------------------------------------------

local function splitUnderscoreTokens(text)
	local tokens = {}
	for token in (text .. "_"):gmatch("(.-)_") do
		if token == "" then
			return nil
		end
		table.insert(tokens, token)
	end
	return tokens
end

---Strips leading zeroes for numeric version comparison without numeric overflow.
---@param version string|number
---@return string
function H.normalizeVersion(version)
	local digits = tostring(version):match("^v?(%d+)$")
	if not digits then
		return ""
	end
	local normalized = digits:gsub("^0+", "")
	return normalized ~= "" and normalized or "0"
end

---Returns a stable path comparison key, case-insensitive on Windows.
---@param path string
---@return string
function H.normalizePath(path)
	local key = tostring(path or ""):gsub("\\", "/")
	if r.GetOS():match("Win") then
		key = key:lower()
	end
	return key
end

---Compares normalized numeric version strings without converting them to Lua numbers.
---@param first string|number
---@param second string|number
---@return integer result -1, 0, or 1
function H.compareVersions(first, second)
	local a, b = H.normalizeVersion(first), H.normalizeVersion(second)
	if #a ~= #b then
		return #a < #b and -1 or 1
	end
	if a == b then
		return 0
	end
	return a < b and -1 or 1
end

---Parses a Cue or Multicue project filename into its prefix and ordered cue/version pairs.
---@param fileName string
---@return table|nil parsed, string|nil error
function H.parseCueProjectFilename(fileName)
	local stem = tostring(fileName or ""):match("([^/\\]+)$") or ""
	stem = stem:gsub("%.[Rr][Pp][Pp]$", "")
	local prefix, remainder = stem:match("^([^_]+)_(.+)$")
	if not prefix or prefix == "" then
		return nil, "Expected a project prefix followed by cue/version tokens."
	end

	local tokens = splitUnderscoreTokens(remainder)
	if not tokens or #tokens == 0 or #tokens % 2 ~= 0 then
		return nil, "Cue project filename must contain complete cue ID and version pairs."
	end

	local cues, seenCueIds = {}, {}
	for i = 1, #tokens, 2 do
		local cueId = tokens[i]
		local version = tokens[i + 1]
		if not cueId:match("^%d+m%d+$") or not version:match("^v%d+$") then
			return nil, "Invalid cue/version token pair: " .. cueId .. "_" .. version
		end
		if seenCueIds[cueId] then
			return nil, "Cue ID appears more than once in the project filename: " .. cueId
		end
		seenCueIds[cueId] = true
		table.insert(cues, {
			cueId = cueId,
			version = version,
			normalizedVersion = H.normalizeVersion(version),
		})
	end

	return { prefix = prefix, cues = cues, isMulticue = #cues > 1, fileName = stem .. ".rpp" }
end

---Parses the cue/version prefix from a region name; trailing text is intentionally ignored.
---@param name string
---@return table|nil parsed
function H.parseCueRegionName(name)
	local cueId, version, suffix = tostring(name or ""):match("^%s*(%d+m%d+)_v(%d+)(.*)$")
	if not cueId then
		return nil
	end
	return {
		cueId = cueId,
		version = "v" .. version,
		normalizedVersion = H.normalizeVersion(version),
		suffix = suffix,
	}
end

---Compares a region collection against project cue/version tokens.
---The caller decides whether a single unnamed region can safely be offered a rename.
---@param cues table[]
---@param regions table[]
---@return table result matched, missing, unmatched, versionMismatches, duplicates
function H.matchCueRegions(cues, regions)
	local result = { matched = {}, missing = {}, unmatched = {}, versionMismatches = {}, duplicates = {} }
	local expectedById, regionById = {}, {}
	for _, cue in ipairs(cues) do
		expectedById[cue.cueId] = cue
	end

	for _, region in ipairs(regions) do
		local parsed = H.parseCueRegionName(region.name)
		region.parsedName = parsed
		if not parsed or not expectedById[parsed.cueId] then
			table.insert(result.unmatched, region)
		else
			local previous = regionById[parsed.cueId]
			if previous then
				local duplicate = result.duplicates[parsed.cueId]
				if not duplicate then
					duplicate = { previous }
					result.duplicates[parsed.cueId] = duplicate
				end
				table.insert(duplicate, region)
			else
				regionById[parsed.cueId] = region
				local expected = expectedById[parsed.cueId]
				region.cue = expected
				if parsed.normalizedVersion ~= expected.normalizedVersion then
					region.versionMismatch = true
					table.insert(result.versionMismatches, region)
				else
					region.versionMismatch = false
					table.insert(result.matched, region)
				end
			end
		end
	end

	for _, cue in ipairs(cues) do
		if not regionById[cue.cueId] then
			table.insert(result.missing, cue)
		end
	end
	return result
end

---Formats cue/version identifiers for user-facing lists.
---@param cues table[]
---@return string
function H.cueList(cues)
	local labels = {}
	for _, cue in ipairs(cues) do
		table.insert(labels, cue.cueId .. "_" .. cue.version)
	end
	return table.concat(labels, ", ")
end

---Gets the EXPO project root from a saved Cue or Assembly project path.
---@param projectPath string
---@return string|nil
function H.getExpoRoot(projectPath)
	local normalized = tostring(projectPath or ""):gsub("\\", "/")
	local projectFolder = normalized:match("^(.*)/[^/]+$")
	return projectFolder and projectFolder:match("^(.*)/[^/]+$")
end

---Runs shared Cue-render safety checks and displays a user-facing error when blocked.
---@param messages table EXPO Messages module
---@param title string Dialog title
---@return ExpoReport|nil report
function H.cueRenderPreflight(messages, title)
	local valid, report = H.validateCue()
	if not valid then
		local manual, fixable = messages.collectIssues(report)
		local detail = messages.buildIssueText(manual, fixable)
		if detail == "" then
			detail = "The current project does not pass EXPO Cue validation."
		end
		reaper.ShowMessageBox(messages.withFrameRate(detail, report), title, 0)
		return nil
	end

	local fps = H.compareCueAssemblyFrameRate()
	if not fps.matches then
		local details = {
			cue_not_saved = "Save the current Cue project before rendering.",
			invalid_cue_project = "The current project is not a valid saved Cue project.",
			assembly_missing = "The paired Assembly project is missing:\n" .. tostring(fps.assemblyPath),
			assembly_needs_save = "The paired Assembly project has unsaved changes. Save it and run this action again.",
			temporary_tab_failed = "Could not safely create a temporary project tab to inspect the paired Assembly.",
			assembly_load_failed = "Could not load or inspect the paired Assembly.\n\n"
				.. tostring(fps.detail or fps.assemblyPath),
			cleanup_failed = "The FPS check could not safely clean up its temporary project tab.\n\n"
				.. tostring(fps.detail),
		}
		if fps.status == "mismatch" then
			details.mismatch = string.format(
				"Cue and Assembly FPS/drop-frame settings differ.\n\nCue: %.3f fps (%s)\nAssembly: %.3f fps (%s)\n\nCorrect the project settings, then run this action again.",
				fps.cueFrameRate,
				fps.cueDropFrame and "DF" or "NDF",
				fps.assemblyFrameRate,
				fps.assemblyDropFrame and "DF" or "NDF"
			)
		end
		reaper.ShowMessageBox(
			details[fps.status] or ("Cue/Assembly FPS preflight failed: " .. tostring(fps.status)),
			title,
			0
		)
		return nil
	end
	return report
end

---Returns the first ruler lane with the requested exact name.
---@param name string
---@return ExpoRulerLane|nil
function H.getRulerLane(name)
	for _, lane in ipairs(scanRulerLanes()) do
		if lane.name == name then
			return lane
		end
	end
	return nil
end

---Collects regions assigned to a named ruler lane (not ordinary timeline regions).
---@param laneName string
---@param project number
---@return table[] regions
function H.getRegionsOnRulerLane(laneName, project)
	local lane = H.getRulerLane(laneName)
	if not lane then
		return {}
	end

	local regions = {}
	for index = 0, reaper.GetNumRegionsOrMarkers(project) - 1 do
		local marker = reaper.GetRegionOrMarker(project, index, "")
		if
			marker
			and reaper.GetRegionOrMarkerInfo_Value(project, marker, "B_ISREGION") == 1
			and reaper.GetRegionOrMarkerInfo_Value(project, marker, "I_LANENUMBER") == lane.index
		then
			local _, name = reaper.GetSetRegionOrMarkerInfo_String(project, marker, "P_NAME", "", false)
			local _, guid = reaper.GetSetRegionOrMarkerInfo_String(project, marker, "GUID", "", false)
			table.insert(regions, {
				marker = marker,
				guid = guid,
				internalIndex = reaper.GetRegionOrMarkerInfo_Value(project, marker, "I_INDEX"),
				laneIndex = lane.index,
				name = name,
				startPos = reaper.GetRegionOrMarkerInfo_Value(project, marker, "D_STARTPOS"),
				endPos = reaper.GetRegionOrMarkerInfo_Value(project, marker, "D_ENDPOS"),
			})
		end
	end
	table.sort(regions, function(a, b)
		if a.startPos == b.startPos then
			return a.endPos < b.endPos
		end
		return a.startPos < b.startPos
	end)
	return regions
end

---Calculates outward frame alignment without mutating the project: start rounds earlier, end rounds later.
---@param startPos number
---@param endPos number
---@param frameRate number
---@return number alignedStart, number alignedEnd, boolean changed
function H.alignRegionToFrames(startPos, endPos, frameRate)
	if type(frameRate) ~= "number" or frameRate <= 0 then
		return startPos, endPos, false
	end
	local epsilon = 1e-7
	local startFrame = math.floor(startPos * frameRate + epsilon)
	local endFrame = math.ceil(endPos * frameRate - epsilon)
	local alignedStart = startFrame / frameRate
	local alignedEnd = endFrame / frameRate
	local changed = math.abs(alignedStart - startPos) > 1e-8 or math.abs(alignedEnd - endPos) > 1e-8
	return alignedStart, alignedEnd, changed
end

---Formats project time as timecode, optionally using filename-style dot separators.
---@param position number
---@param filenameStyle boolean|nil
---@return string
function H.formatTimecode(position, filenameStyle)
	local text = reaper.format_timestr_pos(position, "", 5)
	if filenameStyle then
		text = text:gsub(":", ".")
	end
	return text
end

---Parses an EXPO audio-preview filename for strict existing-version conflict checks.
---@param fileName string
---@return table|nil parsed
function H.parsePreviewFilename(fileName)
	local sourceName = tostring(fileName or "")
	local prefix, cueId, version, hh, mm, ss, ff = sourceName:match(
		"^([^_]+)_([^_]+)_[vV](%d+)_[pP][rR][eE][vV][iI][eE][wW]_[tT][cC]%-(%d+)%.(%d+)%.(%d+)%.(%d+)%.[mM][pP]3$"
	)
	if not prefix or not cueId:match("^%d+[mM]%d+$") then
		return nil
	end
	local timecode = table.concat({ hh, mm, ss, ff }, ".")
	return {
		prefix = prefix,
		cueId = cueId,
		version = "v" .. version,
		versionDigits = version,
		normalizedVersion = H.normalizeVersion(version),
		timecode = timecode,
		startPosition = r.parse_timestr_pos(timecode:gsub("%.", ":"), 5),
		fileName = sourceName,
	}
end

---Parses an EXPO pre-mix stem WAV filename.
---@param fileName string
---@return table|nil parsed
function H.parsePremixFilename(fileName)
	local sourceName = tostring(fileName or "")
	local prefix, cueId, version, stem, hh, mm, ss, ff = sourceName:match(
		"^([^_]+)_([^_]+)_[vV](%d+)_([^_]+)_[pP][rR][eE]%-[mM][iI][xX]_[tT][cC]%-(%d+)%.(%d+)%.(%d+)%.(%d+)%.[wW][aA][vV]$"
	)
	if not prefix or not cueId:match("^%d+[mM]%d+$") then
		return nil
	end
	local timecode = table.concat({ hh, mm, ss, ff }, ".")
	return {
		prefix = prefix,
		cueId = cueId,
		version = "v" .. version,
		versionDigits = version,
		normalizedVersion = H.normalizeVersion(version),
		stem = stem,
		timecode = timecode,
		startPosition = r.parse_timestr_pos(timecode:gsub("%.", ":"), 5),
		fileName = sourceName,
	}
end

---Finds existing pre-mix files for a cue/version, treating leading-zero versions as equivalent.
---@param directory string
---@param prefix string
---@param cue table
---@return string[] paths
function H.findPremixVersionConflicts(directory, prefix, cue)
	local matches = {}
	local index = 0
	while true do
		local fileName = r.EnumerateFiles(directory, index)
		if not fileName then
			break
		end
		local parsed = H.parsePremixFilename(fileName)
		if
			parsed
			and H.normalizePath(parsed.prefix) == H.normalizePath(prefix)
			and H.normalizePath(parsed.cueId) == H.normalizePath(cue.cueId)
			and parsed.normalizedVersion == cue.normalizedVersion
		then
			table.insert(matches, directory .. "/" .. fileName)
		end
		index = index + 1
	end
	return matches
end

---Returns a project track by its complete folder path, such as "CUES/Preview".
---@param path string
---@return MediaTrack|nil track
function H.getTrackByPath(path)
	local info = getTrackPaths()[path]
	return info and r.GetTrack(0, info.index) or nil
end

---Returns the fixed-lane index whose lane name exactly matches the supplied version name.
---@param track MediaTrack
---@param versionName string
---@return number|nil laneIndex
function H.getVersionLaneIndex(track, versionName)
	local laneCount = math.floor(r.GetMediaTrackInfo_Value(track, "I_NUMFIXEDLANES") or 0)
	for laneIndex = 0, laneCount - 1 do
		local _, laneName = r.GetSetMediaTrackInfo_String(track, "P_LANENAME:" .. laneIndex, "", false)
		if laneName == versionName then
			return laneIndex
		end
	end
	return nil
end

---Snapshots the fixed-lane play state of a track.
---@param track MediaTrack
---@return table state
function H.getLanePlayState(track)
	local allLanesPlay = r.GetMediaTrackInfo_Value(track, "C_ALLLANESPLAY")
	local state = {
		allLanesPlay = tonumber(allLanesPlay) or allLanesPlay,
		lanes = {},
	}
	local laneCount = math.floor(r.GetMediaTrackInfo_Value(track, "I_NUMFIXEDLANES") or 0)
	for laneIndex = 0, laneCount - 1 do
		local value = r.GetMediaTrackInfo_Value(track, "C_LANEPLAYS:" .. laneIndex)
		state.lanes[laneIndex] = tonumber(value) or value
	end
	return state
end

---Makes one fixed lane play exclusively and verifies the result.
---@param track MediaTrack
---@param laneIndex number
---@return boolean success, string|nil error
function H.setLanePlayExclusive(track, laneIndex)
	local laneCount = math.floor(r.GetMediaTrackInfo_Value(track, "I_NUMFIXEDLANES") or 0)
	if type(laneIndex) ~= "number" or laneIndex < 0 or laneIndex >= laneCount then
		return false, "The requested version lane does not exist on this track."
	end
	local ok, err = pcall(function()
		r.SetMediaTrackInfo_Value(track, "C_ALLLANESPLAY", 0)
		for index = 0, laneCount - 1 do
			r.SetMediaTrackInfo_Value(track, "C_LANEPLAYS:" .. index, index == laneIndex and 1 or 0)
		end
	end)
	if not ok then
		return false, tostring(err)
	end
	local actual = r.GetMediaTrackInfo_Value(track, "C_LANEPLAYS:" .. laneIndex)
	if tonumber(actual) ~= 1 then
		return false, "REAPER did not retain exclusive lane playback for this version."
	end
	return true
end

---Restores a fixed-lane play state previously returned by H.getLanePlayState.
---@param track MediaTrack
---@param state table|nil
---@return boolean success, string|nil error
function H.restoreLanePlayState(track, state)
	if not state then
		return true
	end
	local ok, err = pcall(function()
		for laneIndex, value in pairs(state.lanes) do
			if value ~= nil then
				r.SetMediaTrackInfo_Value(track, "C_LANEPLAYS:" .. laneIndex, tonumber(value) or value)
			end
		end
		local allLanesPlay = tonumber(state.allLanesPlay)
		if allLanesPlay == 0 or allLanesPlay == 1 then
			r.SetMediaTrackInfo_Value(track, "C_ALLLANESPLAY", allLanesPlay)
		end
	end)
	if not ok then
		return false, tostring(err)
	end
	return true
end

---Collects media sources and the items that reference them for a project.
---@param project ReaProject
---@return table<string, number> sources, table<string, table[]> sourceItems
function H.collectProjectMediaSources(project)
	local sources, sourceItems = {}, {}
	for trackIndex = 0, r.CountTracks(project) - 1 do
		local track = r.GetTrack(project, trackIndex)
		for itemIndex = 0, r.CountTrackMediaItems(track) - 1 do
			local item = r.GetTrackMediaItem(track, itemIndex)
			local take = r.GetActiveTake(item)
			local source = take and r.GetMediaItemTake_Source(take)
			if source then
				local sourcePath = r.GetMediaSourceFileName(source)
				if sourcePath and sourcePath ~= "" then
					local key = H.normalizePath(sourcePath)
					sources[key] = (sources[key] or 0) + 1
					local position = r.GetMediaItemInfo_Value(item, "D_POSITION")
					local length = r.GetMediaItemInfo_Value(item, "D_LENGTH")
					sourceItems[key] = sourceItems[key] or {}
					table.insert(sourceItems[key], {
						item = item,
						track = track,
						startPos = position,
						endPos = position + length,
					})
				end
			end
		end
	end
	return sources, sourceItems
end

---Finds media items on one track whose source path matches the supplied file.
---@param project ReaProject
---@param track MediaTrack
---@param sourcePath string
---@return MediaItem[] items
function H.findSourceItemsOnTrack(project, track, sourcePath)
	local items = {}
	local key = H.normalizePath(sourcePath)
	for itemIndex = 0, r.CountTrackMediaItems(track) - 1 do
		local item = r.GetTrackMediaItem(track, itemIndex)
		local take = r.GetActiveTake(item)
		local source = take and r.GetMediaItemTake_Source(take)
		local path = source and r.GetMediaSourceFileName(source)
		if path and H.normalizePath(path) == key then
			table.insert(items, item)
		end
	end
	return items
end

---Returns the channel count of a media file, or nil when REAPER cannot open it.
---@param path string
---@return number|nil channels
function H.getMediaFileChannelCount(path)
	local source = r.PCM_Source_CreateFromFile(path)
	if not source then
		return nil
	end
	local channels = r.GetMediaSourceNumChannels(source)
	r.PCM_Source_Destroy(source)
	return channels
end

---Returns the saved Cue project files that contain the requested cue/version.
---@param root string EXPO root folder
---@param cueId string
---@param version string
---@return string[] paths
function H.findCueProjectForVersion(root, cueId, version)
	local matches = {}
	local cueFolder = root .. "/03_Cues"
	local wantedCue = H.normalizePath(cueId)
	local wantedVersion = H.normalizeVersion(version)
	local index = 0
	while true do
		local fileName = r.EnumerateFiles(cueFolder, index)
		if not fileName then
			break
		end
		index = index + 1
		if fileName:lower():match("%.rpp$") then
			local parsed = H.parseCueProjectFilename(fileName)
			if parsed then
				for _, cue in ipairs(parsed.cues) do
					if
						H.normalizePath(cue.cueId) == wantedCue
						and cue.normalizedVersion == wantedVersion
					then
						table.insert(matches, cueFolder .. "/" .. fileName)
						break
					end
				end
			end
		end
	end
	return matches
end

---Finds existing preview files for a cue/version, treating leading-zero versions as equivalent.
---@param directory string
---@param prefix string
---@param cue table
---@return string[] paths
function H.findPreviewVersionConflicts(directory, prefix, cue)
	local matches = {}
	local index = 0
	while true do
		local fileName = reaper.EnumerateFiles(directory, index)
		if not fileName then
			break
		end
		local parsed = H.parsePreviewFilename(fileName)
		if
			parsed
			and H.normalizePath(parsed.prefix) == H.normalizePath(prefix)
			and H.normalizePath(parsed.cueId) == H.normalizePath(cue.cueId)
			and parsed.normalizedVersion == cue.normalizedVersion
		then
			table.insert(matches, directory .. "/" .. fileName)
		end
		index = index + 1
	end
	return matches
end

---Parses an EXPO full-mix WAV filename.
---@param fileName string
---@return table|nil parsed
function H.parseFullMixFilename(fileName)
	local sourceName = tostring(fileName or "")
	local prefix, cueId, version, hh, mm, ss, ff = sourceName:match(
		"^([^_]+)_([^_]+)_[vV](%d+)_[fF][uU][lL][lL]%-[mM][iI][xX]_[tT][cC]%-(%d+)%.(%d+)%.(%d+)%.(%d+)%.[wW][aA][vV]$"
	)
	if not prefix or not cueId:match("^%d+[mM]%d+$") then
		return nil
	end
	local timecode = table.concat({ hh, mm, ss, ff }, ".")
	return {
		prefix = prefix,
		cueId = cueId,
		version = "v" .. version,
		versionDigits = version,
		normalizedVersion = H.normalizeVersion(version),
		timecode = timecode,
		startPosition = r.parse_timestr_pos(timecode:gsub("%.", ":"), 5),
		fileName = sourceName,
	}
end

---Parses an EXPO video-preview MP4 filename.
---@param fileName string
---@return table|nil parsed
function H.parseVideoPreviewFilename(fileName)
	local sourceName = tostring(fileName or "")
	local prefix, cueId, version = sourceName:match(
		"^([^_]+)_([^_]+)_[vV](%d+)_[pP][rR][eE][vV][iI][eE][wW]%.[mM][pP]4$"
	)
	if not prefix or not cueId:match("^%d+[mM]%d+$") then
		return nil
	end
	return {
		prefix = prefix,
		cueId = cueId,
		version = "v" .. version,
		versionDigits = version,
		normalizedVersion = H.normalizeVersion(version),
		fileName = sourceName,
	}
end

---Finds files matching a cue/version using a caller-supplied filename parser.
---@param directory string
---@param prefix string
---@param cue table
---@param parser fun(fileName: string): table|nil
---@return string[] paths
local function findVersionedFiles(directory, prefix, cue, parser)
	local matches = {}
	local index = 0
	while true do
		local fileName = r.EnumerateFiles(directory, index)
		if not fileName then
			break
		end
		index = index + 1
		local parsed = parser(fileName)
		if
			parsed
			and H.normalizePath(parsed.prefix) == H.normalizePath(prefix)
			and H.normalizePath(parsed.cueId) == H.normalizePath(cue.cueId)
			and parsed.normalizedVersion == cue.normalizedVersion
		then
			table.insert(matches, directory .. "/" .. fileName)
		end
	end
	return matches
end

---Finds existing full-mix files for a cue/version, treating leading-zero versions as equivalent.
---@param directory string
---@param prefix string
---@param cue table
---@return string[] paths
function H.findFullMixVersionConflicts(directory, prefix, cue)
	return findVersionedFiles(directory, prefix, cue, H.parseFullMixFilename)
end

---Finds existing video-preview files for a cue/version, treating leading-zero versions as equivalent.
---@param directory string
---@param prefix string
---@param cue table
---@return string[] paths
function H.findVideoPreviewConflicts(directory, prefix, cue)
	return findVersionedFiles(directory, prefix, cue, H.parseVideoPreviewFilename)
end

---Applies a batch of region edits as one undoable operation.
---@param edits table[] each entry: region, startPos, endPos, name
---@param description string
---@return boolean success, string|nil error
function H.applyRegionEdits(edits, description)
	if #edits == 0 then
		return true
	end

	local project = reaper.EnumProjects(-1)
	reaper.Undo_BeginBlock2(project)
	reaper.PreventUIRefresh(1)
	local ok, err = xpcall(function()
		for _, edit in ipairs(edits) do
			local marker = edit.region.guid
					and edit.region.guid ~= ""
					and reaper.GetRegionOrMarker(project, -1, edit.region.guid)
				or edit.region.marker
			if not marker then
				error("Could not find region " .. tostring(edit.region.name) .. " while applying edits.")
			end
			if edit.startPos ~= nil then
				reaper.SetRegionOrMarkerInfo_Value(project, marker, "D_STARTPOS", edit.startPos)
			end
			if edit.endPos ~= nil then
				reaper.SetRegionOrMarkerInfo_Value(project, marker, "D_ENDPOS", edit.endPos)
			end
			if edit.name ~= nil then
				local setOk = reaper.GetSetRegionOrMarkerInfo_String(project, marker, "P_NAME", edit.name, true)
				if not setOk then
					error("Could not rename region " .. tostring(edit.region.name) .. ".")
				end
			end
		end
	end, debug.traceback)
	reaper.PreventUIRefresh(-1)
	reaper.UpdateArrange()
	reaper.Undo_EndBlock2(project, description, -1)
	return ok, ok and nil or err
end

function H.cueOrMulticue()
	local _, projectPath = reaper.EnumProjects(-1)
	if not projectPath or projectPath == "" then
		return nil, "Save the current Cue project before rendering."
	end
	return H.parseCueProjectFilename(projectPath)
end

return H
