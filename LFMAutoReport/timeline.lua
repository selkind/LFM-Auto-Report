-- Timeline: events from the saved replay file for the current perspective (focused car).
--
-- Events within GROUP_SEC of the first one are shown as one incident row that expands to
-- show its events. If an incident has contact or a loss of control and involves three or
-- more cars (following contact between other cars in the same window), it's flagged as a
-- possible multi-car incident.
--
-- Clicking a row jumps the replay to just before it and sets up the perspective view with
-- everyone involved.
local scan = require("replayscan")
local state = require("state")
local utils = require("utils")

local TIMELINE = {}

local ROW_H = 22
local LINE2_H = 16 -- extra height for a second line (another driver's name)
local ARROW_W = 16 -- expand/collapse arrow on incident rows (space kept on every top-level row)
local INDENT = 14  -- events inside an expanded incident
local TIME_W = 40
local LAP_W = 30
local PRE_ROLL_SEC = 3
local POST_ROLL_SEC = 2
local MIN_CLIP_SEC = 5 -- shortest time range a perspective gets when set from an event
local GROUP_SEC = 10

local COLOR_ROW = rgbm(1, 1, 1, 0.04)
local COLOR_CHILD_ROW = rgbm(1, 1, 1, 0.02)
local COLOR_NOW = rgbm(1, 0.8, 0, 1)
local COLOR_DIM = rgbm(1, 1, 1, 0.6)
local COLOR_MASS = rgbm(1, 0.2, 0.2, 1)
local KIND_COLORS = {
    contact_car = rgbm(1, 0.35, 0.35, 1),
    contact_track = rgbm(1, 0.6, 0.2, 1),
    off_track = rgbm(1, 0.9, 0.3, 1),
    loss_of_control = rgbm(0.8, 0.5, 1, 1),
    spin = rgbm(0.8, 0.5, 1, 1),
    gained_position = rgbm(0.4, 0.9, 0.4, 1),
    lost_position = rgbm(1, 0.5, 0.5, 1),
}
-- Filter checkboxes, in display order.
local EVENT_TYPES = {
    {kind = "contact_car", label = "Car contact"},
    {kind = "contact_track", label = "Barrier"},
    {kind = "off_track", label = "Off track"},
    {kind = "loss_of_control", label = "Loss of control"},
    {kind = "spin", label = "Spin"},
    {kind = "gained_position", label = "Gained position"},
    {kind = "lost_position", label = "Lost position"},
}
-- Lower is more serious; an incident row is titled after its most serious event.
local SEVERITY = {
    contact_car = 1, spin = 2, loss_of_control = 3, contact_track = 4,
    off_track = 5, lost_position = 6, gained_position = 7,
}

local attemptedKey -- replay we already tried to scan automatically
local eventChosen = false -- a row was clicked since the last TIMELINE.takeEventChosen()
local expanded = {} -- incident key -> true
local cache = {} -- groups for the current events list and focused car

local function namesText(list)
    local text = ac.getDriverName(list[1])
    if #list > 1 then text = text .. " +" .. (#list - 1) end
    return text
end

-- Returns the event's text, and for events with another driver, that driver's name as a
-- second line.
local function label(e, focused)
    if e.kind == "contact_car" then
        local other = e.car == focused and e.other or e.car
        return (e.damage >= 1 and "Contact (damage) with" or "Contact with"), ac.getDriverName(other)
    elseif e.kind == "contact_track" then
        return e.damage > 0 and "Hit the barrier (damage)" or "Possible barrier hit"
    elseif e.kind == "off_track" then
        return string.format("Off track (%.1fs)", e.seconds)
    elseif e.kind == "loss_of_control" then
        return "Loss of control"
    elseif e.kind == "spin" then
        return "Spin"
    elseif e.kind == "gained_position" then
        return string.format("Gained P%s, passed", tostring(e.to or "?")), namesText(e.others)
    elseif e.kind == "lost_position" then
        return string.format("Lost P%s, passed by", tostring(e.from or "?")), namesText(e.others)
    end
    return e.kind
end

-- Everyone involved in the event other than the focused car (who is Driver 1).
local function otherParties(e, focused)
    local list = {}
    local function add(index)
        if index and index ~= focused then
            for _, v in ipairs(list) do if v == index then return end end
            list[#list + 1] = index
        end
    end
    add(e.car)
    add(e.other)
    for _, index in ipairs(e.others or {}) do add(index) end
    for _, index in ipairs(e.involved or {}) do add(index) end
    return list
end

local function involves(e, focused)
    return e.car == focused or (e.kind == "contact_car" and e.other == focused)
end

------------------------------------------------------------------------------
-- Grouping
------------------------------------------------------------------------------

-- Everyone in the incident: the parties of its events, then anyone in contact with one of
-- them during the incident (cars hitting cars hitting cars). Returns the other parties
-- (not the focused car) and, for every car including the focused one, the frames of the
-- first and last event it was part of: ranges[car] = {first, last}.
local function incidentParties(group, focused)
    local list, ranges = {}, {}
    local function extend(index, e)
        if not index then return false end
        local r = ranges[index]
        if r then
            r[1], r[2] = math.min(r[1], e.frame), math.max(r[2], e.last)
            return false
        end
        ranges[index] = {e.frame, e.last}
        if index ~= focused then list[#list + 1] = index end
        return true
    end
    for _, e in ipairs(group.events) do
        extend(focused, e)
        for _, index in ipairs(otherParties(e, focused)) do extend(index, e) end
    end
    local counted = {}
    local changed = true
    while changed do
        changed = false
        for i, e in ipairs(scan.events) do
            if e.frame > group.last then break end -- events are sorted by frame
            if not counted[i] and e.frame >= group.first and e.kind == "contact_car"
                and (ranges[e.car] or ranges[e.other]) then
                counted[i] = true
                if extend(e.car, e) then changed = true end
                if extend(e.other, e) then changed = true end
            end
        end
    end
    return list, ranges
end

-- Position changes stay their own rows: drivers who only overtook (no contact, loss of
-- control or off-track) aren't part of an incident or its perspectives.
local function isPositionChange(e)
    return e.kind == "gained_position" or e.kind == "lost_position"
end

local function buildGroups(focused, frameMs)
    local groups, current = {}, nil
    local window = GROUP_SEC * 1000 / frameMs
    for i, e in ipairs(scan.events) do
        if involves(e, focused) and state.isEventKindShown(e.kind) then
            if isPositionChange(e) then
                groups[#groups + 1] = {events = {e}, first = e.frame, last = e.last, key = focused .. ":" .. i}
            elseif current and e.frame - current.first <= window then
                current.events[#current.events + 1] = e
                current.last = math.max(current.last, e.last)
            else
                current = {events = {e}, first = e.frame, last = e.last, key = focused .. ":" .. i}
                groups[#groups + 1] = current
            end
        end
    end
    for _, g in ipairs(groups) do
        g.parties, g.ranges = incidentParties(g, focused)
        if #g.events > 1 then
            local worst, crash = g.events[1], false
            for _, e in ipairs(g.events) do
                if SEVERITY[e.kind] < SEVERITY[worst.kind] then worst = e end
                if e.kind == "contact_car" or e.kind == "spin" or e.kind == "loss_of_control" then crash = true end
            end
            g.worst = worst
            g.isMass = crash and #g.parties >= 2 -- three or more cars, counting the focused one
        end
    end
    return groups
end

local function getGroups(sim)
    local filterVersion = state.settings.timelineFilterVersion
    if cache.events ~= scan.events or cache.focused ~= sim.focusedCar or cache.filterVersion ~= filterVersion then
        cache.events, cache.focused, cache.filterVersion = scan.events, sim.focusedCar, filterVersion
        cache.groups = buildGroups(sim.focusedCar, sim.replayFrameMs)
    end
    return cache.groups
end

local function groupText(g, focused)
    if g.isMass then
        return string.format("Multi-car incident (%d cars)", #g.parties + 1), namesText(g.parties)
    end
    local line1, line2 = label(g.worst, focused)
    return string.format("%s  +%d more", line1, #g.events - 1), line2
end

------------------------------------------------------------------------------
-- Drawing
------------------------------------------------------------------------------

-- One checkbox per event type, wrapping onto as many lines as the column needs. Labels
-- use their event's color.
local function filterView(width)
    local spacing = 8
    local lineStart = ui.getCursorX()
    local used = 0
    ui.pushStyleVar(ui.StyleVar.FrameBorderSize, 1)
    ui.pushStyleColor(ui.StyleColor.Border, rgbm(1, 1, 1, 0.2))
    for i, t in ipairs(EVENT_TYPES) do
        local itemW = ui.frameHeight() + ui.measureText(t.label).x + 8
        if i > 1 then
            if used + spacing + itemW <= width then
                ui.sameLine(lineStart + used + spacing)
                used = used + spacing + itemW
            else
                used = itemW
            end
        else
            used = itemW
        end
        local shown = state.isEventKindShown(t.kind)
        ui.pushStyleColor(ui.StyleColor.Text, shown and (KIND_COLORS[t.kind] or rgbm.colors.white) or COLOR_DIM)
        if ui.checkbox(t.label .. "##filter" .. t.kind, shown) then
            state.setEventKindShown(t.kind, not shown)
        end
        ui.popStyleColor()
    end
    ui.popStyleColor()
    ui.popStyleVar()
end

local function chooseFile()
    local key = scan.replayKey(ac.getSim())
    os.openFileDialog({
        title = "Select the replay that is open in AC",
        defaultFolder = ac.getFolder(ac.FolderID.Replays),
        fileTypes = {{name = "AC replay", mask = "*.acreplay"}},
        addAllFilesFileType = false,
    }, function(err, path)
        if err or not path or path == "" then return end
        local sim = ac.getSim()
        if sim.isReplayActive and scan.replayKey(sim) == key then
            scan.start(path)
        end
    end)
end

-- Sets up the perspective view with each car recording around its own part of the
-- incident: from PRE_ROLL_SEC before its first event to POST_ROLL_SEC after its last,
-- at least MIN_CLIP_SEC long. The replay jumps to Driver 1's start, which is locked.
local function setUpIncident(sim, parties, ranges)
    local frameMs = sim.replayFrameMs
    local function clip(range)
        local startSec = math.max(0, range[1] * frameMs / 1000 - PRE_ROLL_SEC)
        local endSec = math.max(range[2] * frameMs / 1000 + POST_ROLL_SEC, startSec + MIN_CLIP_SEC)
        return startSec, endSec
    end
    local d1Start, d1End = clip(ranges[sim.focusedCar])
    local others = {}
    for _, index in ipairs(parties) do
        local startSec, endSec = clip(ranges[index])
        others[#others + 1] = {carIndex = index, startSec = startSec, endSec = endSec}
    end
    ac.setReplayPosition(utils.secToFrame(d1Start), 0)
    state.requestReplayPause()
    state.setIncidentPerspectives(d1Start, d1End, others)
    eventChosen = true
end

-- One row. arrow: nil (no arrow), true (expanded) or false (collapsed).
-- Returns rowClicked, arrowClicked.
local function drawRow(id, sim, x, width, row)
    local rowH = row.line2 and ROW_H + LINE2_H or ROW_H
    local origin = ui.getCursor()
    local start = origin + vec2(x, 0)
    local rowEnd = origin + vec2(width, rowH)
    local now = sim.replayCurrentFrame
    local playing = now >= row.first and now <= row.last + 1000 / sim.replayFrameMs

    ui.pushID(id)
    local arrowClicked = false
    if row.arrow ~= nil then
        ui.setCursor(start)
        arrowClicked = ui.invisibleButton("##arrow", vec2(ARROW_W, rowH))
        if ui.itemHovered() then
            ui.setMouseCursor(ui.MouseCursor.Hand)
            ui.setTooltip(row.arrow and "Hide this incident's events" or "Show this incident's events")
        end
    end
    ui.setCursor(start + vec2(ARROW_W, 0))
    local clicked = ui.invisibleButton("##row", vec2(width - x - ARROW_W, rowH))
    local hovered = ui.itemHovered()
    ui.popID()
    if hovered then
        ui.setMouseCursor(ui.MouseCursor.Hand)
        ui.setTooltip(row.tooltip)
    end

    ui.drawRectFilled(start, rowEnd, hovered and rgbm(1, 1, 1, 0.1) or row.background, 3)
    if playing then ui.drawRect(start, rowEnd, COLOR_NOW, 3, nil, 2) end

    if row.arrow ~= nil then
        ui.setCursor(start + vec2(2, (ROW_H - 12) / 2))
        ui.icon(row.arrow and ui.Icons.ArrowDown or ui.Icons.ArrowRight, vec2(12, 12), COLOR_DIM)
    end

    -- Time and lap stay on the first line; a driver's name gets its own line underneath.
    local col = x + ARROW_W + 4
    ui.setCursor(origin + vec2(col, 0))
    ui.pushStyleColor(ui.StyleColor.Text, COLOR_DIM)
    ui.textAligned(utils.formatTime(row.first * sim.replayFrameMs / 1000), vec2(0, 0.5), vec2(TIME_W, ROW_H))
    ui.setCursor(origin + vec2(col + TIME_W, 0))
    ui.textAligned("L" .. row.lap, vec2(0, 0.5), vec2(LAP_W, ROW_H))
    ui.popStyleColor()

    local textX = col + TIME_W + LAP_W
    local textW = width - textX - 4
    ui.setCursor(origin + vec2(textX, 0))
    ui.pushStyleColor(ui.StyleColor.Text, row.color)
    ui.textAligned(row.line1, vec2(0, 0.5), vec2(textW, ROW_H), true)
    ui.popStyleColor()
    if row.line2 then
        ui.setCursor(origin + vec2(textX, ROW_H - 4))
        ui.textAligned(row.line2, vec2(0, 0.5), vec2(textW, LINE2_H), true)
    end

    ui.setCursor(origin)
    ui.dummy(vec2(width, rowH))
    return clicked, arrowClicked
end

local function eventRowData(e, focused, background)
    local line1, line2 = label(e, focused)
    return {
        first = e.frame, last = e.last, lap = e.lap, line1 = line1, line2 = line2,
        color = KIND_COLORS[e.kind] or rgbm.colors.white, background = background,
        tooltip = "Click to jump here and set up perspectives for everyone involved",
    }
end

local function eventRow(id, e, sim, x, width)
    local row = eventRowData(e, sim.focusedCar, x > 0 and COLOR_CHILD_ROW or COLOR_ROW)
    if drawRow(id, sim, x, width, row) then
        -- Everyone in a single event shares its time range.
        local parties = otherParties(e, sim.focusedCar)
        local ranges = {[sim.focusedCar] = {e.frame, e.last}}
        for _, index in ipairs(parties) do ranges[index] = {e.frame, e.last} end
        setUpIncident(sim, parties, ranges)
    end
end

local function groupRow(g, sim, width)
    local line1, line2 = groupText(g, sim.focusedCar)
    local isOpen = expanded[g.key] == true
    local row = {
        first = g.first, last = g.last, lap = g.events[1].lap, line1 = line1, line2 = line2,
        color = g.isMass and COLOR_MASS or (KIND_COLORS[g.worst.kind] or rgbm.colors.white),
        background = COLOR_ROW, arrow = isOpen,
        tooltip = "Click to jump here and set up perspectives for everyone involved,\n"
            .. "each around their own part of the incident",
    }
    local clicked, arrowClicked = drawRow("group" .. g.key, sim, 0, width, row)
    if arrowClicked then expanded[g.key] = not isOpen or nil end
    if clicked then setUpIncident(sim, g.parties, g.ranges) end
    if isOpen then
        for i, e in ipairs(g.events) do
            eventRow("group" .. g.key .. "e" .. i, e, sim, INDENT, width)
        end
    end
end

------------------------------------------------------------------------------
-- Public
------------------------------------------------------------------------------

-- Row width needed to show every row's full text, expanded or not (0 when nothing is listed).
function TIMELINE.requiredWidth(sim)
    if scan.status ~= "done" or not sim.isReplayActive then return 0 end
    local base = ARROW_W + 4 + TIME_W + LAP_W + 4
    local function textWidth(line1, line2)
        return math.max(ui.measureText(line1).x, line2 and ui.measureText(line2).x or 0)
    end
    local needed = 0
    for _, g in ipairs(getGroups(sim)) do
        if #g.events > 1 then
            needed = math.max(needed, base + textWidth(groupText(g, sim.focusedCar)))
            for _, e in ipairs(g.events) do
                needed = math.max(needed, INDENT + base + textWidth(label(e, sim.focusedCar)))
            end
        else
            needed = math.max(needed, base + textWidth(label(g.events[1], sim.focusedCar)))
        end
    end
    return needed
end

-- True once after an event or incident row was clicked (the view collapses the sidebar).
function TIMELINE.takeEventChosen()
    local chosen = eventChosen
    eventChosen = false
    return chosen
end

function TIMELINE.update()
    scan.update()
end

function TIMELINE.render(sim)
    if not sim.isReplayActive then
        ui.textWrapped("Open a saved replay to see its events.")
        return
    end

    local key = scan.replayKey(sim)
    if scan.key and scan.key ~= key then scan.reset() end
    if scan.status == "idle" and attemptedKey ~= key then
        attemptedKey = key
        local path = scan.findReplayPath(sim)
        if path then scan.start(path) end
    end

    local width = ui.availableSpaceX()
    -- Collapsed by default; whether it's open is saved in settings.ini. The title counts
    -- hidden types so active filters show while closed; "###filters" keeps the node's ID
    -- (and open state) the same as the title changes.
    local hiddenCount = 0
    for _, t in ipairs(EVENT_TYPES) do
        if not state.isEventKindShown(t.kind) then hiddenCount = hiddenCount + 1 end
    end
    local title = hiddenCount > 0 and string.format("Filters (%d hidden)###filters", hiddenCount) or "Filters###filters"
    -- DefaultOpen only applies the first time the node is drawn, which restores the saved
    -- state; after that the node keeps its own state and changes are saved.
    local flags = state.settings.timelineFiltersOpen
        and bit.bor(ui.TreeNodeFlags.Framed, ui.TreeNodeFlags.DefaultOpen) or ui.TreeNodeFlags.Framed
    local open = ui.beginTreeNode(title, flags)
    state.setTimelineFiltersOpen(open)
    if open then
        filterView(ui.availableSpaceX())
        ui.endTreeNode()
    end
    ui.dummy(vec2(0, 4))
    if scan.status == "idle" then
        ui.textWrapped("Couldn't find this replay's file. Choose it to scan for events.")
        if ui.button("Choose replay file", vec2(width, 0)) then chooseFile() end
    elseif scan.status == "scanning" then
        ui.textWrapped(scan.message)
        ui.progressBar(scan.progress, vec2(width, 14))
    elseif scan.status == "error" then
        ui.textColored(scan.message, rgbm(1, 0.4, 0.4, 1))
        if ui.button("Choose replay file", vec2(width, 0)) then chooseFile() end
    else
        local groups = getGroups(sim)
        for _, g in ipairs(groups) do
            if #g.events > 1 then
                groupRow(g, sim, width)
            else
                eventRow("event" .. g.key, g.events[1], sim, 0, width)
            end
        end
        if #groups == 0 then
            local anyHidden = next(state.settings.timelineHidden) ~= nil
            ui.textWrapped((anyHidden and "No events of the checked types for " or "No events found for ")
                .. ac.getDriverName(sim.focusedCar) .. ".")
        end
        ui.dummy(vec2(0, 6))
        if ui.button("Scan again", vec2(width, 0)) then scan.start(scan.path) end
    end
end

return TIMELINE
