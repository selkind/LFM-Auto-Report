-- Minimal obs-websocket v5 client, used to record capture passes with the user's own OBS.
-- Adapted from CrashReport's obs.lua. Protocol: obs-websocket docs/generated/protocol.md.
-- Only talks to OBS on this PC (OBS 28+ ships obs-websocket v5, default port 4455).
--
-- For a capture it switches OBS to its own profile and scene collection (prepare), records each
-- pass there (startRecording/stopRecording), then puts the user's own ones back (restore).

local OBS = {
    state = "idle", -- idle | connecting | ready | failed | closed
    error = nil,
}

local sock, identified, nextId = nil, false, 0
local pending, queue = {}, {}

local function send(t)
    sock(JSON.stringify(t))
end

-- obs-websocket needs the raw 32-byte digest. Handles CSP returning either hex text or raw bytes.
local function sha256(data)
    local h = ac.checksumSHA256(data)
    if h and #h == 64 and h:match("^%x+$") then
        h = h:gsub("..", function(c) return string.char(tonumber(c, 16)) end)
    end
    return h
end

local function failAllPending(reason)
    local callbacks = pending
    pending, queue = {}, {}
    for _, cb in pairs(callbacks) do
        if cb then cb(false, {}, {code = -1, comment = reason}) end
    end
end

