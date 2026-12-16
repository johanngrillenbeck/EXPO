-- @description EXPO Make project Assembly
-- @author Johann Grillenbeck
-- @about
--   # EXPO: Make project Assembly
--   Validates the current project against the EXPO Assembly spec, fixes all project-level issues and applies Assembly project settings.
-- @links
--   GitHub https://github.com/johanngrillenbeck/EXPO
-- @changelog
--   Added script.
--   Apply Assembly project settings and confirm the default project start time.
-- @noindex

local r = reaper

local TITLE = "EXPO - Make project Assembly"
local MB_OK = 0
local MB_YESNO = 4
local MB_RESULT_YES = 6

-------------------------------------------------------------------------------
-- Module loading
-------------------------------------------------------------------------------

---@param fileName string File inside the Global folder
local function loadGlobal(fileName)
	local info = debug.getinfo(1, "S")
	local scriptPath = info.source:match("^@(.+)$") or ""
	local dir = scriptPath:match("^(.*)[/\\]") or ""
	local root = dir:match("^(.*)[/\\][^/\\]+$") or dir
	local path = root .. "/Global/" .. fileName
	local ok, module = pcall(dofile, path)
	if ok and type(module) == "table" then
		return module
	end
	r.ShowMessageBox("Failed to load " .. path, TITLE, MB_OK)
	return nil
end

local H = loadGlobal("jg_EXPO_Helper.lua")
local Messages = loadGlobal("jg_EXPO_Messages.lua")
if not (H and Messages) then
	return
end
local messages = Messages.messages

-------------------------------------------------------------------------------
-- Core Script
-------------------------------------------------------------------------------

---Asks whether to set 00:59:56:00, unless the project already starts there.
---@return boolean
local function confirmProjectStartTime()
	if H.isProjectStartTimeAtDefault() then
		return false
	end
	local currentTimecode = r.format_timestr_pos(0, "", 5)
	local answer =
		r.ShowMessageBox(string.format(messages.confirmStartTime, currentTimecode), TITLE, MB_YESNO)
	return answer == MB_RESULT_YES
end

---@param errors string[]
---@return string
local function buildSettingsErrorText(errors)
	if not errors or #errors == 0 then
		return ""
	end
	return "\n\n" .. messages.settingsErrorsHeader .. "\n- " .. table.concat(errors, "\n- ")
end

local function main()
	if not H.hasSwsConfigApi() then
		r.ShowMessageBox(messages.swsRequired, TITLE, MB_OK)
		return
	end

	local isValid, report = H.validateAssembly()
	local setStartTime = confirmProjectStartTime()

	if isValid and not setStartTime then
		r.ShowMessageBox(Messages.withFrameRate(messages.valid, report), TITLE, MB_OK)
		return
	end

	local isValidNow, newReport, errors = H.makeValidAssembly(report, { setStartTime = setStartTime })
	local errorText = buildSettingsErrorText(errors)
	if isValidNow then
		r.ShowMessageBox(Messages.withFrameRate(messages.fixed, newReport) .. errorText, TITLE, MB_OK)
	else
		local manual, fixable = Messages.collectIssues(newReport)
		local text = messages.stillInvalid .. "\n\n" .. Messages.buildIssueText(manual, fixable)
		r.ShowMessageBox(Messages.withFrameRate(text, newReport) .. errorText, TITLE, MB_OK)
	end
end

main()
