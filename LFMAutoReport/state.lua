local utils = require("utils")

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
        timelinePinned = false,
        timelineHidden = {},       -- event kind -> true when unchecked in the Timeline
        timelineFilterVersion = 0, -- bumped on every change so the Timeline regroups
        timelineFiltersOpen = false, -- Filters section expanded
    },
    running = {
        isExecuting = false,
        runTimer = 0,
        currentPass = 0,
        -- Built by startReplayJob: one entry per driver per camera.
        passes = {},
    }
}

function STATE.loadSettings()
    STATE.settings.settingsini = ac.INIConfig.load(ac.getFolder(ac.FolderID.ScriptOrigin) .. '/settings.ini', ac.INIFormat.ExtendedIncludes)
    STATE.settings.uiMode = STATE.settings.settingsini:get("UI_OPTIONS", "UI_MODE", "detailed")
    STATE.settings.timelinePinned = STATE.settings.settingsini:get("UI_OPTIONS", "TIMELINE_PINNED", 0) == 1
    STATE.settings.timelineFiltersOpen = STATE.settings.settingsini:get("UI_OPTIONS", "TIMELINE_FILTERS_OPEN", 0) == 1
    for _, kind in ipairs(STATE.settings.settingsini:get("UI_OPTIONS", "TIMELINE_HIDDEN", {})) do
        if kind ~= "" then STATE.settings.timelineHidden[kind] = true end
    end
    STATE.init.incidentDurationSec = STATE.settings.settingsini:get("JOB_SETTINGS", "DEFAULT_DURATION_SECONDS", 7)
end

-- Timeline sidebar stays open after clicking an event. Saved in settings.ini.
function STATE.isTimelinePinned()
    return STATE.settings.timelinePinned
end

function STATE.setTimelinePinned(pinned)
    STATE.settings.timelinePinned = pinned
    STATE.settings.settingsini:setAndSave("UI_OPTIONS", "TIMELINE_PINNED", pinned and 1 or 0)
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

-- Driver 1 follows the focused car, and its start follows the replay unless locked.
function STATE.syncDriver1()
    local d1 = STATE.init.selectedDrivers[1]
    d1.carIndex = ac.getSim().focusedCar
    if STATE.init.driver1StartLocked then return end

    local startSec = utils.replayNowSec()
    local endSec = startSec + STATE.init.incidentDurationSec
    local maxSec = utils.replayMaxSec()
    if maxSec and endSec > maxSec then
        endSec = maxSec
        startSec = math.min(startSec, math.max(0, endSec - MIN_GAP_SEC))
    end
    d1.startSec, d1.endSec = startSec, endSec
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
    end
end

function STATE.adjustEnd(index, deltaSec)
    local d = STATE.init.selectedDrivers[index]
    local endSec = d.endSec + deltaSec
    if not isValidRange(d.startSec, endSec) then return end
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
-- {carIndex = , startSec = , endSec = }, each with its own time range.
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

-- Like findDriverIndex but skips Driver 1, so a car that is both Driver 1 and an
-- added driver still finds its removable entry.
function STATE.findAddedDriverIndex(carIndex)
    for i = 2, #STATE.init.selectedDrivers do
        if STATE.init.selectedDrivers[i].carIndex == carIndex then return i end
    end
    return nil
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

function STATE.initializeCapturePass()
    local pass = STATE.currentPassInfo()
    local sim = ac.getSim()

    if STATE.init.showDriverNames and not sim.driverNamesShown then
        ac.trySimKeyPressCommand("Driver Names", false)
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

    if sim.replayPlaybackRate < 1 then
        ac.trySimKeyPressCommand("Pause Replay")
    end

    STATE.running.currentPass = 0
    STATE.running.isExecuting = true
end

function STATE.cleanup()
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
