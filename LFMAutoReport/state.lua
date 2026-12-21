local utils = require("utils")
local conditions = require("conditions")
local recorder = require("recorder")
local scan = require("replayscan")

-- Smallest allowed gap between a driver's start and end, and the +/- step, in seconds.
local MIN_GAP_SEC = 1
local STEP_SEC = 1

local function newCameras()
    return {
        {mode = ac.CameraMode.Drivable, drivable = ac.DrivableCamera.Chase2},
        {mode = ac.CameraMode.Cockpit, drivable = nil},
    }
end

local function newDriver(carIndex, startSec, endSec)
    return {
        carIndex = carIndex,
        startSec = startSec, -- replay time in seconds
        endSec = endSec,     -- replay time in seconds
        cameras = newCameras(), -- each camera is one capture pass over startSec..endSec
    }
end

local STATE = {
    STEP_SEC = STEP_SEC,
    init = {
        driverNamesShownBeforeTrigger = false,
        -- Replay frame the user was on when capture started; restored afterwards.
        returnFrame = 0,
        -- selectedDrivers[1] is Driver 1, the focused car. Its start follows the replay
        -- until locked; the others keep the times they were given when added.
        selectedDrivers = {
            newDriver(ac.getSim().focusedCar, 0, 7),
        },
        driver1StartLocked = false,
        -- Driver 1's length (end - start) while its start is unlocked.
        incidentDurationSec = 7,
        showDriverNames = true,
        originalCam = ac.CameraMode.Cockpit,
        originalDrivableCam = ac.DrivableCamera.Chase2,
    },
    settings = {
        settingsini = nil,
        uiMode = "detailed",
        timelineHidden = {},       -- event kind -> true when unchecked in the Timeline
        timelineFilterVersion = 0, -- bumped on every change so the Timeline regroups
        timelineFiltersOpen = false, -- Filters section expanded
        showPlaybackRelative = true, -- Relative window during playback
        showPlaybackInputs = true,   -- driver inputs window during playback
        playbackPlaced = {},         -- playback window ID -> true once given its first position
        inputsScale = 1,             -- driver input tile scale, set by resizing its window
        inputsColumns = 2,           -- driver input tiles per row
    },
    running = {
        isExecuting = false,
        runTimer = 0,
        currentPass = 0,
        -- Built by startReplayJob: one entry per driver per camera.
        passes = {},
        -- Recording each pass with OBS (recorder.lua); never for previews.
        recording = false,
        -- nil while the pass plays, else settling | starting | stopping (waiting on OBS).
        recordPhase = nil,
        recordWait = 0,
    }
}

function STATE.loadSettings()
    STATE.settings.settingsini = ac.INIConfig.load(ac.getFolder(ac.FolderID.ScriptOrigin) .. '/settings.ini', ac.INIFormat.ExtendedIncludes)
    STATE.settings.uiMode = STATE.settings.settingsini:get("UI_OPTIONS", "UI_MODE", "detailed")
    STATE.settings.timelineFiltersOpen = STATE.settings.settingsini:get("UI_OPTIONS", "TIMELINE_FILTERS_OPEN", 0) == 1
    for _, kind in ipairs(STATE.settings.settingsini:get("UI_OPTIONS", "TIMELINE_HIDDEN", {})) do
        if kind ~= "" then STATE.settings.timelineHidden[kind] = true end
    end
    STATE.init.incidentDurationSec = STATE.settings.settingsini:get("JOB_SETTINGS", "DEFAULT_DURATION_SECONDS", 7)
    conditions.setEnabled(STATE.settings.settingsini:get("UI_OPTIONS", "CLEAR_CONDITIONS", 0) == 1)
    STATE.settings.showPlaybackRelative = STATE.settings.settingsini:get("UI_OPTIONS", "PLAYBACK_RELATIVE", 1) == 1
    STATE.settings.showPlaybackInputs = STATE.settings.settingsini:get("UI_OPTIONS", "PLAYBACK_INPUTS", 1) == 1
    for _, id in ipairs(STATE.settings.settingsini:get("UI_OPTIONS", "PLAYBACK_PLACED", {})) do
        if id ~= "" then STATE.settings.playbackPlaced[id] = true end
    end
    STATE.settings.inputsScale = STATE.settings.settingsini:get("UI_OPTIONS", "PLAYBACK_INPUTS_SCALE", 1)
    STATE.settings.inputsColumns = STATE.settings.settingsini:get("UI_OPTIONS", "PLAYBACK_INPUTS_COLUMNS", 2)
    recorder.loadSettings(STATE.settings.settingsini)
    scan.setDebugLog(STATE.settings.settingsini:get("DEBUG", "SCAN_LOG", 0) == 1)
