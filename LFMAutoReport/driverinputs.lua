-- Driver inputs: one tile per car showing its current throttle, brake, gear, speed and
-- steering angle. Values are instantaneous; there is no trace.
-- Tiles are drawn at a scale: everything inside (bars, wheel, text) grows with it. The playback
-- window (view.lua) keeps the scale the user picked by resizing and sizes itself around the grid.
local DRIVERINPUTS = {}

-- Tile layout at scale 1. Every size below is multiplied by the tile's scale.
local BASE_W, BASE_H = 127, 66
local TILE_GAP = 6
local NAME_H = 18
local PAD = 6
local BAR_W = 8
local BAR_GAP = 3
local WHEEL_R = 13
local FONT_NAME, FONT_GEAR, FONT_SMALL = 13, 24, 11
local MIN_SCALE = 0.4

local FONT = "Segoe UI:@System"
local FONT_BOLD = "Segoe UI:@System;Weight=Bold"

local COLOR_BACKDROP = rgbm(0, 0, 0, 0.5)
local COLOR_FOCUSED = rgbm(1, 0.8, 0, 1)
local COLOR_DIM = rgbm(1, 1, 1, 0.6)
local COLOR_TRACK = rgbm(1, 1, 1, 0.12)
local COLOR_BRAKE = rgbm(1, 0.25, 0.25, 1)
local COLOR_GAS = rgbm(0.25, 0.9, 0.3, 1)

local function gearText(gear)
    if gear < 0 then return "R" end
    if gear == 0 then return "N" end
    return tostring(gear)
end

local function text(str, font, size, p1, p2, hAlign, color)
    ui.pushDWriteFont(font)
    ui.dwriteDrawTextClipped(str, size, p1, p2, hAlign, ui.Alignment.Center, false, color)
    ui.popDWriteFont()
end

-- Vertical bar filled from the bottom by value (0 to 1).
local function pedalBar(x, width, top, bottom, value, color, rounding)
    ui.drawRectFilled(vec2(x, top), vec2(x + width, bottom), COLOR_TRACK, rounding)
    local v = math.min(1, math.max(0, value))
    if v > 0 then
        ui.drawRectFilled(vec2(x, bottom - (bottom - top) * v), vec2(x + width, bottom), color, rounding)
    end
end

-- Wheel rim with a spoke from its bottom to the centre, rotated by the steering angle in degrees.
local function steeringWheel(center, radius, degrees, s)
    ui.drawCircle(center, radius, rgbm.colors.white, 32, 2 * s)
    local a = math.rad(degrees)
    local dir = vec2(math.sin(a), -math.cos(a))
    ui.drawLine(center, center - dir * radius, COLOR_FOCUSED, 3 * s)
    -- Horizontal spokes, so the rotation reads at a glance.
    local side = vec2(math.cos(a), math.sin(a)) * radius
    ui.drawLine(center - side, center + side, rgbm.colors.white, 1.5 * s)
end