-- callback(ok, responseData, requestStatus). Requests made before OBS has identified us are queued.
function OBS.request(requestType, requestData, callback)
    if OBS.state ~= "connecting" and OBS.state ~= "ready" then
        if callback then callback(false, {}, {code = -1, comment = OBS.error or "not connected to OBS"}) end
        return
    end
    nextId = nextId + 1
    local id = "lfmautoreport-" .. nextId
    pending[id] = callback or false
    local msg = {op = 6, d = {requestType = requestType, requestId = id, requestData = requestData}}
    if identified then send(msg) else queue[#queue + 1] = msg end
end

function OBS.isConnected()
    return OBS.state == "connecting" or OBS.state == "ready"
end

local connection = 0 -- bumped per connect, so events from an earlier, dropped socket are ignored

function OBS.connect(host, port, password)
    if OBS.isConnected() then return end
    if sock then OBS.close() end
    connection = connection + 1
    local mine = connection
    OBS.state, OBS.error = "connecting", nil
    identified = false
    local created, result = pcall(web.socket, string.format("ws://%s:%d", host, port), function(data)
        if mine ~= connection then return end
        local ok, msg = pcall(JSON.parse, data)
        if not ok or type(msg) ~= "table" or type(msg.d) ~= "table" then return end
        if msg.op == 0 then -- Hello: answer with Identify, authenticated if OBS asks for it
            local d = {rpcVersion = 1, eventSubscriptions = 0}
            local a = msg.d.authentication
            if a then
                local secret = ac.encodeBase64(sha256((password or "") .. a.salt))
                d.authentication = ac.encodeBase64(sha256(secret .. a.challenge))
            end
            send({op = 1, d = d})
        elseif msg.op == 2 then -- Identified
            identified, OBS.state = true, "ready"
            for _, m in ipairs(queue) do send(m) end
            queue = {}
        elseif msg.op == 7 then -- RequestResponse
            local cb = pending[msg.d.requestId]
            pending[msg.d.requestId] = nil
            local status = msg.d.requestStatus or {}
            if cb then cb(status.result == true, msg.d.responseData or {}, status) end
        end
    end, {
        encoding = "utf8",
        onError = function(err)
            if mine ~= connection then return end
            OBS.state, OBS.error = "failed", tostring(err)
            failAllPending(OBS.error)
        end,
        onClose = function(reason)
            if mine ~= connection then return end
            if OBS.state ~= "closed" then
                OBS.state, OBS.error = "failed", "connection closed: " .. tostring(reason)
            end
            failAllPending(OBS.error or "connection closed")
        end,
    })
    if created then
        sock = result
    else
        sock, OBS.state, OBS.error = nil, "failed", tostring(result)
    end
end

function OBS.close()
    if sock then
        OBS.state = "closed"
        connection = connection + 1
        pcall(sock.close)
        sock, identified = nil, false
        failAllPending("connection closed")
    end
end

------------------------------------------------------------------------------
-- Request sequencing
------------------------------------------------------------------------------

-- Runs steps one after another. Each step is function(nextStep, fail). finish(ok, err) runs at the end.
local function chain(steps, finish)
    local i = 0
    local function nextStep()
        i = i + 1
        if i > #steps then return finish(true) end
        steps[i](nextStep, function(err) finish(false, err) end)
    end
    nextStep()
end

-- A step sending one request. onOk(data) may return an error string to fail the chain.
-- requestData may be a function, called when the step runs (for values earlier steps found).
-- okCodes: error codes that still count as success.
local function req(requestType, requestData, onOk, okCodes)
    return function(nextStep, fail)
        local data = type(requestData) == "function" and requestData() or requestData
        OBS.request(requestType, data, function(ok, response, status)
            if not ok and not (okCodes and okCodes[status.code]) then
                return fail(string.format("%s failed (%s %s)", requestType, tostring(status.code), tostring(status.comment)))
            end
            if onOk then
                local err = onOk(response)
                if err then return fail(err) end
            end
            nextStep()
        end)
    end
end

-- Repeats a request every 0.25 s until test(data) is true; fails with `what` after timeoutSec.
-- OBS answers StartRecord and StopRecord before the output has actually changed state.
local function waitFor(requestType, test, what, timeoutSec)
    return function(nextStep, fail)
        local waited = 0
        local function try()
            OBS.request(requestType, nil, function(ok, data)
                if ok and test(data) then return nextStep() end
                if not OBS.isConnected() then return fail(OBS.error or "connection to OBS lost") end
                if waited >= (timeoutSec or 10) then return fail("timed out waiting for " .. what) end
                waited = waited + 0.25
                setTimeout(try, 0.25)
            end)
        end
        try()
    end
end

------------------------------------------------------------------------------
-- Recording
------------------------------------------------------------------------------

local function contains(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then return true end
    end
    return false
end

local function sameVideo(a, b)
    if not a or not b then return false end
    for _, k in ipairs({"baseWidth", "baseHeight", "outputWidth", "outputHeight", "fpsNumerator", "fpsDenominator"}) do
        if a[k] ~= b[k] then return false end
    end
    return true
end

-- OBS expands %-codes in FilenameFormatting (%CCYY, %hh, ...), so a literal % can't appear in a name.
local function escapeFormatting(name)
    return (name:gsub("%%", "-"))
end

-- The window capture's source name, and its settings. capture_audio records only AC's own sound
-- (no desktop audio, voice chat or microphone); it needs Windows 10 2004 or later.
local INPUT = "LFMAutoReport AC window"
local CAPTURE = {window = "Assetto Corsa:acsW:acs.exe", method = 2, cursor = false, capture_audio = true}

local saved = {} -- the user's profile, scene collection and canvas while ours are active
local scene      -- our scene, once prepare has found it

function OBS.isPrepared()
    return scene ~= nil
end

-- Switches OBS to its own profile and scene collection, both named opts.name (created on first
-- use), so the user's own OBS setup is never changed. In them: a opts.width x opts.height canvas at
-- opts.fps, recording into opts.directory (if given) and a capture of the AC window filling the frame.
-- Every profile setting is written only after OBS confirms our profile is the active one.
-- Refuses if OBS is already recording or streaming. Call restore afterwards, also after a failure.
-- finish(ok, err, videoSettings).
function OBS.prepare(opts, finish)
    local collections, profiles, video, itemId
    local target = {
        baseWidth = opts.width, baseHeight = opts.height,
        outputWidth = opts.width, outputHeight = opts.height,
        fpsNumerator = opts.fps, fpsDenominator = 1,
    }
    local function profileParam(category, name, value)
        return req("SetProfileParameter", {parameterCategory = category, parameterName = name, parameterValue = value})
    end
    local function isOurProfile(d) return d.currentProfileName == opts.name end
    scene = nil
    chain({
        req("GetRecordStatus", nil, function(d) if d.outputActive then return "OBS is already recording" end end),
        req("GetStreamStatus", nil, function(d) if d.outputActive then return "OBS is streaming" end end),
        -- A value left from a restore that failed is still the user's, so it is kept.
        req("GetVideoSettings", nil, function(d) saved.video = saved.video or d end),
        req("GetSceneCollectionList", nil, function(d)
            saved.collection, collections = saved.collection or d.currentSceneCollectionName, d.sceneCollections
        end),
        function(nextStep, fail)
            req(contains(collections, opts.name) and "SetCurrentSceneCollection" or "CreateSceneCollection",
                {sceneCollectionName = opts.name})(nextStep, fail)
        end,
        waitFor("GetSceneCollectionList", function(d) return d.currentSceneCollectionName == opts.name end, "our scene collection"),
        req("GetProfileList", nil, function(d) saved.profile, profiles = saved.profile or d.currentProfileName, d.profiles end),
        function(nextStep, fail)
            req(contains(profiles, opts.name) and "SetCurrentProfile" or "CreateProfile", {profileName = opts.name})(nextStep, fail)
        end,
        waitFor("GetProfileList", isOurProfile, "our profile"),
        -- Stored in our profile so OBS loads them on every switch to it.
        profileParam("Video", "BaseCX", tostring(opts.width)), profileParam("Video", "BaseCY", tostring(opts.height)),
        profileParam("Video", "OutputCX", tostring(opts.width)), profileParam("Video", "OutputCY", tostring(opts.height)),
        profileParam("Video", "FPSType", "0"), profileParam("Video", "FPSCommon", tostring(opts.fps)),
        profileParam("SimpleOutput", "RecFormat2", "mp4"),
        waitFor("GetProfileList", isOurProfile, "our profile (before video settings)"),
        req("SetVideoSettings", target),
        waitFor("GetVideoSettings", function(d) video = d; return sameVideo(d, target) end,
            string.format("%dx%d %d fps", opts.width, opts.height, opts.fps)),
        function(nextStep, fail)
            if not opts.directory or opts.directory == "" then return nextStep() end
            req("SetRecordDirectory", {recordDirectory = opts.directory})(nextStep, fail)
        end,
        req("GetCurrentProgramScene", nil, function(d) scene = d.currentProgramSceneName or d.sceneName end),
        -- 601 = resource already exists: the capture was made on an earlier run.
        req("CreateInput", function()
            return {sceneName = scene, inputName = INPUT, inputKind = "window_capture", sceneItemEnabled = true, inputSettings = CAPTURE}
        end, nil, {[601] = true}),
        -- Settings again, for a capture an earlier run made with other settings.
        req("SetInputSettings", {inputName = INPUT, inputSettings = CAPTURE, overlay = true}),
        req("GetSceneItemId", function() return {sceneName = scene, sourceName = INPUT} end,
            function(d) itemId = d.sceneItemId end),
        -- The window fills the frame, whatever position an earlier canvas left stored.
        req("SetSceneItemTransform", function()
            return {sceneName = scene, sceneItemId = itemId, sceneItemTransform = {
                positionX = 0, positionY = 0, alignment = 5, rotation = 0,
                boundsType = "OBS_BOUNDS_SCALE_INNER", boundsAlignment = 0,
                boundsWidth = opts.width, boundsHeight = opts.height,
                cropLeft = 0, cropRight = 0, cropTop = 0, cropBottom = 0,
            }}
        end),
    }, function(ok, err)
        if not ok then scene = nil end
        finish(ok, err, video)
    end)
end

-- Folder OBS records into. finish(ok, err, directory).
function OBS.getRecordDirectory(finish)
    OBS.request("GetRecordDirectory", nil, function(ok, data, status)
        finish(ok, not ok and tostring(status.comment) or nil, data.recordDirectory)
    end)
end

-- Starts recording, after prepare. opts.filename: file name without extension (OBS adds its own).
-- The name goes into our profile's FilenameFormatting, which OBS reads at the start of each recording.
-- finish(ok, err).
function OBS.startRecording(opts, finish)
    if not scene then return finish(false, "OBS is not prepared") end
    chain({
        req("GetRecordStatus", nil, function(d)
            if d.outputActive then return "OBS is already recording" end
        end),
        function(nextStep, fail)
            if not opts.filename or opts.filename == "" then return nextStep() end
            req("SetProfileParameter", {
                parameterCategory = "Output",
                parameterName = "FilenameFormatting",
                parameterValue = escapeFormatting(opts.filename),
            })(nextStep, fail)
        end,
        req("StartRecord", nil),
        waitFor("GetRecordStatus", function(d) return d.outputActive end, "the recording to start", 10),
    }, finish)
end

-- Puts the user's profile back and waits until OBS reports their own canvas again; only then their
-- scene collection, so its items are placed on their canvas. Waits for any recording to stop first.
-- finish(ok, err).
function OBS.restore(finish)
    scene = nil
    local steps = {}
    if saved.profile then
        local profile, video = saved.profile, saved.video
        steps[#steps + 1] = waitFor("GetRecordStatus", function(d) return not d.outputActive end, "no active recording", 20)
        steps[#steps + 1] = req("SetCurrentProfile", {profileName = profile})
        steps[#steps + 1] = waitFor("GetProfileList", function(d) return d.currentProfileName == profile end, "the user's profile")
        if video then
            steps[#steps + 1] = waitFor("GetVideoSettings", function(d) return sameVideo(d, video) end,
                string.format("the user's canvas %dx%d", video.baseWidth or 0, video.baseHeight or 0))
        end
    end
    if saved.collection then
        local collection = saved.collection
        steps[#steps + 1] = req("SetCurrentSceneCollection", {sceneCollectionName = collection})
        steps[#steps + 1] = waitFor("GetSceneCollectionList", function(d) return d.currentSceneCollectionName == collection end,
            "the user's scene collection")
    end
    chain(steps, function(ok, err)
        if ok then saved = {} end
        finish(ok, err)
    end)
end

-- Stops the recording and waits until OBS has finished writing it. finish(ok, err, outputPath).
function OBS.stopRecording(finish)
    local outputPath
    chain({
        req("StopRecord", nil, function(d) outputPath = d.outputPath end),
        waitFor("GetRecordStatus", function(d) return not d.outputActive end, "the recording to stop", 20),
    }, function(ok, err) finish(ok, err, outputPath) end)
end

return OBS
