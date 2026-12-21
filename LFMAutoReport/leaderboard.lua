-- Relative leaderboard: every connected car, ordered by track position around the
-- current perspective (cars ahead on track above it, cars behind below it).
local state = require("state")
local scan = require("replayscan")

local LEADERBOARD = {}

local ROW_H = 22
local POS_W = 32
local DELTA_W = 44
local BUTTON_W = 22
local BUTTON_PAD = 3 -- +/- button's frame padding, set so the bold + can be placed over it
local BOLD_OFFSETS = {vec2(0, 0), vec2(1, 0), vec2(0, 1), vec2(1, 1)}

local COLOR_ROW = rgbm(1, 1, 1, 0.04)
local COLOR_SELECTED = rgbm(0, 0.6, 1, 0.3)    -- car already in the perspective view
local COLOR_FOCUSED = rgbm(1, 0.8, 0, 1)       -- current perspective border
local COLOR_DIM = rgbm(1, 1, 1, 0.6)
local COLOR_BACKDROP = rgbm(0, 0, 0, 0.5)      -- playback overlay rows

-- Seconds for one lap of the focused car, used to turn track distance into time.
local function referenceLapSec(sim, focused)
    if focused.bestLapTimeMs > 0 then return focused.bestLapTimeMs / 1000 end
    if focused.previousLapTimeMs > 0 then return focused.previousLapTimeMs / 1000 end
    if focused.estimatedLapTimeMs > 0 then return focused.estimatedLapTimeMs / 1000 end
    -- No lap yet (start of the race): estimate from current speed.
    return sim.trackLengthM / math.max(focused.speedMs, 10)
end

-- On-track gap rather than ac.getGapBetweenCars, which uses total race distance
-- (lapped cars show huge gaps) and compares best laps outside races.
local function computeRows(sim)
    local focusedIndex = sim.focusedCar
    local focused = ac.getCar(focusedIndex)
    if not focused then return {} end
    local lapSec = referenceLapSec(sim, focused)

    local rows = {}
    for i = 0, sim.carsCount - 1 do
        local car = ac.getCar(i)
        if car and car.isConnected then
            -- Fraction of a lap this car is ahead (+) or behind (-), wrapped to [-0.5, 0.5).
            local rel = car.splinePosition - focused.splinePosition
            if rel >= 0.5 then rel = rel - 1 elseif rel < -0.5 then rel = rel + 1 end
            table.insert(rows, {
                carIndex = i,
                rel = rel,
                -- AC's racePosition is unreliable in replays on lap 1 and after returns to
                -- the pits; the replay scan's lap-aware ranking is used when available.
                position = scan.positionAt(sim, i) or car.racePosition,
                deltaSec = -rel * lapSec, -- ahead = minus
                isFocused = i == focusedIndex,
            })
        end
    end
    table.sort(rows, function(a, b) return a.rel > b.rel end)
    return rows
end

-- Read-only row for the playback overlay: no camera jump or +/- (either would disturb the
-- recording), and a dark backdrop since the window background is transparent then.
local function readOnlyRowView(row, width)
    local start = ui.getCursor()
    local rowEnd = start + vec2(width, ROW_H)

    ui.drawRectFilled(start, rowEnd, COLOR_BACKDROP, 3)
    if state.isDriverSelected(row.carIndex) then
        ui.drawRectFilled(start, rowEnd, COLOR_SELECTED, 3)
    end
    if row.isFocused then
        ui.drawRect(start, rowEnd, COLOR_FOCUSED, 3, nil, 2)
    end

    local nameW = width - POS_W - DELTA_W - 8

    ui.setCursor(start + vec2(4, 0))
    ui.setNextTextBold()
    ui.textAligned(row.position > 0 and ("P" .. row.position) or "P-", vec2(0, 0.5), vec2(POS_W - 4, ROW_H))

    ui.setCursor(start + vec2(POS_W, 0))
    if row.isFocused then ui.setNextTextBold() end
    ui.textAligned(ac.getDriverName(row.carIndex), vec2(0, 0.5), vec2(nameW, ROW_H), true)

    if not row.isFocused then
        ui.setCursor(start + vec2(POS_W + nameW, 0))
        ui.pushStyleColor(ui.StyleColor.Text, COLOR_DIM)
        ui.textAligned(string.format("%+.1f", row.deltaSec), vec2(1, 0.5), vec2(DELTA_W, ROW_H))
        ui.popStyleColor()
    end

    ui.setCursor(start)
    ui.dummy(vec2(width, ROW_H))
end

