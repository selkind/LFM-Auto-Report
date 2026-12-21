-- "Clear weather & noon" setting: while on, the replay is shown with clear skies, a dry track
-- and the sun at midday, so footage isn't hurt by rain, fog or darkness. Turning it off (or
-- unloading the app) puts the original weather and time back.

local NOON_SEC = 12 * 3600
local DAY_SEC = 24 * 3600
-- Time is pulled back to noon once it drifts further than this (replay playing, seeking).
local TIME_TOLERANCE_SEC = 10 * 60
-- Wait this long after moving the clock before checking that it took effect.
local TIME_CHECK_DELAY_SEC = 1

local M = {}

local enabled = false
local clearSet = nil          -- ac.ConditionsSet passed to overrideReplayConditions
local appliedOffsetSec = 0    -- total sent to setWeatherTimeOffset, undone when turned off
local pendingCheck = nil      -- {timer, expectedSec} after a time change
local timeUnsupported = false -- the time offset had no effect here; stop retrying

-- Signed distance from `fromSec` to `toSec` on a 24h clock, in -12h..12h.
local function clockDelta(fromSec, toSec)
    local d = (toSec - fromSec) % DAY_SEC
    if d > DAY_SEC / 2 then d = d - DAY_SEC end
    return d
end

local function buildClearSet()
    local set = ac.getConditionsSet() -- keeps the session's temperatures and wind
    set.currentType = ac.WeatherType.Clear
    set.upcomingType = ac.WeatherType.Clear
    set.transition = 0
    set.humidity = 0.3
    set.rainIntensity = 0
    set.rainWetness = 0
    set.rainWater = 0
    return set
end

local function shiftTime(deltaSec)
    ac.setWeatherTimeOffset(deltaSec, true)
    appliedOffsetSec = appliedOffsetSec + deltaSec
end

local function updateTime(dt)
    if timeUnsupported then return end
    local now = ac.getSim().timeTotalSeconds

    if pendingCheck then
        pendingCheck.timer = pendingCheck.timer + dt
        if pendingCheck.timer < TIME_CHECK_DELAY_SEC then return end
        local missed = math.abs(clockDelta(now, pendingCheck.expectedSec))
        pendingCheck = nil
        if missed > TIME_TOLERANCE_SEC then
            ac.log("Clear weather & noon: time of day can't be changed here")
            timeUnsupported = true
            return
        end
    end

    local delta = clockDelta(now, NOON_SEC)
    if math.abs(delta) > TIME_TOLERANCE_SEC then
        shiftTime(delta)
        pendingCheck = {timer = 0, expectedSec = NOON_SEC}
    end
end

local function restore()
    ac.overrideReplayConditions(nil)
    clearSet = nil
    if appliedOffsetSec ~= 0 then
        ac.setWeatherTimeOffset(-appliedOffsetSec, true)
        appliedOffsetSec = 0
    end
    pendingCheck = nil
    timeUnsupported = false
end

function M.isEnabled()
    return enabled
end

function M.setEnabled(on)
    if enabled == on then return end
    enabled = on
    if not on then restore() end
end

-- Call every frame.
function M.update(dt)
    if not enabled then return end
    if not clearSet then clearSet = buildClearSet() end
    ac.overrideReplayConditions(clearSet)
    updateTime(dt)
end

ac.onRelease(function()
    if enabled then restore() end
end)

return M
