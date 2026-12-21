-- Records a whole capture as one OBS video (through obs.lua) and names the
-- file from the replay: drivers, session, lap, track, car and the LFM session ID.
--
-- Off unless settings.ini has [OBS] ENABLED=1. Other keys: HOST, PORT and PASSWORD (obs-websocket's
-- server port and password; empty = read from OBS's own obs-websocket config), RECORD_DIRECTORY (empty = Videos\LFM Auto
-- Report), PROFILE (name of the OBS profile and scene collection the app uses), WIDTH, HEIGHT, FPS,
-- AUTO_LAUNCH (start OBS if it isn't running, default 1) and OBS_PATH (obs64.exe, empty = look in
-- the usual install folders). OBS's WebSocket server must be turned on once in OBS itself.
--
-- For a capture OBS switches to that profile and scene collection, which capture the AC window;
-- the user's own ones are put back when the capture ends or is cancelled.
--
-- The file naming follows AC Incident Recorder's LFM convention (MIT, Copyright (c) 2026 xMyKell):
--   <reporter>_vs_<reported>_<race|quali>_lap<N>_<track>_<car>[_<LFM id>]
-- Qualifying clips always use lap0. The lap is Driver 1's at the start of the capture.

local obs = require("obs")
local scan = require("replayscan")

local RECORDER = {
    enabled = false,
    host = "127.0.0.1",
    port = nil,       -- nil = read from OBS's obs-websocket config
    password = "",
    directory = "",
    profile = "LFMAutoReport",
    width = 1920,
    height = 1080,
    fps = 60,
    autoLaunch = true,
    obsPath = "",
    lastOutputPath = nil,
    lastError = nil,
}

-- Extensions OBS can record to, checked so a new file never takes an existing name.
local EXTENSIONS = {"mp4", "mkv", "mov", "flv", "ts", "m3u8", "hybrid.mp4", "fragmented.mp4"}

local job = nil       -- per-capture naming data, set by beginJob
local generation = 0  -- bumped by abort, so answers from OBS for an aborted pass are recognised
local recording = false

local settingsIni = nil

-- <user>\Videos\LFM Auto Report. CSP has no Videos folder ID, so it is found next to Documents.
function RECORDER.defaultDirectory()
    local documents = ac.getFolder(ac.FolderID.Documents):gsub("[/\\]+$", "")
    local home = documents:match("^(.*)[/\\][^/\\]+$") or documents
    return home .. "\\Videos\\LFM Auto Report"
end

-- Folder recordings go to: the one set in settings, or the default.
function RECORDER.recordDirectory()
    return RECORDER.directory ~= "" and RECORDER.directory or RECORDER.defaultDirectory()
end

-- Both saved in settings.ini; they take effect at the next capture.
function RECORDER.setEnabled(on)
    RECORDER.enabled = on
    settingsIni:setAndSave("OBS", "ENABLED", on and 1 or 0)
end