end

-- Driver input tile scale and tiles per row, from the user's last resize of the Inputs window.
-- columns is nil when the resize showed one tile, which says nothing about how to lay out several.
function STATE.setInputsLayout(scale, columns)
    STATE.settings.inputsScale = scale
    STATE.settings.settingsini:set("UI_OPTIONS", "PLAYBACK_INPUTS_SCALE", math.floor(scale * 1000 + 0.5) / 1000)
    if columns then
        STATE.settings.inputsColumns = columns
        STATE.settings.settingsini:set("UI_OPTIONS", "PLAYBACK_INPUTS_COLUMNS", columns)
    end
    STATE.settings.settingsini:save()
end

-- Playback windows get a default position the first time they open; after that CSP remembers
-- wherever the user puts them. Saved in settings.ini so it happens only once.
function STATE.markPlaybackPlaced(id)
    STATE.settings.playbackPlaced[id] = true
    local list = {}
    for placed in pairs(STATE.settings.playbackPlaced) do table.insert(list, placed) end
    table.sort(list)
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "PLAYBACK_PLACED", list)
end

-- Optional playback windows: the Relative leaderboard and the driver inputs. Saved in settings.ini.
function STATE.setShowPlaybackRelative(on)
    STATE.settings.showPlaybackRelative = on
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "PLAYBACK_RELATIVE", on and 1 or 0)
end

function STATE.setShowPlaybackInputs(on)
    STATE.settings.showPlaybackInputs = on
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "PLAYBACK_INPUTS", on and 1 or 0)
end

-- Clear weather and noon sun for the replay. Saved in settings.ini.
function STATE.isClearConditions()
    return conditions.isEnabled()
end

function STATE.setClearConditions(on)
    conditions.setEnabled(on)
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "CLEAR_CONDITIONS", on and 1 or 0)
end

-- Record each pass with OBS, and the folder recordings go to. Saved in settings.ini.
function STATE.isObsRecording()
    return recorder.isEnabled()
end

function STATE.setObsRecording(on)
    recorder.setEnabled(on)
end

function STATE.isObsInstalled()
    return recorder.isObsInstalled()
end

-- The folder as set, "" for the default (see STATE.defaultObsDirectory).
function STATE.getObsDirectory()
    return recorder.directory
end

function STATE.setObsDirectory(dir)
    recorder.setDirectory(dir)
end

function STATE.defaultObsDirectory()
    return recorder.defaultDirectory()
end

function STATE.setTimelineFiltersOpen(open)
    if STATE.settings.timelineFiltersOpen == open then return end
    STATE.settings.timelineFiltersOpen = open
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "TIMELINE_FILTERS_OPEN", open and 1 or 0)
end

-- Event types shown in the Timeline. Unchecked ones are saved in settings.ini.
function STATE.isEventKindShown(kind)
    return not STATE.settings.timelineHidden[kind]
end

