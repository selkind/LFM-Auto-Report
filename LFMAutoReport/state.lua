local STATE = {
    init = {
        driverNamesShownBeforeTrigger = false,
        reportStartSec = 0,
        selectedDrivers = {
            {ac.getSim().focusedCar, {ac.CameraMode.Drivable, ac.DrivableCamera.Chase2}},
            {ac.getSim().focusedCar, {ac.CameraMode.Cockpit, nil}},
            {1, {ac.CameraMode.Drivable, ac.DrivableCamera.Chase2}},
            {1, {ac.CameraMode.Cockpit, nil}},
        },
        incidentDurationSec = 7,
        reportDurationSec = 0,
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
    }
}

function STATE.loadSettings()
    STATE.settings.settingsini = ac.INIConfig.load(ac.getFolder(ac.FolderID.ScriptOrigin) .. '/settings.ini', ac.INIFormat.ExtendedIncludes)
    STATE.settings.uiMode = STATE.settings.settingsini:get("UI_OPTIONS", "UI_MODE", "detailed")
    STATE.init.incidentDurationSec = STATE.settings.settingsini:get("JOB_SETTINGS", "DEFAULT_DURATION_SECONDS", 7)
end

function STATE.emergencyAbort(reason)
    ac.log("Job Cancelled: " .. (reason or "User Requested"))
    STATE.cleanup()
end

function STATE.initializeCapturePass()
    local carIndex = STATE.init.selectedDrivers[STATE.running.currentPass][1]
    local cams = STATE.init.selectedDrivers[STATE.running.currentPass][2]

    local sim = ac.getSim()

    if STATE.init.showDriverNames and not sim.driverNamesShown then
        ac.trySimKeyPressCommand("Driver Names", false)
    end

    ac.setReplayPosition(STATE.init.reportStartSec, 0)
    ac.focusCar(carIndex)
    ac.setCurrentCamera(cams[1])
    if cams[1] == ac.CameraMode.Drivable then
        ac.setCurrentDrivableCamera(cams[2])
    end

    STATE.running.isExecuting = true
    STATE.running.runTimer = 0
end

function STATE.startReplayJob()
    if STATE.running.isExecuting then return end
    
    local sim = ac.getSim()
    STATE.init.reportStartSec = sim.replayCurrentFrame

    STATE.init.driverNamesShownBeforeTrigger = sim.driverNamesShown
    if sim.driverNamesShown ~= STATE.init.showDriverNames then
        ac.trySimKeyPressCommand("Driver Names")
    end
    
    STATE.init.selectedDrivers[1][1] = sim.focusedCar
    STATE.init.selectedDrivers[2][1] = sim.focusedCar
    STATE.init.originalCam = sim.cameraMode
    STATE.init.originalDrivableCam = sim.driveableCameraMode
    
    STATE.init.reportDurationSec = #STATE.init.selectedDrivers * STATE.init.incidentDurationSec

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

    ac.focusCar(STATE.init.selectedDrivers[1][1])
    ac.setCurrentCamera(STATE.init.originalCam)
    if STATE.init.originalCam == ac.CameraMode.Drivable then
        ac.setCurrentDrivableCamera(STATE.init.originalDrivableCam)
    end

    ac.setReplayPosition(STATE.init.reportStartSec, 0)
    -- some of these might be redundant with startReplayJob
    STATE.running.isExecuting = false
    STATE.running.runTimer = 0
    STATE.running.currentPass = 0
end

return STATE