-- One tile filling start..start + size, with its contents at scale s.
local function tile(carIndex, start, size, s, isFocused)
    local car = ac.getCar(carIndex)
    local tileEnd = start + size
    local pad = PAD * s

    ui.drawRectFilled(start, tileEnd, COLOR_BACKDROP, 3 * s)
    if isFocused then
        ui.drawRect(start, tileEnd, COLOR_FOCUSED, 3 * s, nil, 2 * s)
    end

    text(ac.getDriverName(carIndex), FONT, FONT_NAME * s, start + vec2(pad, 2 * s),
        vec2(tileEnd.x - pad, start.y + NAME_H * s), ui.Alignment.Start,
        isFocused and COLOR_FOCUSED or rgbm.colors.white)

    if not car then return end
    local top, bottom = start.y + (NAME_H + 2) * s, tileEnd.y - pad
    local small = FONT_SMALL * s
    local smallH = small + 3 * s

    -- Pedals: brake, throttle.
    local barW, x = BAR_W * s, start.x + pad
    pedalBar(x, barW, top, bottom, car.brake, COLOR_BRAKE, 2 * s)
    x = x + barW + BAR_GAP * s
    pedalBar(x, barW, top, bottom, car.gas, COLOR_GAS, 2 * s)
    x = x + barW + 2 * s

    -- Steering wheel on the right, its angle under it.
    local radius = WHEEL_R * s
    local wheelLeft = tileEnd.x - pad - 2 * radius - 2 * s
    local center = vec2(tileEnd.x - pad - radius - 2 * s, (top + bottom - smallH) / 2)
    steeringWheel(center, radius, car.steer, s)
    text(string.format("%d°", math.floor(car.steer + 0.5)), FONT, small,
        vec2(wheelLeft, bottom - smallH), vec2(tileEnd.x - pad, bottom), ui.Alignment.Center, COLOR_DIM)

    -- Gear and speed, centred between the pedals and the wheel.
    text(gearText(car.gear), FONT_BOLD, FONT_GEAR * s, vec2(x, top), vec2(wheelLeft, bottom - smallH),
        ui.Alignment.Center, rgbm.colors.white)
    text(string.format("%d km/h", math.floor(car.speedKmh + 0.5)), FONT, small,
        vec2(x, bottom - smallH), vec2(wheelLeft, bottom), ui.Alignment.Center, COLOR_DIM)
end

DRIVERINPUTS.MIN_SCALE = MIN_SCALE

-- carIndices with duplicates removed, in order: a car added twice gets one tile.
function DRIVERINPUTS.uniqueCars(carIndices)
    local seen, cars = {}, {}
    for _, carIndex in ipairs(carIndices) do
        if not seen[carIndex] then
            seen[carIndex] = true
            table.insert(cars, carIndex)
        end
    end
    return cars
end

-- Column count and scale that make n tiles biggest within width x height.
function DRIVERINPUTS.fit(n, width, height)
    local bestColumns, bestScale = 1, 0
    for columns = 1, math.max(1, n) do
        local rows = math.ceil(n / columns)
        local cellW = (width - TILE_GAP * (columns - 1)) / columns
        local cellH = (height - TILE_GAP * (rows - 1)) / rows
        local s = math.min(cellW / BASE_W, cellH / BASE_H)
        if s > bestScale then bestColumns, bestScale = columns, s end
    end
    return bestColumns, math.max(MIN_SCALE, bestScale)
end

-- Size of a grid of n tiles at scale s, `columns` across.
function DRIVERINPUTS.gridSize(n, columns, s)
    columns = math.max(1, math.min(columns, n))
    local rows = math.ceil(n / columns)
    return vec2(columns * math.floor(BASE_W * s) + TILE_GAP * (columns - 1),
        rows * math.floor(BASE_H * s) + TILE_GAP * (rows - 1))
end

-- Draws the cars' tiles at scale s, `columns` across. Tiles stretch to fill width x height
-- when that's bigger than their size at s.
function DRIVERINPUTS.render(sim, cars, columns, s, width, height)
    local n = #cars
    if n == 0 then return end
    columns = math.max(1, math.min(columns, n))
    local rows = math.ceil(n / columns)
    local cell = vec2(
        math.floor(math.max((width - TILE_GAP * (columns - 1)) / columns, BASE_W * s)),
        math.floor(math.max((height - TILE_GAP * (rows - 1)) / rows, BASE_H * s)))

    local origin = ui.getCursor()
    for i, carIndex in ipairs(cars) do
        local col, row = (i - 1) % columns, math.floor((i - 1) / columns)
        local start = origin + vec2(col * (cell.x + TILE_GAP), row * (cell.y + TILE_GAP))
        tile(carIndex, start, cell, s, carIndex == sim.focusedCar)
    end
    ui.dummy(vec2(columns * (cell.x + TILE_GAP) - TILE_GAP, rows * (cell.y + TILE_GAP) - TILE_GAP))
end

return DRIVERINPUTS
