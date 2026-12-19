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
    STATE.init.incidentDurationSec = STATE.settings.settingsini:get("JOB_SETTINGS", "DEFAULT_DURATION_SECONDS", 7)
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

-- Sets up the perspective view for an incident. Driver 1 (the focused car) goes back to
-- following the replay, with driver1Length as its length (the caller jumps the replay to
-- Driver 1's start). The added drivers are replaced by `others`, a list of
-- {carIndex = , startSec = , endSec = }, each with its own time range.
function STATE.setIncidentPerspectives(driver1Length, others)
    STATE.setDriver1Locked(false)
    STATE.init.incidentDurationSec = math.max(MIN_GAP_SEC, driver1Length)
    for i = #STATE.init.selectedDrivers, 2, -1 do
        table.remove(STATE.init.selectedDrivers, i)
    end
    local maxSec = utils.replayMaxSec()
    for _, o in ipairs(others) do
        local startSec = math.max(0, o.startSec)
        local endSec = math.max(startSec + MIN_GAP_SEC, o.endSec)
        if maxSec and endSec > maxSec then endSec = maxSec end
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
