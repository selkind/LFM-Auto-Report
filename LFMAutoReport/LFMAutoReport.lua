-- ReplayAutomator.lua
-- Automated Replay Video Capture for Assetto Corsa & Content Manager (CSP)

local state = require("state")
state.loadSettings()
local view = require("view")
local utils = require("utils")
local timeline = require("timeline")
local conditions = require("conditions")
local recorder = require("recorder")

-- Right after a seek the replay can still report the previous frame for a moment,
-- so a pass doesn't check its end time until it has run this long.
local SEEK_SETTLE_SEC = 0.25
-- Hard timeout per pass: its length plus this buffer.
local PASS_TIMEOUT_BUFFER_SEC = 5.0
-- Longest wait for OBS to start or finish a recording before the capture is cancelled. The first
-- start includes starting OBS if needed and switching it to the app's profile and scene collection.
local RECORD_START_TIMEOUT_SEC = 90
local RECORD_STOP_TIMEOUT_SEC = 30

function windowMain()
    view.render()
end

function windowPlaybackList()
    view.renderPlaybackList()
end

function windowPlaybackRelative()
    view.renderPlaybackRelative()
end

function windowPlaybackInputs()
    view.renderPlaybackInputs()
end

local function nextPass()
    state.running.currentPass = state.running.currentPass + 1
    if state.running.currentPass > #state.running.passes then
        ac.log("All replay passes completed.")
        state.cleanup()
        return
    end
    state.initializeCapturePass()
end

-- With OBS recording on, the capture is one video. The first pass waits paused on its first
-- frame until OBS is recording, which then runs through every pass; after the last one the
-- capture waits until OBS has finished the file. Returns true while waiting.
local function updateRecording(dt)
    local r = state.running
    local phase = r.recordPhase
    if not phase then return false end
    r.recordWait = r.recordWait + dt

    if phase == "settling" then
        -- Let the seek land so the lap counter and the first recorded frame are the pass's own.
        if r.recordWait < SEEK_SETTLE_SEC then return true end
        r.recordPhase, r.recordWait = "starting", 0
        recorder.startRecording(function(ok, err)
            if r.recordPhase ~= "starting" then return end
            if not ok then
                state.emergencyAbort("OBS: " .. tostring(err))
                return
            end
            r.recordPhase = nil
            r.runTimer = 0
            state.setReplayPaused(false)
        end)
    elseif phase == "starting" and r.recordWait > RECORD_START_TIMEOUT_SEC then
        state.emergencyAbort("OBS did not start recording")
    elseif phase == "stopping" and r.recordWait > RECORD_STOP_TIMEOUT_SEC then
        state.emergencyAbort("OBS did not finish the recording")
    end
    return true
end

local function finishPass()
    local r = state.running
    if not r.recording or r.currentPass < #r.passes then
        nextPass()
        return
    end
    state.setReplayPaused(true)
    r.recordPhase, r.recordWait = "stopping", 0
    recorder.stopRecording(function(ok, err)
        if r.recordPhase ~= "stopping" then return end
        r.recordPhase = nil
        if not ok then
            state.emergencyAbort("OBS: " .. tostring(err))
            return
        end
        nextPass()
    end)
end

function script.update(dt)
    conditions.update(dt)
    state.updateReplayPause()
    view.update()

    if not state.running.isExecuting then
        -- The replay file scan runs a few milliseconds per frame, only while not recording.
        timeline.update()
        return
    end

    if state.running.currentPass == 0 then
        nextPass()
        return
    end

    local pass = state.currentPassInfo()
    if updateRecording(dt) then return end
    state.running.runTimer = state.running.runTimer + dt

    -- Safeguard: if the replay stalls (paused, seek failed), abort instead of hanging.
    if state.running.runTimer > (pass.endSec - pass.startSec) + PASS_TIMEOUT_BUFFER_SEC then
        state.emergencyAbort("Recording pass timed out")
        return
    end

    if state.running.runTimer >= SEEK_SETTLE_SEC and utils.replayNowSec() >= pass.endSec then
        finishPass()
    end
end
