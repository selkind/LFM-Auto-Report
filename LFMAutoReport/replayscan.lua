-- Reads the saved .acreplay file directly (no playback) and finds race events for every car:
-- car contact, track contact, off-tracks, losses of control and position changes.
--
-- The v16 file reader and the car-contact test are adapted from AC Incident Recorder
-- (MIT, Copyright (c) 2026 xMyKell). Field offsets were cross-checked against the layout
-- documented by abchouhan/acreplay-parser. Only replay format v16 is supported.
--
-- Car frame fields used (0-based offsets into each 276 + 4 * wings byte record):
--   0  float32 x3  position         12  float16  heading (radians)
--   164 float16 x3 velocity (m/s)   239 uint8 x5 damage zones   246 uint8 current lap (0 = first)

local SCAN = {
    status = "idle",   -- idle | scanning | done | error
    message = "",
    progress = 0,      -- 0..1 while scanning
    events = {},       -- sorted by frame; see makeEvent()
    path = nil,
    key = nil,
}

-- Tuning. Times are in seconds or milliseconds as named, speeds in m/s.
local BUDGET_SEC = 0.006            -- work per game frame, so the scan never stutters AC
local SAMPLE_MS = 100               -- rate for per-car analysis (contact uses every frame)
local SPLINE_POINTS = 4096
local OFFTRACK_MIN_SEC = 0.3
local OFFTRACK_MAX_SEC = 15         -- longer runs outside the AI spline's sides are usually the pit lane
-- Loss of control is judged against what the track does nearby, so a car rotating through a
-- hairpin isn't flagged. A slide needs both:
--   1. slip (angle between where the car points and where it's going) above
--      SLIDE_DEG + SLIDE_DEG_PER_TURN_DEG * (how many degrees the track turns nearby), and
--   2. somewhere in the slide, the car rotating faster than the track's curve explains by
--      more than YAW_EXCESS (rad/s).
local SLIDE_DEG = 35
local SLIDE_DEG_PER_TURN_DEG = 0.3  -- a 180-degree hairpin raises the threshold to 89 degrees
local TRACK_TURN_WINDOW_M = 25      -- "nearby": this far either side of the car
local YAW_EXCESS = 0.8              -- ~46 degrees per second more rotation than the corner needs
local SPIN_DEG = 100                -- peak slip (above the slide threshold) that counts as a spin
local SLIDE_MIN_SPEED = 8
local SLIDE_MIN_SEC = 0.2
local IMPACT_DECEL = 35             -- m/s^2 (~3.5 g): harder than any braking, so likely a hit
local CONTACT_TOLERANCE = 0.06      -- metres added around each car's outline
local CONTACT_MERGE_MS = 1800
local DAMAGE_MERGE_MS = 2000
local POSITION_HOLD_SEC = 1.0       -- a new position must hold this long to count
-- Pit lane: a car counts as in the pits when it is within PIT_RADIUS_M of the track's pit lane
-- AI line (ai/pit_lane.ai), within PIT_HEIGHT_M vertically, and not on the racing surface.
local PIT_RADIUS_M = 8              -- wide enough to cover the pit boxes beside the line
local PIT_HEIGHT_M = 3
local PIT_CELL_M = 16

local abs, sqrt, sin, cos, max, min, floor = math.abs, math.sqrt, math.sin, math.cos, math.max, math.min, math.floor

local co, sliceStart, openFile

local function yieldIfDue()
    if os.clock() - sliceStart > BUDGET_SEC then coroutine.yield() end
end

local function half(b, p)
    local lo, hi = b:byte(p, p + 1)
    local v = lo + hi * 256
    local sign = v >= 32768 and -1 or 1
    v = v % 32768
    local e, m = floor(v / 1024), v % 1024
    if e == 31 then return nil end
    if e == 0 then return sign * m * 2 ^ -24 end
    return sign * (1 + m / 1024) * 2 ^ (e - 15)
end

-- Online names can carry a "#12 | " prefix that the replay file doesn't.
local function normalize(s)
    return tostring(s):gsub("^%s*#%d+%s*|%s*", ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
end

------------------------------------------------------------------------------
-- Finding the file
------------------------------------------------------------------------------

local replayFolder = ac.getFolder(ac.FolderID.Replays)

local function resolvePath(raw)
    if type(raw) ~= "string" then return nil end
    raw = raw:gsub("^%s+", ""):gsub("%s+$", ""):gsub('^"(.*)"$', "%1"):gsub("\\", "/")
    if raw == "" then return nil end
    local path = (raw:match("^%a:/") or raw:sub(1, 1) == "/") and raw or replayFolder .. "/" .. raw
    if io.fileExists(path) then return path end
    if not path:lower():match("%.acreplay$") and io.fileExists(path .. ".acreplay") then return path .. ".acreplay" end
end

-- Replays opened from Content Manager run AC in replay-only mode, and the launch config
-- names the file. Instant replays during a session have no file to read.
function SCAN.findReplayPath(sim)
    if not sim.isReplayActive or not sim.isReplayOnlyMode then return nil end
    local ok, raw = pcall(function()
        local cfg = ac.INIConfig.raceConfig()
        if cfg:get("REPLAY", "ACTIVE", 0) == 1 then return cfg:get("REPLAY", "FILENAME", "") end
    end)
    if ok then return resolvePath(raw) end
end

function SCAN.replayKey(sim)
    return table.concat({ac.getTrackID(), ac.getTrackLayout(), sim.replayFrames, sim.replayFrameMs, sim.carsCount}, "|")
end

local function isRaceReplay(path, sim)
    local file = (path or ""):lower():match("[^/\\]+$") or ""
    local code = file:match("^ac_%d+%-%d+_([qr])_")
    if code then return code == "r" end
    if file:find("qual", 1, true) then return false end
    if file:find("race", 1, true) then return true end
    return sim.raceSessionType == ac.SessionType.Race
end

------------------------------------------------------------------------------
-- Reading
------------------------------------------------------------------------------

local function wrapAngle(a)
    return (a + math.pi) % (2 * math.pi) - math.pi
end

-- Per-car data is kept small, since a long race replay has hundreds of thousands of frames
-- per car: only position and heading are stored for every frame, and only speed, slip and
-- track progress for every `step` frames. Everything else is worked out from those.

-- File frame (1-based) of sample s.
local function frameOf(c, s)
    return (s - 1) * c.step + 1
end

-- Whether the car's position at sample s can be used.
local function sampleOk(c, s)
    return c.h[(s - 1) * c.step + 1] ~= false
end

-- Nearest of the SPLINE_POINTS spline points to a track progress (0..1).
local function splineIndex(prog)
    return floor(prog * SPLINE_POINTS + 0.5) % SPLINE_POINTS
end

-- Lap (1 = first) the car is on at file frame i, or nil before the first frame.
local function lapAt(c, i)
    local frames = c.lapFrame
    local lo, hi = 1, #frames
    if hi == 0 or i < frames[1] then return nil end
    while lo < hi do
        local mid = floor((lo + hi + 1) / 2)
        if frames[mid] <= i then lo = mid else hi = mid - 1 end
    end
    return c.lapValue[lo]
end

-- Distance the car moved since the previous frame.
local function moved(c, i)
    local x, y, z = c.x, c.y, c.z
    return sqrt((x[i] - x[i - 1]) ^ 2 + (y[i] - y[i - 1]) ^ 2 + (z[i] - z[i - 1]) ^ 2)
end

local function buildSpline()
    if not ac.hasTrackSpline() then return nil end
    local s = {x = {}, z = {}, nx = {}, nz = {}, left = {}, right = {}}
    for k = 0, SPLINE_POINTS - 1 do
        local pos = ac.trackProgressToWorldCoordinate(k / SPLINE_POINTS)
        local sides = ac.getTrackAISplineSides(k / SPLINE_POINTS)
        s.x[k], s.z[k], s.left[k], s.right[k] = pos.x, pos.z, sides.x, sides.y
    end
    s.dir = {}
    for k = 0, SPLINE_POINTS - 1 do
        local a, b = (k - 1) % SPLINE_POINTS, (k + 1) % SPLINE_POINTS
        local tx, tz = s.x[b] - s.x[a], s.z[b] - s.z[a]
        local len = sqrt(tx * tx + tz * tz)
        if len < 1e-6 then len = 1 end
        s.nx[k], s.nz[k] = -tz / len, tx / len
        s.dir[k] = math.atan2(tx, tz)
    end
    -- How much the track turns around each point: total direction change over
    -- TRACK_TURN_WINDOW_M either side (s.turn, degrees, 0..180), and the average curvature
    -- over that stretch (s.curv, radians per metre).
    s.turn, s.curv = {}, {}
    local ds = max(ac.getSim().trackLengthM, 100) / SPLINE_POINTS
    local n = max(1, math.ceil(TRACK_TURN_WINDOW_M / ds))
    for k = 0, SPLINE_POINTS - 1 do
        local change = wrapAngle(s.dir[(k + n) % SPLINE_POINTS] - s.dir[(k - n) % SPLINE_POINTS])
        s.turn[k] = math.deg(abs(change))
        s.curv[k] = abs(change) / (2 * n * ds)
    end
    return s
end

-- Pit lane AI line, as a grid of points for nearby lookups, or nil if the track has none.
-- File layout (same as fast_lane.ai): int32 version, count, lap time, sample count, then
-- count points of float32 x, y, z, float32 distance, int32 id.
local function pitCell(v)
    return floor(v / PIT_CELL_M) + 10000
end

local function loadPitLane()
    local function tryLoad(folder)
        local path = folder .. "/ai/pit_lane.ai"
        if not io.fileExists(path) then return nil end
        local f = io.open(path, "rb")
        if not f then return nil end
        local data = f:read("*a"); f:close()
        if not data or #data < 16 then return nil end
        local _, count = string.unpack("<i4i4", data, 1)
        if count < 2 or count > 200000 or #data < 16 + 20 * count then return nil end
        local grid = {}
        for k = 0, count - 1 do
            local x, y, z = string.unpack("<fff", data, 17 + 20 * k)
            local key = pitCell(x) * 20000 + pitCell(z)
            local cell = grid[key]
            if not cell then cell = {}; grid[key] = cell end
            cell[#cell + 1] = x; cell[#cell + 1] = y; cell[#cell + 1] = z
        end
        ac.log(string.format("Timeline: loaded %d pit lane points from %s", count, path))
        return grid
    end
    local ok, grid = pcall(function()
        return tryLoad(ac.getFolder(ac.FolderID.CurrentTrackLayout)) or tryLoad(ac.getFolder(ac.FolderID.CurrentTrack))
    end)
    if not ok then ac.log("Timeline: couldn't read pit lane: " .. tostring(grid)) end
    return ok and grid or nil
end

local function nearPitLane(grid, x, y, z)
    local cx, cz = pitCell(x), pitCell(z)
    local r2 = PIT_RADIUS_M * PIT_RADIUS_M
    for gx = cx - 1, cx + 1 do
        for gz = cz - 1, cz + 1 do
            local cell = grid[gx * 20000 + gz]
            if cell then
                for p = 1, #cell, 3 do
                    local dx, dz = cell[p] - x, cell[p + 2] - z
                    if dx * dx + dz * dz <= r2 and abs(cell[p + 1] - y) <= PIT_HEIGHT_M then return true end
                end
            end
        end
    end
    return false
end

local function readReplay(path, sim)
    local f = assert(io.open(path, "rb"))
    openFile = f
    local size = assert(f:seek("end")); assert(f:seek("set", 0))
    local function read(n)
        assert(n >= 0 and n <= size - f:seek(), "Replay file is truncated")
        local b = f:read(n); assert(b and #b == n, "Replay file is truncated")
        return b
    end
    local function uint() return (string.unpack("<I4", read(4))) end
    local function str() local n = uint(); assert(n <= 65536, "Invalid string in replay file"); return n == 0 and "" or read(n) end
    local function skip(n) assert(n >= 0 and n <= size - f:seek(), "Invalid offset in replay file"); assert(f:seek("cur", n)) end

    assert(uint() == 16, "Unsupported replay version (only v16 is supported)")
    local ms = string.unpack("<d", read(8)); assert(ms >= 5 and ms <= 1000, "Invalid replay frame interval")
    local _, track, layout = str(), str(), str()
    local count, head, n, objects = uint(), uint(), uint(), uint()
    assert(count >= 2 and count <= 80 and n >= 2 and n <= 400000 and objects <= 10000, "Unsupported replay size")
    assert(head == n, "Replay uses a circular buffer, which isn't supported")
    assert(track == ac.getTrackID() and layout == ac.getTrackLayout(), "Replay file is for a different track")
    assert(count == sim.carsCount and abs(n - sim.replayFrames) <= 1 and abs(ms - sim.replayFrameMs) < 0.1,
        "Replay file doesn't match the open replay")

    local map = {}
    for i = 0, sim.carsCount - 1 do
        local key = normalize(ac.getDriverName(i))
        assert(key ~= "" and not map[key], "Two drivers share a name, so cars can't be matched safely")
        local model, car = ac.getCarID(i), ac.getCar(i)
        local L, W = 2.2, 0.9
        if model == "ks_mazda_mx5_cup" then L, W = 1.96, 0.87
        elseif car and car.aabbSize then L, W = car.aabbSize.z / 2, car.aabbSize.x / 2 end
        map[key] = {index = i, model = model, L = L, W = W}
    end

    skip((4 + 12 * objects) * n)
    local spline = buildSpline()
    local step = max(1, floor(SAMPLE_MS / ms + 0.5))
    local probe = vec3()
    local cars, samples = {}, nil

    for j = 1, count do
        local model, driver = str(), str(); str(); str(); str()
        local frames, wings = uint(), uint()
        assert(frames >= 2 and (frames == n or frames == n - 1) and (not samples or frames == samples) and wings <= 128,
            "Unsupported car data in replay file")
        samples = frames
        local m = map[normalize(driver)]
        assert(m and m.model == model, "Driver in replay file isn't in the open replay: " .. driver)
        local sCount = floor((samples - 1) / step) + 1
        -- Arrays are allocated at their final size up front, so they never grow (growing
        -- doubles a table's size and briefly holds the old and new copies).
        local c = {
            index = m.index, L = m.L, W = m.W, step = step, sCount = sCount,
            -- every frame (1-based file frame i = replay frame i - 1). h is the heading, or
            -- false where the position can't be used (bad data, the first frame, a teleport).
            x = table.new(samples, 0), y = table.new(samples, 0), z = table.new(samples, 0),
            h = table.new(samples, 0),
            -- frames where the lap counter changes, and the lap from that frame on
            lapFrame = {}, lapValue = {},
            gains = {},
            -- every `step` frames: sample s is file frame (s - 1) * step + 1. sProg is nil
            -- where the car isn't near the track spline.
            sSpeed = table.new(sCount, 0), sCos = table.new(sCount, 0), sProg = table.new(sCount, 0),
        }
        cars[j] = c
        skip(20)
        local stride = 276 + 4 * wings
        local prev = {0, 0, 0, 0, 0}
        local px, py, pz, lastLap
        local s = 0
        local base = 1
        while base <= samples do
            local k = min(4096, samples - base + 1)
            local final = base + k - 1 == samples
            local data = read(k * stride - (final and 20 or 0))
            for v = 0, k - 1 do
                local i, p = base + v, v * stride + 1
                local x, y, z = string.unpack("<fff", data, p)
                local angle = half(data, p + 12)
                local valid = angle ~= nil and abs(x) < 100000 and abs(y) < 100000 and abs(z) < 100000
                if not valid then x, y, z, angle = 0, 0, 0, 0 end
                c.x[i], c.y[i], c.z[i] = x, y, z
                local d = px and sqrt((x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2) or 0
                local ok = valid and i > 1 and d < max(3, ms * 0.16)
                c.h[i] = ok and angle
                px, py, pz = x, y, z

                local d1, d2, d3, d4, d5 = data:byte(p + 239, p + 243)
                local gain = max(d1 - prev[1], d2 - prev[2], d3 - prev[3], d4 - prev[4], d5 - prev[5])
                if i > 1 and gain > 0 then c.gains[#c.gains + 1] = {i, gain} end
                prev[1], prev[2], prev[3], prev[4], prev[5] = d1, d2, d3, d4, d5
                local lap = data:byte(p + 246) + 1
                if lap ~= lastLap then
                    c.lapFrame[#c.lapFrame + 1], c.lapValue[#c.lapValue + 1] = i, lap
                    lastLap = lap
                end

                if (i - 1) % step == 0 then
                    s = s + 1
                    local vx, vz = half(data, p + 164) or 0, half(data, p + 168) or 0
                    local speed = sqrt(vx * vx + vz * vz)
                    c.sSpeed[s] = speed
                    c.sCos[s] = speed > 0.5 and (-vx * sin(angle) + vz * cos(angle)) / speed or 1
                    if spline and ok then
                        probe.x, probe.y, probe.z = x, y, z
                        local prog = ac.worldCoordinateToTrackProgress(probe)
                        if prog >= 0 then c.sProg[s] = prog end
                    end
                end
                if v % 256 == 0 then yieldIfDue() end
            end
            base = base + k
            SCAN.progress = 0.6 * ((j - 1) + (base - 1) / samples) / count
            yieldIfDue()
        end
        local extra = uint(); assert(extra <= n * 10, "Invalid car trailer in replay file"); skip(extra * 8)
    end
    f:close(); openFile = nil
    return cars, samples, ms, step, spline
end

------------------------------------------------------------------------------
-- Detecting
------------------------------------------------------------------------------

-- kind: contact_car | contact_track | off_track | loss_of_control | spin | gained_position | lost_position
local function makeEvent(kind, car, frame, last, fields)
    local e = fields or {}
    e.kind, e.car, e.frame, e.last = kind, car.index, frame, last or frame
    e.lap = lapAt(car, frame + 1) or 1
    return e
end

local function detectCarContacts(cars, samples, ms, events)
    local count = #cars
    local window = math.ceil(2200 / ms)
    local function damage(c, first, last)
        local best = 0
        for _, g in ipairs(c.gains) do
            if g[1] > last then break end
            if g[1] >= first then best = max(best, g[2]) end
        end
        return best
    end
    local found, pairsDone = {}, 0
    for j = 1, count - 1 do
        local a = cars[j]
        for k = j + 1, count do
            local b = cars[k]
            local lastEvent
            local broad = (sqrt(a.L * a.L + a.W * a.W) + sqrt(b.L * b.L + b.W * b.W) + CONTACT_TOLERANCE) ^ 2
            local minMove = ms * 0.0007
            local ahs, bhs, axs, azs, bxs, bzs, ays, bys = a.h, b.h, a.x, a.z, b.x, b.z, a.y, b.y
            for i = 2, samples do
                local ah, bh = ahs[i], bhs[i]
                if ah and bh and abs(ays[i] - bys[i]) < 1.2 then
                    local dx, dz = bxs[i] - axs[i], bzs[i] - azs[i]
                    -- Cheapest tests first: most of the time the cars are far apart.
                    if dx * dx + dz * dz <= broad and moved(a, i) + moved(b, i) > minMove then
                        local ax, az, bx, bz = -sin(ah), cos(ah), -sin(bh), cos(bh)
                        local dot, cross = abs(ax * bx + az * bz), abs(ax * bz - az * bx)
                        local t = CONTACT_TOLERANCE
                        if abs(dx * ax + dz * az) <= a.L + b.L * dot + b.W * cross + t
                            and abs(-dx * az + dz * ax) <= a.W + b.L * cross + b.W * dot + t
                            and abs(dx * bx + dz * bz) <= b.L + a.L * dot + a.W * cross + t
                            and abs(-dx * bz + dz * bx) <= b.W + a.L * cross + a.W * dot + t then
                            if lastEvent and (i - 1 - lastEvent.last) * ms <= CONTACT_MERGE_MS then
                                lastEvent.last = i - 1
                            else
                                lastEvent = makeEvent("contact_car", a, i - 1, i - 1, {other = b.index, _a = a, _b = b})
                                found[#found + 1] = lastEvent
                            end
                        end
                    end
                end
                if i % 4096 == 0 then yieldIfDue() end
            end
            pairsDone = pairsDone + 1
            SCAN.progress = 0.6 + 0.3 * pairsDone / (count * (count - 1) / 2)
            yieldIfDue()
        end
    end
    local pre = math.ceil(250 / ms)
    for _, e in ipairs(found) do
        e.damage = max(damage(e._a, e.frame + 1 - pre, e.last + 1 + window), damage(e._b, e.frame + 1 - pre, e.last + 1 + window))
        e._a, e._b = nil, nil
        events[#events + 1] = e
    end
    return found
end

-- Runs of consecutive samples where test(s) is true, as {firstSample, lastSample}.
local function runs(c, test)
    local out, start = {}, nil
    for s = 1, c.sCount + 1 do
        local on = s <= c.sCount and test(s)
        if on and not start then start = s
        elseif not on and start then out[#out + 1] = {start, s - 1}; start = nil end
    end
    return out
end

local function detectSlides(cars, ms, step, spline, events)
    local dt = step * ms / 1000
    local minSamples = max(2, math.ceil(SLIDE_MIN_SEC / dt))
    for _, c in ipairs(cars) do
        -- Calibrate which way the stored heading points: most fast driving is forwards.
        local fwd, back = 0, 0
        for s = 1, c.sCount do
            if sampleOk(c, s) and c.sSpeed[s] > 10 then
                if c.sCos[s] >= 0 then fwd = fwd + 1 else back = back + 1 end
            end
        end
        local sign = back > fwd and -1 or 1
        local function slip(s) return math.deg(math.acos(max(-1, min(1, sign * c.sCos[s])))) end
        -- sProg is only set when there is a spline.
        local function idxAt(s)
            local prog = c.sProg[s]
            return prog and splineIndex(prog)
        end
        -- Slip allowed here, given how much the track turns nearby.
        local function threshold(s)
            local idx = idxAt(s)
            local turn = idx and spline.turn[idx] or 0
            return SLIDE_DEG + SLIDE_DEG_PER_TURN_DEG * turn
        end
        -- Rotation beyond what following the track's curve at this speed would need.
        local function yawExcess(s)
            if s < 2 then return 0 end
            local h, hPrev = c.h[frameOf(c, s)], c.h[frameOf(c, s - 1)]
            if not (h and hPrev) then return 0 end
            local yawRate = abs(wrapAngle(h - hPrev)) / dt
            local idx = idxAt(s)
            local expected = idx and c.sSpeed[s] * spline.curv[idx] or 0
            return yawRate - expected
        end
        for _, r in ipairs(runs(c, function(s)
            return sampleOk(c, s) and c.sSpeed[s] > SLIDE_MIN_SPEED and slip(s) > threshold(s)
        end)) do
            if r[2] - r[1] + 1 >= minSamples then
                local peak, peakThreshold, excess = 0, SLIDE_DEG, 0
                for s = r[1], r[2] do
                    local a = slip(s)
                    if a > peak then peak, peakThreshold = a, threshold(s) end
                    excess = max(excess, yawExcess(s))
                end
                if excess >= YAW_EXCESS then
                    local isSpin = peak >= max(SPIN_DEG, peakThreshold + 30)
                    events[#events + 1] = makeEvent(isSpin and "spin" or "loss_of_control", c,
                        frameOf(c, r[1]) - 1, frameOf(c, r[2]) - 1)
                end
            end
        end
    end
end

-- For each loss of control or spin, e.involved lists the other cars that belong in the
-- clip: the closest car at that moment, plus any car that also lost control within
-- RELATED_SLIDE_SEC and RELATED_SLIDE_M of it (chain reactions, two cars spinning together).
local RELATED_SLIDE_SEC = 1
local RELATED_SLIDE_M = 30

local function addControlLossInvolvement(cars, ms, events)
    local byIndex = {}
    for _, c in ipairs(cars) do byIndex[c.index] = c end
    local function distance(a, b, i)
        if not (a.h[i] and b.h[i]) then return math.huge end
        return sqrt((a.x[i] - b.x[i]) ^ 2 + (a.z[i] - b.z[i]) ^ 2)
    end
    local slides = {}
    for _, e in ipairs(events) do
        if e.kind == "loss_of_control" or e.kind == "spin" then slides[#slides + 1] = e end
    end
    local window = RELATED_SLIDE_SEC * 1000 / ms
    for _, e in ipairs(slides) do
        local c, i = byIndex[e.car], e.frame + 1
        local involved, seen = {}, {[e.car] = true}
        local closest, closestDist
        for _, d in ipairs(cars) do
            if d ~= c then
                local dist = distance(c, d, i)
                if dist < math.huge and (not closestDist or dist < closestDist) then closest, closestDist = d, dist end
            end
        end
        if closest then involved[#involved + 1] = closest.index; seen[closest.index] = true end
        for _, o in ipairs(slides) do
            if not seen[o.car] and abs(o.frame - e.frame) <= window then
                local frame = min(e.frame, o.frame) + 1
                if distance(c, byIndex[o.car], frame) <= RELATED_SLIDE_M then
                    involved[#involved + 1] = o.car; seen[o.car] = true
                end
            end
        end
        e.involved = involved
    end
end

local function detectOffTracks(cars, ms, step, spline, events)
    -- The AI spline's left/right sides aren't documented as a sign convention, so try both and
    -- keep the one that puts fewer samples off track (cars are on track nearly all the time).
    local function outside(c, s, flip)
        local prog = c.sProg[s] -- only set when there is a spline
        if not prog then return false end
        local idx, f = splineIndex(prog), frameOf(c, s)
        local lat = (c.x[f] - spline.x[idx]) * spline.nx[idx] + (c.z[f] - spline.z[idx]) * spline.nz[idx]
        local l, r = spline.left[idx], spline.right[idx]
        if flip then l, r = r, l end
        return lat > l + c.W or lat < -(r + c.W)
    end
    local countA, countB = 0, 0
    for _, c in ipairs(cars) do
        for s = 1, c.sCount do
            if outside(c, s, false) then countA = countA + 1 end
            if outside(c, s, true) then countB = countB + 1 end
        end
    end
    local flip = countB < countA
    local sampleSec = step * ms / 1000
    for _, c in ipairs(cars) do
        for _, r in ipairs(runs(c, function(s) return outside(c, s, flip) end)) do
            local seconds = (r[2] - r[1] + 1) * sampleSec
            if seconds >= OFFTRACK_MIN_SEC and seconds <= OFFTRACK_MAX_SEC then
                events[#events + 1] = makeEvent("off_track", c, frameOf(c, r[1]) - 1, frameOf(c, r[2]) - 1, {seconds = seconds})
            end
        end
    end
end

local function detectTrackContacts(cars, ms, step, contacts, events)
    local byCar = {}
    for _, e in ipairs(contacts) do
        for _, idx in ipairs({e.car, e.other}) do
            byCar[idx] = byCar[idx] or {}
            table.insert(byCar[idx], {e.frame - math.ceil(250 / ms), e.last + math.ceil(2200 / ms)})
        end
    end
    local function nearCarContact(c, frame)
        for _, w in ipairs(byCar[c.index] or {}) do
            if frame >= w[1] and frame <= w[2] then return true end
        end
        return false
    end
    local mergeFrames = DAMAGE_MERGE_MS / ms
    local dt = step * ms / 1000
    for _, c in ipairs(cars) do
        local hits = {}
        -- Damage that no car contact explains.
        for _, g in ipairs(c.gains) do
            local frame = g[1] - 1
            if not nearCarContact(c, frame) then
                local lastHit = hits[#hits]
                if lastHit and frame - lastHit.last <= mergeFrames then
                    lastHit.last, lastHit.damage = frame, max(lastHit.damage, g[2])
                else
                    hits[#hits + 1] = makeEvent("contact_track", c, frame, frame, {damage = g[2]})
                end
            end
        end
        -- Sudden deceleration with no damage and no car nearby.
        for s = 2, c.sCount do
            if sampleOk(c, s) and sampleOk(c, s - 1) and (c.sSpeed[s - 1] - c.sSpeed[s]) / dt > IMPACT_DECEL then
                local frame = frameOf(c, s) - 1
                local covered = nearCarContact(c, frame)
                for _, h in ipairs(hits) do
                    if frame >= h.frame - mergeFrames and frame <= h.last + mergeFrames then covered = true; break end
                end
                if not covered then
                    hits[#hits + 1] = makeEvent("contact_track", c, frame, frame, {damage = 0})
                end
            end
        end
        for _, h in ipairs(hits) do events[#events + 1] = h end
        yieldIfDue()
    end
end

-- Distance covered in laps for every sample (c.total[s]), kept continuous across the
-- start/finish line. Needs the track spline; samples without it stay nil.
--
-- The nearest spline point can jump to another part of the track when a car is off track
-- or in a pit lane that runs close to a different section. A reading that disagrees with
-- the car's speed is replaced by dead reckoning; if it keeps disagreeing for
-- TOTAL_RESYNC_SEC (a real teleport, like returning to the pits), it is accepted.
local TOTAL_SLACK_LAPS = 0.01   -- allowed error on top of speed-based movement
local TOTAL_RESYNC_SEC = 3

local function computeTotals(cars, ms, step)
    local dt = step * ms / 1000
    local trackLength = max(ac.getSim().trackLengthM, 100)
    local resyncSamples = math.ceil(TOTAL_RESYNC_SEC / dt)
    for _, c in ipairs(cars) do
        c.total = table.new(c.sCount, 0)
        local prevTotal, prevS, rejected = nil, nil, 0
        for s = 1, c.sCount do
            local prog = c.sProg[s]
            if prog and sampleOk(c, s) then
                local lap = lapAt(c, frameOf(c, s)) - 1
                local t = lap + prog
                if prevTotal then
                    -- The lap counter and the spline reset at slightly different points.
                    local best = t
                    for _, cand in ipairs({t - 1, t + 1}) do
                        if abs(cand - prevTotal) < abs(best - prevTotal) then best = cand end
                    end
                    t = best
                    local expected = c.sSpeed[s] * (s - prevS) * dt / trackLength
                    local err = abs(t - prevTotal - expected)
                    if err > TOTAL_SLACK_LAPS + expected * 0.5 and rejected < resyncSamples then
                        t = prevTotal + expected
                        rejected = rejected + 1
                    else
                        rejected = 0
                    end
                elseif lap == 0 and prog > 0.5 then
                    t = prog - 1 -- on the grid, behind the line
                end
                c.total[s], prevTotal, prevS = t, t, s
            end
        end
    end
end

-- Race start: the first sample where most cars are moving (lights out after the grid).
-- Race end: the leader crossing the line after the race distance, from the session's lap
-- count or duration. Returns frames (0-based); either can be nil if it can't be worked out.
local function detectRaceWindow(cars, ms, step, sim)
    local sampleCount = cars[1].sCount
    local startS
    for s = 1, sampleCount do
        local valid, moving = 0, 0
        for _, c in ipairs(cars) do
            if sampleOk(c, s) then
                valid = valid + 1
                if c.sSpeed[s] > 3 then moving = moving + 1 end
            end
        end
        if valid >= 2 and moving * 2 >= valid then startS = s; break end
    end
    if not startS then return nil, nil end
    local startFrame = frameOf(cars[1], startS) - 1

    local session = ac.getSession(sim.currentSessionIndex)
    if not session or session.type ~= ac.SessionType.Race then return startFrame, nil end

    -- Leader's distance at each sample, and the samples where it crosses the line.
    local timedEnd = session.isTimedRace and session.durationMinutes > 0
        and startFrame + session.durationMinutes * 60000 / ms or nil
    local crossingsAfterTime = 0
    local needed = session.hasAdditionalLap and 2 or 1
    local prevLead
    for s = startS, sampleCount do
        local lead
        for _, c in ipairs(cars) do
            local t = c.total[s]
            if t and (not lead or t > lead) then lead = t end
        end
        if lead and prevLead and floor(lead) > floor(prevLead) then
            local frame = frameOf(cars[1], s) - 1
            if timedEnd then
                if frame >= timedEnd then
                    crossingsAfterTime = crossingsAfterTime + 1
                    if crossingsAfterTime >= needed then return startFrame, frame end
                end
            elseif session.laps > 0 and floor(lead) >= session.laps then
                return startFrame, frame
            end
        end
        prevLead = lead or prevLead
    end
    return startFrame, nil
end

-- Keeps events from 3s before the start to 10s after the end; after the end, only
-- contact between cars counts.
local function limitToRaceWindow(events, startFrame, endFrame, ms)
    local out = {}
    local first = startFrame and startFrame - 3000 / ms
    local last = endFrame and endFrame + 10000 / ms
    for _, e in ipairs(events) do
        local keep = not first or e.frame >= first
        if keep and endFrame and e.frame > endFrame then
            keep = e.frame <= last and e.kind == "contact_car"
        end
        if keep then out[#out + 1] = e end
    end
    return out
end

-- Overtakes are found pair by pair: whenever two cars swap order on the road and the new
-- order holds for POSITION_HOLD_SEC. This doesn't depend on what the rest of the field is
-- doing, and works the same if either car is off track. Distance includes laps, so
-- lapping a backmarker isn't a swap.
local PASS_CLOSE_LAPS = 0.02    -- cars must be this close when they swap (rules out bad readings)
local PASS_MERGE_SEC = 2        -- several passes this close together become one event

local function rankAt(cars, c, s)
    local t, rank = c.total[s], 1
    for _, d in ipairs(cars) do
        if d ~= c and d.total[s] and d.total[s] > t then rank = rank + 1 end
    end
    return rank
end

local function detectPositions(cars, ms, step, events)
    local dt = step * ms / 1000
    local hold = max(1, math.ceil(POSITION_HOLD_SEC / dt))
    local sampleCount = cars[1].sCount
    local swaps = {}

    for j = 1, #cars - 1 do
        local a = cars[j]
        for k = j + 1, #cars do
            local b = cars[k]
            local sign, candSign, candCount, candS
            for s = 1, sampleCount do
                local ta, tb = a.total[s], b.total[s]
                if ta and tb and ta ~= tb then
                    local now = ta > tb and 1 or -1
                    if not sign then
                        sign = now
                    elseif now == sign then
                        candSign = nil
                    else
                        if candSign == now then
                            candCount = candCount + 1
                        else
                            candSign, candCount, candS = now, 1, s
                        end
                        if candCount >= hold then
                            local closeA, closeB = a.total[candS], b.total[candS]
                            if closeA and closeB and abs(closeA - closeB) < PASS_CLOSE_LAPS then
                                local winner, loser = now == 1 and a or b, now == 1 and b or a
                                swaps[#swaps + 1] = {s = candS, winner = winner, loser = loser}
                            end
                            sign, candSign = now, nil
                        end
                    end
                end
            end
            yieldIfDue()
        end
    end
    table.sort(swaps, function(x, y) return x.s < y.s end)

    -- One event per car per burst of passes.
    local mergeSamples = PASS_MERGE_SEC / dt
    local open = {}
    local function add(kind, c, other, s)
        local key = kind .. c.index
        local e = open[key]
        if e and s - e._s <= mergeSamples then
            e.others[#e.others + 1] = other.index
            e._s, e.last = s, frameOf(c, s) - 1
        else
            local before = max(1, s - 1)
            e = makeEvent(kind, c, frameOf(c, s) - 1, frameOf(c, s) - 1, {others = {other.index}, _s = s})
            e.from = c.total[before] and rankAt(cars, c, before) or nil
            open[key] = e
            events[#events + 1] = e
        end
        local after = min(sampleCount, s + hold)
        e.to = c.total[after] and rankAt(cars, c, after) or e.from
    end
    for _, sw in ipairs(swaps) do
        add("gained_position", sw.winner, sw.loser, sw.s)
        add("lost_position", sw.loser, sw.winner, sw.s)
    end
    for _, e in pairs(open) do e._s = nil end
    for _, e in ipairs(events) do e._s = nil end
end

-- Marks the samples where each car is in the pit lane (c.sPit[s] = true).
local function markPitSamples(cars, spline, pit)
    for _, c in ipairs(cars) do
        c.sPit = {}
        for s = 1, c.sCount do
            if sampleOk(c, s) then
                local f = frameOf(c, s)
                local x, y, z = c.x[f], c.y[f], c.z[f]
                if nearPitLane(pit, x, y, z) then
                    -- Pit entry and exit share the racing surface; events there still count.
                    local onTrack = false
                    local prog = c.sProg[s]
                    if spline and prog then
                        local idx = splineIndex(prog)
                        local lat = (x - spline.x[idx]) * spline.nx[idx] + (z - spline.z[idx]) * spline.nz[idx]
                        onTrack = abs(lat) <= max(spline.left[idx], spline.right[idx])
                    end
                    c.sPit[s] = not onTrack
                end
            end
            if s % 1024 == 0 then yieldIfDue() end
        end
    end
end

-- Drops events where an involved car is in the pit lane at the event's start or end.
local function removePitEvents(cars, events)
    local byIndex = {}
    for _, c in ipairs(cars) do byIndex[c.index] = c end
    local function inPit(index, frame)
        local c = byIndex[index]
        if not c then return false end
        local s = min(c.sCount, max(1, floor(frame / c.step + 0.5) + 1))
        return c.sPit[s] == true
    end
    local function pitAt(index, e)
        return inPit(index, e.frame) or inPit(index, e.last)
    end
    local out = {}
    for _, e in ipairs(events) do
        local keep = not pitAt(e.car, e)
        if keep and e.other then keep = not pitAt(e.other, e) end
        if keep and e.others then
            local others = {}
            for _, o in ipairs(e.others) do
                if not pitAt(o, e) then others[#others + 1] = o end
            end
            e.others = others
            keep = #others > 0
        end
        if keep and e.involved then
            local involved = {}
            for _, o in ipairs(e.involved) do
                if not pitAt(o, e) then involved[#involved + 1] = o end
            end
            e.involved = involved
        end
        if keep then out[#out + 1] = e end
    end
    return out
end

local function analyze(path)
    local sim = ac.getSim()
    local cars, samples, ms, step, spline = readReplay(path, sim)
    local events = {}
    SCAN.message = "Finding contact between cars"
    local contacts = detectCarContacts(cars, samples, ms, events)
    SCAN.message = "Finding other events"
    detectTrackContacts(cars, ms, step, contacts, events)
    detectSlides(cars, ms, step, spline, events)
    addControlLossInvolvement(cars, ms, events)
    detectOffTracks(cars, ms, step, spline, events)
    SCAN.raceStartFrame, SCAN.raceEndFrame = nil, nil
    if isRaceReplay(path, sim) then
        computeTotals(cars, ms, step)
        detectPositions(cars, ms, step, events)
        local startFrame, endFrame = detectRaceWindow(cars, ms, step, sim)
        SCAN.raceStartFrame, SCAN.raceEndFrame = startFrame, endFrame
        ac.log(string.format("Timeline race window: start=%s end=%s", tostring(startFrame), tostring(endFrame)))
        events = limitToRaceWindow(events, startFrame, endFrame, ms)
    end
    local pit = loadPitLane()
    if pit then
        markPitSamples(cars, spline, pit)
        events = removePitEvents(cars, events)
    end
    table.sort(events, function(a, b)
        if a.frame ~= b.frame then return a.frame < b.frame end
        return a.car < b.car
    end)
    return events
end

------------------------------------------------------------------------------
-- Driving the scan
------------------------------------------------------------------------------

local function closeFile()
    if openFile then pcall(function() openFile:close() end); openFile = nil end
end

-- A scan's per-car data is large and all garbage once it ends. The collector only runs a
-- full cycle after enough new allocation, which the UI alone takes a long time to reach, so
-- free it straight away.
local function freeScanData()
    collectgarbage("collect")
end

function SCAN.reset(message)
    closeFile()
    local wasScanning = co ~= nil
    co = nil
    SCAN.status, SCAN.message, SCAN.progress, SCAN.events = "idle", message or "", 0, {}
    SCAN.path, SCAN.key = nil, nil
    if wasScanning then freeScanData() end
end

function SCAN.start(path)
    SCAN.reset()
    SCAN.path, SCAN.key = path, SCAN.replayKey(ac.getSim())
    SCAN.status, SCAN.message = "scanning", "Reading replay file"
    co = coroutine.create(function() return analyze(path) end)
end

-- Call every frame; does a few milliseconds of work at a time.
function SCAN.update()
    if SCAN.status ~= "scanning" then return end
    local sim = ac.getSim()
    if not sim.isReplayActive or SCAN.replayKey(sim) ~= SCAN.key then
        SCAN.reset("Replay changed")
        return
    end
    sliceStart = os.clock()
    local ok, result = coroutine.resume(co)
    if not ok then
        closeFile(); co = nil
        SCAN.status = "error"
        SCAN.message = tostring(result):gsub("^.-:%d+: ", "")
        ac.log("Timeline scan failed: " .. tostring(result))
        freeScanData()
    elseif coroutine.status(co) == "dead" then
        co = nil
        SCAN.events, SCAN.status, SCAN.progress = result, "done", 1
        SCAN.message = #result .. " events found"
        freeScanData()
    end
end

return SCAN
