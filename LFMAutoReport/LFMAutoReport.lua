-- ReplayAutomator.lua
-- Automated Replay Video Capture for Assetto Corsa & Content Manager (CSP)

local state = require("state")
state.loadSettings()
local view = require("view")
local utils = require("utils")
local timeline = require("timeline")

-- Right after a seek the replay can still report the previous frame for a moment,
-- so a pass doesn't check its end time until it has run this long.
local SEEK_SETTLE_SEC = 0.25
-- Hard timeout per pass: its length plus this buffer.
local PASS_TIMEOUT_BUFFER_SEC = 5.0

function windowMain()
    view.render()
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

function script.update(dt)
    if not state.running.isExecuting then
        -- The replay file scan runs a few milliseconds per frame, only while not recording.
        timeline.update()
        return
    end

    if state.running.currentPass == 0 then
        nextPass()
        return
    end

    state.running.runTimer = state.running.runTimer + dt
    local pass = state.currentPassInfo()

    -- Safeguard: if the replay stalls (paused, seek failed), abort instead of hanging.
    if state.running.runTimer > (pass.endSec - pass.startSec) + PASS_TIMEOUT_BUFFER_SEC then
        state.emergencyAbort("Recording pass timed out")
        return
    end

    if state.running.runTimer >= SEEK_SETTLE_SEC and utils.replayNowSec() >= pass.endSec then
        nextPass()
    end
end
