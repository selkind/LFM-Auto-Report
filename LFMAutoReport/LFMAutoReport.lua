-- ReplayAutomator.lua
-- Automated Replay Video Capture for Assetto Corsa & Content Manager (CSP)

local state = require("state")
state.loadSettings()
local view = require("view")

function windowMain()
    view.render()
end

function script.update(dt)
    if not state.running.isExecuting then return end
    
    state.running.runTimer = state.running.runTimer + dt
    
    -- Safeguard 2: Hard Timeout (if stateTimer exceeds window + 5s buffer, abort)
    if state.running.runTimer > (state.init.reportDurationSec + 5.0) then
        state.emergencyAbort("Recording pass timed out")
        return
    end

    if state.running.currentPass == 0 then
        state.running.currentPass = state.running.currentPass + 1
        state.initializeCapturePass()
    end
    -- Check if current clip pass complete
    if state.running.runTimer >= state.init.incidentDurationSec then
        state.running.currentPass = state.running.currentPass + 1
        if state.running.currentPass > #state.init.selectedDrivers then
            ac.log("All replay passes completed.")
            state.cleanup()
            return
        else
            state.initializeCapturePass()
        end
    end
end