-- "" means the default folder.
function RECORDER.setDirectory(dir)
    dir = tostring(dir or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub('^"(.*)"$', "%1")
    RECORDER.directory = dir
    settingsIni:setAndSave("OBS", "RECORD_DIRECTORY", dir)
end

function RECORDER.loadSettings(ini)
    settingsIni = ini
    RECORDER.enabled = ini:get("OBS", "ENABLED", 0) == 1
    RECORDER.host = ini:get("OBS", "HOST", "127.0.0.1")
    RECORDER.port = tonumber(ini:get("OBS", "PORT", ""))  -- nil = OBS's own port
    RECORDER.password = ini:get("OBS", "PASSWORD", "")
    RECORDER.directory = ini:get("OBS", "RECORD_DIRECTORY", "")
    RECORDER.profile = ini:get("OBS", "PROFILE", "LFMAutoReport")
    RECORDER.width = ini:get("OBS", "WIDTH", 1920)
    RECORDER.height = ini:get("OBS", "HEIGHT", 1080)
    RECORDER.fps = ini:get("OBS", "FPS", 60)
    RECORDER.autoLaunch = ini:get("OBS", "AUTO_LAUNCH", 1) == 1
    RECORDER.obsPath = ini:get("OBS", "OBS_PATH", "")
end

-- On in settings and OBS installed. The saved setting is kept when OBS is missing, so it
-- comes back on its own once OBS is installed.
function RECORDER.isEnabled()
    return RECORDER.enabled and RECORDER.isObsInstalled()
end

------------------------------------------------------------------------------
-- File naming
------------------------------------------------------------------------------

-- Safe for a file name and for OBS's FilenameFormatting: no separators, spaces, underscores or %.
local function safePart(t)
    local v = tostring(t or ""):gsub('[%c<>:"/\\|?*%%%s_]+', "-"):gsub("^[%.%-]+", ""):gsub("[%.%-]+$", "")
    if #v > 40 then
        local cut = 41
        while cut > 1 and v:byte(cut) >= 128 and v:byte(cut) < 192 do cut = cut - 1 end
        v = v:sub(1, cut - 1)
    end
    return v ~= "" and v or "unknown"
end

-- Last word of the driver's name, without online prefixes ("#12 | ") or tags ("[TEAM]", "(GUEST)", "#12").
local function surname(carIndex)
    local n = tostring(ac.getDriverName(carIndex) or "")
        :gsub("^%s*#%d+%s*|%s*", ""):gsub("%s*%b[]%s*$", ""):gsub("%s*%b()%s*$", ""):gsub("%s*#%d+%s*$", "")
    return safePart(n:match("(%S+)%s*$") or ("car" .. tostring(carIndex)))
end

local function sessionFor(sim, path)
    local file = (path or ""):lower():match("[^/\\]+$") or ""
    local code = file:match("^ac_%d+%-%d+_([qr])_")
    if code then return code == "q" and "quali" or "race" end
    if file:find("%f[%a]quali%f[%A]") or file:find("%f[%a]qualifying%f[%A]") then return "quali" end
    if file:find("%f[%a]race%f[%A]") then return "race" end
    if sim.raceSessionType == ac.SessionType.Qualify then return "quali" end
    return "race"
end

-- LFM session ID from the replay's CSP extension block: SERVER_NAME in [REMOTE] reads
-- "lowfuelmotorsport.com | <session id> | <n>". CSP v1 stores a 32-bit offset to the extension
-- after its footer signature; only the start of the extension is read.
local function replayLFMID(path)
    if not path then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local ok, id = pcall(function()
        local size = f:seek("end", 0)
        if not size or size < 31 or not f:seek("set", size - 31) then return end
        local footer = f:read(31)
        if not footer or footer:sub(1, 23) ~= "__AC_SHADERS_PATCH_v1__" then return end
        local a, b, c, d = footer:byte(24, 27)
        local offset = a + b * 256 + c * 65536 + d * 16777216
        if offset >= size - 31 or not f:seek("set", offset) then return end
        local data = f:read(math.min(262144, size - 31 - offset))
        local remote = data and data:match("%[REMOTE%][ \t]*\r?\n([^%[]*)")
        if not remote then return end
        for line in remote:gmatch("[^\r\n]+") do
            local value = line:match("^%s*SERVER_NAME%s*=%s*(.*)$")
            if value then
                local found = value:lower():match([[^%s*['"]?%s*lowfuelmotorsport%.com%s*|%s*(%d+)%s*|%s*%d+%s*['"]?%s*$]])
                if found and #found <= 16 and not found:match("^0+$") then return found end
                return
            end
        end
    end)
    f:close()
    if ok then return id end
end

local function trackName()
    return safePart(ac.getTrackID():lower():gsub("^ks_", ""):gsub("^rt_", ""))
end

local function carModel(carIndex)
    local model = tostring(ac.getCarID(carIndex) or ""):lower():gsub("^ks_", "")
    if model:find("mx5", 1, true) or model:find("mx%-5") then model = "mx5" end
    return safePart(model)
end

------------------------------------------------------------------------------
-- Connecting, starting OBS first if it isn't running
------------------------------------------------------------------------------

local LAUNCH_WAIT_SEC = 45   -- how long a freshly started OBS gets to open its WebSocket server
local CONNECT_WAIT_SEC = 5   -- how long one connection attempt may take
local SERVER_OFF_HINT = "turn on Tools > WebSocket Server Settings > Enable WebSocket server in OBS,"
    .. " and check its port and password match settings.ini, if PORT or PASSWORD is set there"

-- obs64.exe: OBS_PATH from settings, else the usual installer and Steam locations.
local function findObs()
    local candidates = {}
    if RECORDER.obsPath ~= "" then candidates[#candidates + 1] = RECORDER.obsPath end
    candidates[#candidates + 1] = "C:\\Program Files\\obs-studio\\bin\\64bit\\obs64.exe"
    candidates[#candidates + 1] = "C:\\Program Files (x86)\\obs-studio\\bin\\64bit\\obs64.exe"
    -- Steam's OBS Studio, in the same Steam library as AC.
    local common = ac.getFolder(ac.FolderID.Root):gsub("[/\\]+$", ""):match("^(.*)[/\\][^/\\]+$")
    if common then candidates[#candidates + 1] = common .. "\\OBS Studio\\bin\\64bit\\obs64.exe" end
    for _, path in ipairs(candidates) do
        if io.fileExists(path) then return path end
    end
    return nil
end

-- obs-websocket's config.json: a portable install keeps it beside OBS, a normal one in
-- AppData\Roaming. CSP's AppData folder may be Roaming or its parent, so both are tried.
local function obsWebSocketConfigPaths()
    local rel = "\\obs-studio\\plugin_config\\obs-websocket\\config.json"
    local paths = {}
    local exe = findObs()
    local root = exe and exe:match("^(.*)[/\\]bin[/\\]64bit[/\\][^/\\]+$")
    if root then paths[#paths + 1] = root .. "\\config" .. rel end
    local appData = ac.getFolder(ac.FolderID.AppData):gsub("[/\\]+$", "")
    paths[#paths + 1] = appData .. rel
    paths[#paths + 1] = appData .. "\\Roaming" .. rel
    local local_ = ac.getFolder(ac.FolderID.AppDataLocal):gsub("[/\\]+$", "")
    local parent = local_:match("^(.*)[/\\][^/\\]+$")
    if parent then paths[#paths + 1] = parent .. "\\Roaming" .. rel end
    return paths
end

-- OBS's saved WebSocket settings as a table, or nil if the config can't be found or read.
-- Read on every connection attempt, so a port or password changed in OBS is picked up.
local function readObsWebSocketConfig()
    for _, path in ipairs(obsWebSocketConfigPaths()) do
        local data = io.fileExists(path) and io.load(path)
        if data then
            local ok, cfg = pcall(JSON.parse, data)
            if ok and type(cfg) == "table" then return cfg end
        end
    end
    return nil
end

-- Port and password to connect with: PORT and PASSWORD from settings.ini when set, else the
-- ones saved in OBS's own WebSocket settings (port 4455 and no password if those can't be read,
-- and no password when OBS has authentication off).
local function connectTarget()
    local cfg = (RECORDER.port == nil or RECORDER.password == "") and readObsWebSocketConfig() or nil
    local port = RECORDER.port or (cfg and tonumber(cfg.server_port)) or 4455
    local password = RECORDER.password
    if password == "" and cfg and cfg.auth_required ~= false and type(cfg.server_password) == "string" then
        password = cfg.server_password
    end
    return port, password
end

-- Whether OBS is installed (obs64.exe found). Looked up again at most every few seconds, so
-- installing OBS or setting OBS_PATH while AC runs is noticed without a file check every frame.
local INSTALL_CHECK_SEC = 5
local installed, installCheckedAt = nil, -math.huge

function RECORDER.isObsInstalled()
    local now = os.time()
    if installed == nil or now - installCheckedAt >= INSTALL_CHECK_SEC then
        installed, installCheckedAt = findObs() ~= nil, now
    end
    return installed
end

-- callback(running): whether an obs64.exe process exists.
local function isObsRunning(callback)
    local ok = pcall(os.runConsoleProcess, {
        filename = "tasklist",
        arguments = {"/FI", "IMAGENAME eq obs64.exe", "/NH", "/FO", "CSV"},
        timeout = 5000,
    }, function(err, result)
        local out = result and result.stdout or ""
        callback(not err and out:lower():find("obs64.exe", 1, true) ~= nil)
    end)
    if not ok then callback(false) end
end

-- Starts OBS minimized to the tray. It keeps running after AC closes. Returns ok, err.
local function launchObs()
    local exe = findObs()
    if not exe then
        return false, "OBS isn't running and wasn't found. Start OBS, or set OBS_PATH in settings.ini"
    end
    local args = {"--minimize-to-tray", "--disable-shutdown-check"}
    -- Make OBS's server use the port and password set in settings.ini, if any; otherwise OBS
    -- keeps its own, which connectTarget reads.
    if RECORDER.port then
        args[#args + 1] = "--websocket_port"
        args[#args + 1] = tostring(RECORDER.port)
    end
    if RECORDER.password ~= "" then
        args[#args + 1] = "--websocket_password"
        args[#args + 1] = RECORDER.password
    end
    local ok, err = pcall(os.runConsoleProcess, {
        filename = exe,
        arguments = args,
        -- OBS finds its data files relative to the working folder, so it must be bin\64bit.
        workingDirectory = exe:match("^(.*)[/\\][^/\\]+$"),
        terminateWithScript = false,
        assignJob = false,
    }, function() end)
    if not ok then return false, "could not start OBS: " .. tostring(err) end
    ac.log("OBS: started " .. exe)
    return true
end

-- One connection attempt. callback(ok, err) once identified, failed or timed out.
local function tryConnect(callback)
    obs.close()
    local port, password = connectTarget()
    obs.connect(RECORDER.host, port, password)
    local waited = 0
    local function check()
        if obs.state == "ready" then return callback(true) end
        if obs.state ~= "connecting" or waited >= CONNECT_WAIT_SEC then
            return callback(false, obs.error or "no answer from OBS")
        end
        waited = waited + 0.25
        setTimeout(check, 0.25)
    end
    check()
end

-- Connects to OBS, starting it first if it isn't running and AUTO_LAUNCH is on. callback(ok, err).
local function connectObs(callback)
    if obs.state == "ready" then return callback(true) end
    tryConnect(function(ok, err)
        if ok then return callback(true) end
        if not RECORDER.autoLaunch then
            return callback(false, "can't reach OBS (" .. tostring(err) .. "). Start OBS and " .. SERVER_OFF_HINT)
        end
        isObsRunning(function(running)
            if running then
                return callback(false, "OBS is running but its WebSocket server didn't answer on port "
                    .. tostring((connectTarget())) .. ": " .. SERVER_OFF_HINT)
            end
            local launched, launchErr = launchObs()
            if not launched then return callback(false, launchErr) end
            -- Retry until OBS has loaded and opened its server.
            local started = os.time()
            local function retry()
                tryConnect(function(connected)
                    if connected then return callback(true) end
                    if os.time() - started >= LAUNCH_WAIT_SEC then
                        return callback(false, "started OBS, but its WebSocket server didn't answer: " .. SERVER_OFF_HINT)
                    end
                    setTimeout(retry, 1)
                end)
            end
            setTimeout(retry, 2)
        end)
    end)
end

------------------------------------------------------------------------------
-- OBS profile: our own for the whole capture, the user's put back afterwards
------------------------------------------------------------------------------

local prep = "idle"       -- idle | preparing | ready | failed (for the current capture)
local prepError = nil
local onPrepared = nil    -- a startRecording waiting for prepare to finish
local inFlight = false    -- obs.prepare is running
local restoring = false   -- obs.restore is running
local queued = false      -- a prepare waiting for the previous capture's switch or restore
local prepareObs

local function restoreObs()
    if not queued then prep, onPrepared = "idle", nil end
    if restoring then return end
    restoring = true
    obs.restore(function(ok, err)
        restoring = false
        if not ok then
            RECORDER.lastError = err
            ac.log("OBS: could not restore your profile and scene collection: " .. tostring(err))
        end
        if queued then
            queued = false
            prepareObs()
        end
    end)
end

prepareObs = function()
    prep, prepError = "preparing", nil
    if restoring or inFlight then
        queued = true
        return
    end
    inFlight = true
    local gen = generation
    local directory = RECORDER.recordDirectory()
    io.createDir(directory)

    local function finished(ok, err)
        inFlight = false
        if gen ~= generation then
            -- The capture ended while OBS was switching over: switch it back.
            restoreObs()
            return
        end
        prep, prepError = ok and "ready" or "failed", err
        if not ok then
            RECORDER.lastError = err
            ac.log("OBS setup failed: " .. tostring(err))
        end
        local waiting = onPrepared
        onPrepared = nil
        if waiting then waiting() end
    end

    connectObs(function(connected, connectErr)
        if not connected then return finished(false, connectErr) end
        if gen ~= generation then return finished(true) end -- cancelled: nothing switched yet
        obs.prepare({
            name = RECORDER.profile,
            width = RECORDER.width,
            height = RECORDER.height,
            fps = RECORDER.fps,
            directory = directory,
        }, finished)
    end)
end

-- Called when a capture starts. drivers: state.init.selectedDrivers (Driver 1 first).
function RECORDER.beginJob(drivers)
    local sim = ac.getSim()
    local path = scan.path or scan.findReplayPath(sim)
    local reporter = drivers[1].carIndex
    -- The first added driver that isn't Driver 1's car, since a car can be added more than once.
    local reported = nil
    for i = 2, #drivers do
        if drivers[i].carIndex ~= reporter then reported = drivers[i].carIndex break end
    end
    job = {
        reporter = reporter,
        reported = reported,
        session = sessionFor(sim, path),
        track = trackName(),
        car = carModel(reporter),
        lfmID = replayLFMID(path),
        lap = nil,
    }
    RECORDER.lastError, RECORDER.lastOutputPath = nil, nil
    if RECORDER.enabled then
        prepareObs()
    end
end

-- File name (no extension) for the capture's video. Called when recording starts, with the replay
-- at Driver 1's start, which gives the lap.
function RECORDER.jobFilename()
    if not job then return nil end
    if job.lap == nil then
        if job.session == "quali" then
            job.lap = 0
        else
            local car = ac.getCar(job.reporter)
            job.lap = (car and car.lapCount or 0) + 1
        end
    end
    local parts = {surname(job.reporter)}
    if job.reported then
        parts[#parts + 1] = "vs"
        parts[#parts + 1] = surname(job.reported)
    end
    parts[#parts + 1] = job.session
    parts[#parts + 1] = "lap" .. job.lap
    parts[#parts + 1] = job.track
    parts[#parts + 1] = job.car
    if job.lfmID then parts[#parts + 1] = job.lfmID end
    return table.concat(parts, "_")
end

-- stem, or stem_2, stem_3, ... whichever has no file in dir yet.
local function availableName(dir, stem)
    if not dir or dir == "" then return stem end
    dir = dir:gsub("[/\\]+$", "")
    for n = 1, 999 do
        local name = n == 1 and stem or (stem .. "_" .. n)
        local taken = false
        for _, ext in ipairs(EXTENSIONS) do
            if io.fileExists(dir .. "/" .. name .. "." .. ext) then taken = true; break end
        end
        if not taken then return name end
    end
    return stem
end

------------------------------------------------------------------------------
-- Pass recording
------------------------------------------------------------------------------

function RECORDER.isRecording()
    return recording
end

-- The whole capture is one video, recording from the first pass's start to the last pass's end.

-- Starts recording. Call with the replay paused at the first pass's first frame; finish(ok, err)
-- once OBS is recording, then resume the replay. Also waits for OBS's switch to our profile.
function RECORDER.startRecording(finish)
    local gen = generation
    if not job then return finish(false, "no capture job") end
    if prep == "preparing" then
        onPrepared = function()
            if gen == generation then RECORDER.startRecording(finish) end
        end
        return
    end
    if prep ~= "ready" then return finish(false, prepError or "OBS is not set up") end
    if recording then return finish(true) end

    local stem = RECORDER.jobFilename()
    local function start(dir)
        local filename = availableName(dir, stem)
        obs.startRecording({filename = filename}, function(ok, err)
            if gen ~= generation then
                -- Aborted while OBS was starting: never leave it recording.
                if ok then obs.stopRecording(function() end) end
                return
            end
            recording = ok
            if not ok then RECORDER.lastError = err end
            ac.log(ok and ("OBS recording: " .. filename) or ("OBS recording failed: " .. tostring(err)))
            finish(ok, err)
        end)
    end

    obs.getRecordDirectory(function(ok, _, dir)
        if gen ~= generation then return end
        start(ok and dir or nil)
    end)
end

-- Stops recording after the last pass. finish(ok, err, outputPath) once OBS has finished the file.
function RECORDER.stopRecording(finish)
    local gen = generation
    if not recording then return finish(true) end
    obs.stopRecording(function(ok, err, outputPath)
        recording = false
        if ok then RECORDER.lastOutputPath = outputPath else RECORDER.lastError = err end
        ac.log(ok and ("OBS saved: " .. tostring(outputPath)) or ("OBS stop failed: " .. tostring(err)))
        if gen ~= generation then return end
        finish(ok, err, outputPath)
    end)
end

-- Capture finished or was cancelled: stop any recording still running, put the user's OBS
-- profile and scene collection back, and forget the job. A switch still in progress is put
-- back once it finishes.
function RECORDER.endJob()
    generation = generation + 1
    if recording then
        recording = false
        obs.stopRecording(function(ok, err, outputPath)
            ac.log(ok and ("OBS saved (aborted): " .. tostring(outputPath)) or ("OBS stop failed: " .. tostring(err)))
        end)
    end
    queued = false
    if inFlight then
        -- prepare's answer sees the new generation and restores.
        prep, onPrepared = "idle", nil
    else
        restoreObs()
    end
    job = nil
end

return RECORDER