function STATE.setEventKindShown(kind, shown)
    local hidden = STATE.settings.timelineHidden
    hidden[kind] = not shown or nil
    STATE.settings.timelineFilterVersion = STATE.settings.timelineFilterVersion + 1
    local list = {}
    for k in pairs(hidden) do list[#list + 1] = k end
    table.sort(list)
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "TIMELINE_HIDDEN", #list > 0 and list or "")
end

------------------------------------------------------------------------------
-- Start/end times
------------------------------------------------------------------------------

local function isValidRange(startSec, endSec)
    local maxSec = utils.replayMaxSec()
    if startSec < 0 then return false end
    if maxSec and endSec > maxSec then return false end
    return endSec - startSec >= MIN_GAP_SEC
end

-- With only two drivers, Driver 2 shares Driver 1's start and end; its own times can be
-- adjusted only once a third driver is added.
function STATE.isDriver2Linked()
    return #STATE.init.selectedDrivers == 2
end

-- Driver 1 follows the focused car, and its start follows the replay unless locked.
-- Driver 2 follows Driver 1's times while linked.
function STATE.syncDriver1()
    local drivers = STATE.init.selectedDrivers
    local d1 = drivers[1]
    d1.carIndex = ac.getSim().focusedCar

    if not STATE.init.driver1StartLocked then
        local startSec = utils.replayNowSec()
        local endSec = startSec + STATE.init.incidentDurationSec
        local maxSec = utils.replayMaxSec()
        if maxSec and endSec > maxSec then
            endSec = maxSec
            startSec = math.min(startSec, math.max(0, endSec - MIN_GAP_SEC))
        end
        d1.startSec, d1.endSec = startSec, endSec
    end

    if STATE.isDriver2Linked() then
        drivers[2].startSec, drivers[2].endSec = d1.startSec, d1.endSec
    end
end

function STATE.setDriver1Locked(locked)
    if STATE.init.driver1StartLocked == locked then return end
    STATE.init.driver1StartLocked = locked
    if not locked then
        -- Keep Driver 1's current length when it goes back to following the replay.
        local d1 = STATE.init.selectedDrivers[1]
        STATE.init.incidentDurationSec = d1.endSec - d1.startSec
    end
end

function STATE.adjustStart(index, deltaSec)
    local d = STATE.init.selectedDrivers[index]
    if index == 1 then STATE.setDriver1Locked(true) end
    local startSec = d.startSec + deltaSec
    if isValidRange(startSec, d.endSec) then
        d.startSec = startSec
    elseif deltaSec > 0 and isValidRange(startSec, d.endSec + deltaSec) then
        -- Start + with End right behind: End moves too, keeping the length.
        d.startSec, d.endSec = startSec, d.endSec + deltaSec
    end
end

function STATE.adjustEnd(index, deltaSec)
    local d = STATE.init.selectedDrivers[index]
    local endSec = d.endSec + deltaSec
    if not isValidRange(d.startSec, endSec) then
        -- End − with Start right ahead: Start moves too, keeping the length. For Driver 1
        -- that locks Start, as moving it by hand does.
        local startSec = d.startSec + deltaSec
        if deltaSec < 0 and isValidRange(startSec, endSec) then
            if index == 1 then STATE.setDriver1Locked(true) end
            d.startSec, d.endSec = startSec, endSec
        end
        return
    end
    if index == 1 and not STATE.init.driver1StartLocked then
        -- Unlocked: End sets the length, which syncDriver1 keeps as Start moves.
        STATE.init.incidentDurationSec = endSec - d.startSec
    end
    d.endSec = endSec
end

------------------------------------------------------------------------------
-- Drivers
------------------------------------------------------------------------------

-- New drivers copy Driver 1's times once; later changes to Driver 1 don't carry over.
function STATE.addDriver(carIndex)
    local d1 = STATE.init.selectedDrivers[1]
    table.insert(STATE.init.selectedDrivers, newDriver(carIndex, d1.startSec, d1.endSec))
end

-- Sets up the perspective view for an incident. Driver 1 (the focused car) gets
-- d1StartSec to d1EndSec with its start locked, so moving around the replay to check the
-- incident doesn't shift it. The added drivers are replaced by `others`, a list of
-- {carIndex = , startSec = , endSec = }, each with its own time range (a lone other
-- driver is linked to Driver 1's range instead; see isDriver2Linked).
function STATE.setIncidentPerspectives(d1StartSec, d1EndSec, others)
    local maxSec = utils.replayMaxSec()
    local function clamp(startSec, endSec)
        startSec = math.max(0, startSec)
        endSec = math.max(startSec + MIN_GAP_SEC, endSec)
        if maxSec and endSec > maxSec then endSec = maxSec end
        return startSec, endSec
    end

    local d1 = STATE.init.selectedDrivers[1]
    d1.carIndex = ac.getSim().focusedCar
    d1.startSec, d1.endSec = clamp(d1StartSec, d1EndSec)
    STATE.init.incidentDurationSec = d1.endSec - d1.startSec
    STATE.setDriver1Locked(true)

    for i = #STATE.init.selectedDrivers, 2, -1 do
        table.remove(STATE.init.selectedDrivers, i)
    end
    for _, o in ipairs(others) do
        local startSec, endSec = clamp(o.startSec, o.endSec)
        table.insert(STATE.init.selectedDrivers, newDriver(o.carIndex, startSec, endSec))
    end
end

-- Index of the car in selectedDrivers (1 = Driver 1), or nil if it isn't selected.
function STATE.findDriverIndex(carIndex)
    for i, d in ipairs(STATE.init.selectedDrivers) do
        if d.carIndex == carIndex then return i end
    end
    return nil
end

-- How many added perspectives (Driver 2 onwards) show this car; a car can be added more than once.
function STATE.countAddedDriver(carIndex)
    local count = 0
    for i = 2, #STATE.init.selectedDrivers do
        if STATE.init.selectedDrivers[i].carIndex == carIndex then count = count + 1 end
    end
    return count
end

function STATE.isDriverSelected(carIndex)
    return STATE.findDriverIndex(carIndex) ~= nil
end

function STATE.removeDriver(index)
    if index > 1 then
        table.remove(STATE.init.selectedDrivers, index)
    end
end

-- Moves an added driver so it plays at position `to` (Driver 1 always stays first).
function STATE.moveDriver(from, to)
    local list = STATE.init.selectedDrivers
    to = math.max(2, math.min(#list, to))
    if from < 2 or from > #list or from == to then return end
    table.insert(list, to, table.remove(list, from))
end

------------------------------------------------------------------------------
-- Capture
------------------------------------------------------------------------------

function STATE.emergencyAbort(reason)
    ac.log("Job Cancelled: " .. (reason or "User Requested"))
    STATE.cleanup()
end

function STATE.currentPassInfo()
    return STATE.running.passes[STATE.running.currentPass]
end

-- "Pause Replay" toggles, so press it only when the replay isn't already in the wanted state.
-- Any nonzero rate counts as moving: rewinding reports a negative rate.
function STATE.setReplayPaused(paused)
    if paused == (ac.getSim().replayPlaybackRate ~= 0) then
        ac.trySimKeyPressCommand("Pause Replay")
    end
end

-- Pausing out of fast-forward or rewind can take more than one press (the toggle may land
-- on normal playback first), so keep pressing for a few frames until the replay stops.
local PAUSE_TRIES = 4
local PAUSE_GAP_FRAMES = 2  -- let the rate update before judging a press
local pauseTries, pauseGap = 0, 0

function STATE.requestReplayPause()
    pauseTries, pauseGap = PAUSE_TRIES, 0
    STATE.updateReplayPause()
end

function STATE.updateReplayPause()
    if pauseTries <= 0 then return end
    if ac.getSim().replayPlaybackRate == 0 then
        pauseTries = 0
        return
    end
    if pauseGap > 0 then
        pauseGap = pauseGap - 1
        return
    end
    ac.trySimKeyPressCommand("Pause Replay")
    pauseTries = pauseTries - 1
    pauseGap = PAUSE_GAP_FRAMES
end

function STATE.initializeCapturePass()
    local pass = STATE.currentPassInfo()
    local sim = ac.getSim()

    if STATE.init.showDriverNames and not sim.driverNamesShown then
        ac.trySimKeyPressCommand("Driver Names", false)
    end

    if STATE.running.recording and not recorder.isRecording() then
        -- Hold the first frame until OBS is recording; the main loop resumes the replay.
        STATE.setReplayPaused(true)
        STATE.running.recordPhase = "settling"
        STATE.running.recordWait = 0
    end

    ac.setReplayPosition(utils.secToFrame(pass.startSec), 0)
    ac.focusCar(pass.carIndex)
    ac.setCurrentCamera(pass.camera.mode)
    if pass.camera.mode == ac.CameraMode.Drivable then
        ac.setCurrentDrivableCamera(pass.camera.drivable)
    end

    STATE.running.isExecuting = true
    STATE.running.runTimer = 0
end

-- onlyDriver: build passes for just that selectedDrivers index (a preview), or all if nil.
local function buildPasses(onlyDriver)
    local passes = {}
    for driverIndex, d in ipairs(STATE.init.selectedDrivers) do
        for _, cam in ipairs((onlyDriver == nil or onlyDriver == driverIndex) and d.cameras or {}) do
            table.insert(passes, {
                driverIndex = driverIndex,
                carIndex = d.carIndex,
                camera = cam,
                startSec = d.startSec,
                endSec = d.endSec,
            })
        end
    end
    return passes
end

-- previewDriver: a selectedDrivers index to play just that driver's perspective, exactly as
-- it would be recorded; nil to play every driver for the real capture.
function STATE.startReplayJob(previewDriver)
    if STATE.running.isExecuting then return end
    STATE.running.previewDriver = previewDriver

    STATE.syncDriver1()
    local sim = ac.getSim()
    STATE.init.returnFrame = sim.replayCurrentFrame

    STATE.init.driverNamesShownBeforeTrigger = sim.driverNamesShown
    if sim.driverNamesShown ~= STATE.init.showDriverNames then
        ac.trySimKeyPressCommand("Driver Names")
    end

    STATE.init.originalCam = sim.cameraMode
    STATE.init.originalDrivableCam = sim.driveableCameraMode

    STATE.running.passes = buildPasses(previewDriver)

    STATE.running.recording = previewDriver == nil and recorder.isEnabled()
    STATE.running.recordPhase = nil
    if STATE.running.recording then
        recorder.beginJob(STATE.init.selectedDrivers)
    elseif sim.replayPlaybackRate < 1 then
        ac.trySimKeyPressCommand("Pause Replay")
    end

    STATE.running.currentPass = 0
    STATE.running.isExecuting = true
end

function STATE.cleanup()
    if STATE.running.recording then
        recorder.endJob()
    end
    STATE.running.recording = false
    STATE.running.recordPhase = nil
    STATE.running.recordWait = 0

    if STATE.init.driverNamesShownBeforeTrigger ~= ac.getSim().driverNamesShown then
        ac.trySimKeyPressCommand("Driver Names")
    end

    if ac.getSim().replayPlaybackRate > 0 then
        ac.trySimKeyPressCommand("Pause Replay")
    end

    ac.focusCar(STATE.init.selectedDrivers[1].carIndex)
    ac.setCurrentCamera(STATE.init.originalCam)
    if STATE.init.originalCam == ac.CameraMode.Drivable then
        ac.setCurrentDrivableCamera(STATE.init.originalDrivableCam)
    end

    ac.setReplayPosition(STATE.init.returnFrame, 0)
    STATE.running.isExecuting = false
    STATE.running.runTimer = 0
    STATE.running.currentPass = 0
    STATE.running.passes = {}
    STATE.running.previewDriver = nil
end

return STATE