local function rowView(row, width)
    local start = ui.getCursor()
    local rowEnd = start + vec2(width, ROW_H)
    local selected = state.isDriverSelected(row.carIndex)

    ui.drawRectFilled(start, rowEnd, selected and COLOR_SELECTED or COLOR_ROW, 3)
    if row.isFocused then
        ui.drawRect(start, rowEnd, COLOR_FOCUSED, 3, nil, 2)
    end

    local nameW = width - POS_W - DELTA_W - BUTTON_W - 8

    ui.setCursor(start + vec2(4, 0))
    ui.setNextTextBold()
    ui.textAligned(row.position > 0 and ("P" .. row.position) or "P-", vec2(0, 0.5), vec2(POS_W - 4, ROW_H))

    -- Clicking the name jumps the replay camera to that car.
    ui.setCursor(start + vec2(POS_W, 0))
    ui.pushID("lbName" .. tostring(row.carIndex))
    local clicked = ui.invisibleButton("##name", vec2(nameW, ROW_H))
    local hovered = ui.itemHovered()
    ui.popID()
    if hovered then
        ui.setTooltip(row.isFocused and "This is the car being viewed (Driver 1)"
            or "Click to view this car (it becomes Driver 1)")
    end
    if clicked then
        ac.focusCar(row.carIndex)
    end
    if hovered then
        ui.setMouseCursor(ui.MouseCursor.Hand)
    end
    ui.setCursor(start + vec2(POS_W, 0))
    if hovered then ui.pushStyleColor(ui.StyleColor.Text, COLOR_FOCUSED) end
    ui.textAligned(ac.getDriverName(row.carIndex), vec2(0, 0.5), vec2(nameW, ROW_H), true)
    if hovered then ui.popStyleColor() end

    if not row.isFocused then
        ui.setCursor(start + vec2(POS_W + nameW, 0))
        ui.pushStyleColor(ui.StyleColor.Text, COLOR_DIM)
        ui.textAligned(string.format("%+.1f", row.deltaSec), vec2(1, 0.5), vec2(DELTA_W, ROW_H))
        ui.popStyleColor()
    end

    -- + adds another perspective of this car, every time it's clicked, so a car can appear more
    -- than once (Driver 1's car included). Perspectives are removed with their card's trash button.
    do
        ui.setCursor(start + vec2(width - BUTTON_W, 2))
        ui.pushID("lbAdd" .. tostring(row.carIndex))
        -- Icons have no bold weight, so the + is drawn by hand as copies offset by a pixel
        -- over a button whose own icon is transparent.
        local clicked = ui.iconButton(ui.Icons.Plus, vec2(BUTTON_W - 2, ROW_H - 4),
            rgbm.colors.transparent, nil, BUTTON_PAD)
        local min, max = ui.itemRectMin(), ui.itemRectMax()
        local side = math.min(max.x - min.x, max.y - min.y) - 2 * BUTTON_PAD
        local p1 = vec2((min.x + max.x - side) / 2, (min.y + max.y - side) / 2)
        local p2 = vec2(p1.x + side, p1.y + side)
        for _, o in ipairs(BOLD_OFFSETS) do
            ui.drawIcon(ui.Icons.Plus, p1 + o, p2 + o, rgbm.colors.white)
        end
        if clicked then state.addDriver(row.carIndex) end
        if ui.itemHovered() then
            local count = state.countAddedDriver(row.carIndex)
            ui.setTooltip(count == 0 and "Add to perspectives"
                or string.format("Add another perspective of this car (%d added)", count))
        end
        ui.popID()
    end

    -- Reserve the row's space so layout continues below it.
    ui.setCursor(start)
    ui.dummy(vec2(width, ROW_H))
end

-- Row width needed to show every connected driver's full name.
function LEADERBOARD.requiredWidth(sim)
    local longest = 0
    for i = 0, sim.carsCount - 1 do
        local car = ac.getCar(i)
        if car and car.isConnected then
            longest = math.max(longest, ui.measureText(ac.getDriverName(i)).x)
        end
    end
    return POS_W + longest + DELTA_W + BUTTON_W + 8
end

function LEADERBOARD.render(sim)
    local width = ui.availableSpaceX()
    for _, row in ipairs(computeRows(sim)) do
        rowView(row, width)
    end
end

-- Read-only relative for the playback overlay: the viewed car plus up to `span` cars
-- ahead of and behind it on track.
function LEADERBOARD.renderCompact(sim, width, span)
    local rows = computeRows(sim)
    local focusedRow
    for i, row in ipairs(rows) do
        if row.isFocused then focusedRow = i break end
    end
    if not focusedRow then return end
    for i = math.max(1, focusedRow - span), math.min(#rows, focusedRow + span) do
        readOnlyRowView(rows[i], width)
    end
end

return LEADERBOARD
