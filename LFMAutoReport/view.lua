local state = require("state")
local utils = require("utils")
local leaderboard = require("leaderboard")
local timeline = require("timeline")
local driverInputs = require("driverinputs")

local VIEW = {}

local REPORT_WIDTH = 270   -- report column (Driver 1, perspectives, Start button)
local SIDE_MIN_WIDTH = 200 -- Timeline and Relative columns never get narrower than this
local COLUMN_GAP = 8       -- default horizontal item spacing between the two columns
local ARROW_GAP = 38       -- wider gap between Relative and the report column, holding the arrow
local ARROW_SIZE_HINT = 24 -- arrow icon's width and height
local ARROW_PAD_RIGHT = 8  -- space between the arrow and the perspective cards
local COLOR_ARROW = rgbm(1, 1, 1, 0.8)
-- Screen y of the top of the perspective list, set while the report column draws, so the arrow
-- from Relative can point at it.
local perspectiveTopY = nil
local TEXT_SLACK = 8       -- a few pixels so text measured to the pixel isn't cut off with "..."
-- Space each side column's padding, border and scrollbar take. Starts as an estimate and is
-- measured from the real layout every frame, per column, since only one may be scrolling.
local sideOverhead = {timelineColumn = 32, relativeColumn = 32}
local MIN_HEIGHT, MAX_HEIGHT = 340, 10000

-- Keeps the window between the narrowest usable layout and the width its content needs.
local windowLimits = {}
local function setWindowWidthLimits(minWidth, maxWidth)
    minWidth, maxWidth = math.floor(minWidth), math.floor(math.max(minWidth, maxWidth))
    if windowLimits[1] == minWidth and windowLimits[2] == maxWidth then return end
    windowLimits[1], windowLimits[2] = minWidth, maxWidth
    ac.setWindowSizeConstraints("main", vec2(minWidth, MIN_HEIGHT), vec2(maxWidth, MAX_HEIGHT))
end

local function findAppWindow()
    for _, w in ipairs(ac.getAppWindows()) do
        if w.title == "LFM Auto Report" or w.name:find("LFMAutoReport", 1, true) then
            local accessor = ac.accessAppWindow(w.name)
            if accessor and accessor:valid() then return accessor end
        end
    end
    return nil
end

-- Timeline sidebar. Its arrow button collapses it into a thin strip left of the Relative column.
-- The window keeps its right edge, so the sidebar folds to the right.
local STRIP_W = 22
local sidebar = {open = true, width = 0} -- width: as drawn last frame

-- delta: how much wider the window gets when opening (narrower when closing).
local function setSidebarOpen(open, delta)
    if sidebar.open == open then return end
    sidebar.open = open
    local accessor = findAppWindow()
    if not accessor or delta <= 0 then return end
    local position, size = accessor:position(), accessor:size()
    -- Loose limits so the new size isn't clamped; configView sets the real ones next frame.
    ac.setWindowSizeConstraints("main", vec2(0, MIN_HEIGHT), vec2(100000, MAX_HEIGHT))
    windowLimits = {}
    local dx = open and -delta or delta
    local x = math.max(0, position.x + dx)
    accessor:resize(vec2(size.x + (position.x - x), size.y))
    accessor:move(vec2(x, position.y))
end

-- Collapse button, right-aligned on the Timeline title row.
local function sidebarHeader()
    local size = vec2(22, 22)
    ui.sameLine(ui.getCursorX() + ui.availableSpaceX() - size.x)
    if ui.iconButton(ui.Icons.ArrowRight, size) then
        setSidebarOpen(false, sidebar.width - STRIP_W)
    end
    if ui.itemHovered() then ui.setTooltip("Collapse timeline") end
end

-- Collapsed sidebar: a full-height strip that opens it again.
local function sidebarStrip(height, openDelta)
    local start = ui.getCursor()
    if ui.button("##expandTimeline", vec2(STRIP_W, height)) then
        setSidebarOpen(true, openDelta)
    end
    if ui.itemHovered() then ui.setTooltip("Show timeline") end
    local iconTop = math.floor(height / 2 - 6)
    ui.drawIcon(ui.Icons.ArrowLeft, start + vec2(5, iconTop), start + vec2(17, iconTop + 12), rgbm(1, 1, 1, 0.8))
    ui.sameLine()
end
local RUN_WIDTH = 260
local RUN_ROW_H = 22
local RUN_RELATIVE_SPAN = 4 -- cars shown ahead of and behind the viewed car while replaying
local COLOR_CURRENT = rgbm(1, 0.8, 0, 1)

-- One row per selected driver; the driver being recorded gets a gold border and its camera.
local function runDriverRow(index, d, pass)
    local start = ui.getCursor()
    local rowEnd = start + vec2(RUN_WIDTH, RUN_ROW_H)
    local isCurrent = pass and pass.driverIndex == index

    -- The window background is transparent while recording, so rows get their own backdrop.
    ui.drawRectFilled(start, rowEnd, rgbm(0, 0, 0, 0.5), 3)
    if isCurrent then
        ui.drawRect(start, rowEnd, COLOR_CURRENT, 3, nil, 2)
    end

    local right = string.format("%s-%s", utils.formatTime(d.startSec), utils.formatTime(d.endSec))
    if isCurrent then
        local camera = pass.camera.mode == ac.CameraMode.Cockpit and "Cockpit" or "Chase"
        right = camera .. "  " .. right
    end

    ui.setCursor(start + vec2(6, 0))
    if isCurrent then ui.setNextTextBold() end
    ui.textAligned(index .. ". " .. ac.getDriverName(d.carIndex), vec2(0, 0.5), vec2(RUN_WIDTH - 130, RUN_ROW_H), true)
    ui.setCursor(start + vec2(RUN_WIDTH - 124, 0))
    ui.pushStyleColor(ui.StyleColor.Text, isCurrent and COLOR_CURRENT or rgbm(1, 1, 1, 0.6))
    ui.textAligned(right, vec2(1, 0.5), vec2(118, RUN_ROW_H))
    ui.popStyleColor()

    ui.setCursor(start)
    ui.dummy(vec2(RUN_WIDTH, RUN_ROW_H))
end

-- The three playback overlays, each in its own window (see manifest.ini) so they can be placed
-- independently. They're only open while a capture or preview runs.
local PLAYBACK_WINDOWS = {"playbackList", "playbackRelative", "playbackInputs"}
local findWindow -- defined below with the window placement code
-- Inputs window sizing. count: tiles the window was last sized for (nil when closed);
-- expected: window size it should have; renderScale/renderColumns: what's drawn while the user
-- drags its edge (renderScale also when the saved scale didn't fit on screen); resizing: dragging.
local inputsLayout = {}
-- Inputs window's free size range (MIN_SIZE in manifest.ini), restored after it's been pinned.
local INPUTS_MIN_SIZE, INPUTS_MAX_SIZE = vec2(120, 80), vec2(100000, 100000)

function VIEW.renderPlaybackList()
    if not state.running.isExecuting then return end
    local pass = state.currentPassInfo()
    local preview = state.running.previewDriver
    ui.setNextTextBold()
    ui.textColored(preview and ("Previewing Driver " .. preview) or "Replaying Perspectives", COLOR_CURRENT)

    for i, d in ipairs(state.init.selectedDrivers) do
        if not preview or preview == i then runDriverRow(i, d, pass) end
    end

    ui.dummy(vec2(0, 4))
    ui.pushStyleColor(ui.StyleColor.Button, rgbm(155, 0, 0, .5))
    ui.setNextTextBold()
    if ui.button("Cancel", vec2(RUN_WIDTH, 30)) then
        state.emergencyAbort("Cancelled")
    end
    ui.popStyleColor(1)
end

function VIEW.renderPlaybackRelative()
    if not state.running.isExecuting then return end
    ui.setNextTextBold()
    ui.textColored("Relative", COLOR_CURRENT)
    leaderboard.renderCompact(ac.getSim(), RUN_WIDTH, RUN_RELATIVE_SPAN)
end

function VIEW.renderPlaybackInputs()
    if not state.running.isExecuting then return end
    local preview = state.running.previewDriver
    ui.setNextTextBold()
    ui.textColored("Inputs", COLOR_CURRENT)
    local cars = {}
    for i, d in ipairs(state.init.selectedDrivers) do
        if not preview or preview == i then table.insert(cars, d.carIndex) end
    end
    cars = driverInputs.uniqueCars(cars)
    local n = #cars
    if n == 0 then return end

    -- The tile scale is what's kept, not the window size: when the user resizes the window the
    -- scale (and, with several tiles, the column count) is taken from it and saved; when the
    -- number of tiles changes the window is resized to hold them all at that scale.
    local settings = state.settings
    local windowSize, space = ui.windowSize(), ui.availableSpace()
    local overhead = windowSize - space -- padding, title bar and the "Inputs" heading
    local columns, scale = settings.inputsColumns, settings.inputsScale
    local sizeChanged = inputsLayout.expected
        and (math.abs(windowSize.x - inputsLayout.expected.x) > 1 or math.abs(windowSize.y - inputsLayout.expected.y) > 1)

    if inputsLayout.count ~= n then
        -- Just opened, or another tile count: size the window to the grid at the saved scale,
        -- shrinking it only if it wouldn't fit on screen.
        inputsLayout.count = n
        local screen = ac.getUI().windowSize - overhead - vec2(40, 40)
        local grid = driverInputs.gridSize(n, columns, scale)
        local fitScale = scale * math.min(1, screen.x / grid.x, screen.y / grid.y)
        local target = driverInputs.gridSize(n, columns, math.max(driverInputs.MIN_SCALE, fitScale)) + overhead
        target = vec2(math.ceil(target.x), math.ceil(target.y))
        inputsLayout.expected = target
        inputsLayout.renderScale = math.max(driverInputs.MIN_SCALE, fitScale)
        -- Resizing through the window accessor doesn't stick (the window keeps its old size), so
        -- the size constraints pin the window to the target until it has taken it.
        ac.setWindowSizeConstraints("playbackInputs", target, target)
        inputsLayout.pinFrames = 0
    elseif inputsLayout.pinFrames then
        -- Released once the window is at the target, or after a while if it never gets there.
        inputsLayout.pinFrames = inputsLayout.pinFrames + 1
        if not sizeChanged or inputsLayout.pinFrames > 30 then
            inputsLayout.pinFrames = nil
            inputsLayout.expected = windowSize
            ac.setWindowSizeConstraints("playbackInputs", INPUTS_MIN_SIZE, INPUTS_MAX_SIZE)
        end
    elseif sizeChanged and ui.mouseDown() then
        -- The user is dragging the window's edge: fit the tiles to the new size.
        inputsLayout.resizing = true
        inputsLayout.expected = windowSize
        local fitColumns, fitScale = driverInputs.fit(n, space.x, space.y)
        inputsLayout.renderScale = fitScale
        inputsLayout.renderColumns = fitColumns
    end
    if inputsLayout.resizing and not ui.mouseDown() then
        inputsLayout.resizing = false
        state.setInputsLayout(inputsLayout.renderScale, n > 1 and inputsLayout.renderColumns or nil)
    end

    if inputsLayout.resizing then
        columns = inputsLayout.renderColumns
    end
    scale = inputsLayout.renderScale or scale
    driverInputs.render(ac.getSim(), cars, columns, scale, space.x, space.y)
end

local function instructionsView()
    ui.pushFont(ui.Font.Title)
    local treeFlags = {ui.TreeNodeFlags.Framed}
    local isOpen = ui.beginTreeNode("Instructions", bit.bor(table.unpack(treeFlags)))
    ui.popFont()
    if isOpen then
        ui.textWrapped("1. Select your car using the in-game replay controls")
        ui.textWrapped("2. Navigate to the start of the incident, then lock Driver 1's start time")
        ui.textWrapped("3. Add or remove drivers with the +/- buttons in the Relative column")
        ui.textWrapped("4. Adjust each driver's start and end times")
        ui.textWrapped("5. Begin recording your screen using your screen capture software")
        ui.textWrapped('6. Click the "Start Replay Capture" button to trigger the replay')
        ui.textWrapped('7. Wait for all perspectives to play')
        ui.textWrapped('8. Stop recording your screen')
        ui.textWrapped('9. Upload your video to a video platform (Youtube, Streamable, LFM if you have LFM+, or other)')
        ui.dummy(vec2(0, 10))
        ui.textWrapped("Make sure you review the official reporting guidelines here: ")
        ui.textHyperlink("https://drive.google.com/file/d/18DJYjeTdA-m0nyrs-yTVDbp9QD4xNTue/view")
        ui.dummy(vec2(0, 10))
        ui.textWrapped("Screen Recording Options: ")
        ui.indent()
        ui.textWrapped("- OBS:")
        ui.sameLine()
        ui.textHyperlink("https://obsproject.com/")
        ui.textWrapped("- Built-in Windows Options:")
        ui.sameLine()
        ui.textHyperlink("https://www.microsoft.com/en-us/windows/learning-center/how-to-record-screen-windows-11")
        ui.textWrapped("- ShadowPlay:")
        ui.sameLine()
        ui.textHyperlink("https://www.nvidia.com/en-us/software/nvidia-app/")
        ui.unindent()
        ui.endTreeNode()
    end
end

-- One row: [-] [timestamp] [+] Label. onStep(delta) is called with -STEP_SEC or +STEP_SEC.
local function timeWidget(id, label, sec, onStep)
    ui.pushID(id)
    if ui.iconButton(ui.Icons.Minus) then
        onStep(-state.STEP_SEC)
    end
    ui.sameLine()
    ui.pushItemWidth(60)
    ui.inputText("##time", utils.formatTime(sec), ui.InputTextFlags.ReadOnly)
    ui.popItemWidth()
    ui.sameLine()
    if ui.iconButton(ui.Icons.Plus) then
        onStep(state.STEP_SEC)
    end
    ui.sameLine()
    ui.setNextTextBold()
    ui.text(label)
    ui.popID()
end

local function timeRangeView(index)
    local d = state.init.selectedDrivers[index]
    if index == 2 and state.isDriver2Linked() then
        ui.textColored("Same start and end as Driver 1", rgbm(1, 1, 1, 0.6))
        return
    end
    ui.pushID("range" .. tostring(index))

    timeWidget("start", "Start", d.startSec, function(delta) state.adjustStart(index, delta) end)
    if index == 1 then
        local locked = state.init.driver1StartLocked
        ui.sameLine()
        if ui.iconButton(locked and ui.Icons.Padlock or ui.Icons.PadlockUnlocked) then
            state.setDriver1Locked(not locked)
        end
        if ui.itemHovered() then
            ui.setTooltip(locked and "Start is locked. Click to follow the replay time again"
                or "Start follows the replay time. Click to lock it")
        end
    end

    timeWidget("end", "End", d.endSec, function(delta) state.adjustEnd(index, delta) end)
    ui.sameLine()
    ui.textColored(string.format("(%ds)", math.floor(d.endSec - d.startSec + 0.5)), rgbm(1, 1, 1, 0.6))

    ui.popID()
end

-- Plays just this driver's perspective (both cameras, its own start to end), as it would
-- be recorded.
local function previewButton(index, size)
    ui.pushID("preview" .. tostring(index))
    if ui.iconButton(ui.Icons.Play, size) then
        state.startReplayJob(index)
    end
    if ui.itemHovered() then
        ui.setTooltip("Preview this driver's perspective")
    end
    ui.popID()
end

local function currentView(sim)
    if state.settings.uiMode == "detailed" then
    ui.setNextTextBold()
        ui.textWrapped("Use the in-game replay controls to select Driver 1")
    end
    ui.textAligned(ac.getDriverName(sim.focusedCar), vec2(0, 0.5), vec2(200, 22), true)
    ui.sameLine()
    previewButton(1)
    timeRangeView(1)
end

-- Added drivers are cards, reordered with the up/down arrows in each card's bottom-right
-- corner. Dragging a card by its background also works but is off for now: nothing shows
-- it's possible until the drop line appears. Set CARD_DRAG to true to turn it back on.
-- drag.from: index being dragged; drag.insert: the index it would take if dropped now
-- (before the card at that index; #drivers + 1 = after the last).
local CARD_DRAG = false
local drag = nil
local ARROW_SIZE = 20
local CARD_PAD = 4
local CARD_GAP = 6
local COLOR_CARD = rgbm(1, 1, 1, 0.04)
local COLOR_CARD_HOVER = rgbm(1, 1, 1, 0.08)
local COLOR_CARD_DRAGGED = rgbm(0, 0.6, 1, 0.25)
local cardHeights = {} -- index -> height measured last frame

-- Up or down arrow. Dimmed and inactive when the card can't move that way.
local function moveArrow(id, icon, enabled, tooltip)
    ui.pushID(id)
    local clicked = ui.iconButton(icon, vec2(ARROW_SIZE, ARROW_SIZE),
        enabled and rgbm.colors.white or rgbm(1, 1, 1, 0.2))
    ui.popID()
    if enabled and ui.itemHovered() then ui.setTooltip(tooltip) end
    return enabled and clicked
end

-- Draws one added driver's card. With CARD_DRAG, an invisible button covers the whole card
-- first, so a click on its background starts a drag instead of moving the app window; the
-- card's own buttons are drawn over it and still take their clicks. Returns its top-left
-- and bottom-right corners, whether it was removed, whether its background is held, and
-- -1/+1 when an arrow asked to move it up/down.
local function perspectiveCard(i, width)
    local d = state.init.selectedDrivers[i]
    local count = #state.init.selectedDrivers
    local start = ui.getCursor()
    local height = cardHeights[i] or 80

    local held, hovered = false, false
    if CARD_DRAG then
        ui.pushID("card" .. tostring(i))
        ui.invisibleButton("##drag", vec2(width, height), ui.ButtonFlags.AllowItemOverlap)
        ui.setItemAllowOverlap()
        held, hovered = ui.itemActive(), ui.itemHovered()
        ui.popID()
        if hovered and not drag and count > 2 then
            ui.setMouseCursor(ui.MouseCursor.ResizeNS)
            ui.setTooltip("Drag to change the recording order")
        end
    end
    local color = (drag and drag.from == i) and COLOR_CARD_DRAGGED
        or ((hovered and not drag) and COLOR_CARD_HOVER or COLOR_CARD)
    ui.drawRectFilled(start, start + vec2(width, height), color, 4)

    ui.setCursor(start)
    ui.beginGroup()
    ui.setCursor(start + vec2(CARD_PAD, CARD_PAD))
    ui.setNextTextBold()
    ui.text("Driver " .. tostring(i))
    ui.setCursorX(start.x + CARD_PAD)
    -- Preview and Trash sit in the same right-hand column as the up/down arrows below.
    local buttonsX = start.x + width - CARD_PAD - 2 * ARROW_SIZE - 2
    local buttonSize = vec2(ARROW_SIZE, ARROW_SIZE)
    -- Drivers are picked with the replay controls or the leaderboard, so this is a label.
    ui.textAligned(ac.getDriverName(d.carIndex), vec2(0, 0.5), vec2(buttonsX - start.x - CARD_PAD - 4, 22), true)
    -- setCursorX, not sameLine(x): inside a group sameLine's x is relative to the group.
    ui.sameLine()
    ui.setCursorX(buttonsX)
    previewButton(i, buttonSize)
    ui.pushID("trash" .. tostring(i))
    ui.sameLine(0, 2)
    local removed = ui.iconButton(ui.Icons.Trash, buttonSize)
    ui.popID()
    if not removed then
        ui.setCursorX(start.x + CARD_PAD)
        ui.beginGroup()
        timeRangeView(i)
        ui.endGroup()
    end
    ui.endGroup()
    -- The group's height already includes the top padding.
    cardHeights[i] = ui.itemRectSize().y + CARD_PAD
    local cardEnd = start + vec2(width, cardHeights[i])

    local move = nil
    if count > 2 and not removed then
        ui.setCursor(cardEnd - vec2(CARD_PAD + 2 * ARROW_SIZE + 2, CARD_PAD + ARROW_SIZE))
        if moveArrow("up" .. i, ui.Icons.ArrowUp, i > 2, "Record this driver earlier") then move = -1 end
        ui.sameLine(0, 2)
        if moveArrow("down" .. i, ui.Icons.ArrowDown, i < count, "Record this driver later") then move = 1 end
    end
    return start, cardEnd, removed, held, move
end

local function perspectiveView()
    local drivers = state.init.selectedDrivers
    local width = ui.availableSpaceX()
    if drag and not drivers[drag.from] then drag = nil end

    local cards = {}
    local pendingMove -- {from, to}, applied after every card is drawn
    for i = 2, #drivers do
        local start, cardEnd, removed, held, move = perspectiveCard(i, width)
        if removed then
            state.removeDriver(i)
            drag = nil
            return
        end
        if held and not drag and #drivers > 2 then
            drag = {from = i, insert = i}
        end
        if move then pendingMove = {i, i + move} end
        cards[i] = {start, cardEnd}
        ui.setCursor(vec2(start.x, cardEnd.y + CARD_GAP))
    end
    if pendingMove then state.moveDriver(pendingMove[1], pendingMove[2]) end
    if #drivers < 2 then return end

    if drag then
        -- Drop position: before a card when over its top half, after it when over its bottom half.
        for i = 2, #drivers do
            local start, cardEnd = cards[i][1], cards[i][2]
            if ui.rectHovered(start, cardEnd, false) then
                local mid = vec2(cardEnd.x, (start.y + cardEnd.y) / 2)
                drag.insert = ui.rectHovered(start, mid, false) and i or i + 1
            end
        end
        ui.setMouseCursor(ui.MouseCursor.ResizeNS)
        -- Line where the card would land, unless that's where it already is.
        if drag.insert ~= drag.from and drag.insert ~= drag.from + 1 then
            local y = drag.insert <= #drivers and cards[drag.insert][1].y - CARD_GAP / 2
                or cards[#drivers][2].y + CARD_GAP / 2
            ui.drawLine(vec2(cards[2][1].x, y), vec2(cards[2][1].x + width, y), COLOR_CURRENT, 2)
        end
        if not ui.mouseDown() then
            local to = drag.insert > drag.from and drag.insert - 1 or drag.insert
            state.moveDriver(drag.from, to)
            drag = nil
        end
    end
end

-- Text in the save folder box while it's being edited; saved when editing ends.
local obsDirText = nil

local function obsSettingsView()
    local installed = state.isObsInstalled()
    -- Without OBS the checkbox is greyed out, unticked and can't be clicked.
    if not installed then ui.pushDisabled() end
    if ui.checkbox("Record with OBS", state.isObsRecording()) and installed then
        state.setObsRecording(not state.isObsRecording())
    end
    if not installed then ui.popDisabled() end
    if ui.itemHovered(ui.HoveredFlags.AllowWhenDisabled) then
        if installed then
            ui.setTooltip("Records the whole replay as one video, using OBS's own profile and scenes.\n"
                .. "OBS is started if it isn't running. Its WebSocket server must be on\n"
                .. "(in OBS: Tools > WebSocket Server Settings)")
        else
            ui.setTooltip("OBS isn't installed. Install it from obsproject.com, or set OBS_PATH\n"
                .. "in settings.ini if it's installed somewhere else")
        end
    end
    if not installed then
        ui.textColored("OBS not found", rgbm(1, 1, 1, 0.5))
    elseif state.settings.uiMode == "detailed" then
        ui.textWrapped("Starts and stops OBS automatically and names each video after the incident")
    end
    if not state.isObsRecording() then return end

    -- One-time OBS setup. The app reads OBS's port and password itself, so this is all it needs.
    ui.pushStyleColor(ui.StyleColor.Text, rgbm(1, 1, 1, 0.6))
    ui.textWrapped("Turn on OBS's WebSocket server once:")
    ui.textWrapped("1. Open OBS")
    ui.textWrapped("2. Go to Tools > WebSocket Server Settings")
    ui.textWrapped('3. Tick "Enable WebSocket server" and click OK')
    ui.popStyleColor()
    ui.dummy(vec2(0, 4))

    ui.text("Save folder")
    if obsDirText == nil then
        local dir = state.getObsDirectory()
        obsDirText = dir ~= "" and dir or state.defaultObsDirectory()
    end
    ui.pushItemWidth(ui.availableSpaceX())
    local text, _, enter = ui.inputText("##obsDirectory", obsDirText)
    ui.popItemWidth()
    obsDirText = text
    if enter or ui.itemDeactivatedAfterEdit() then
        -- The default is saved as "", so it follows the user's Videos folder.
        local value = text:gsub("^%s+", ""):gsub("%s+$", "")
        state.setObsDirectory(value == state.defaultObsDirectory() and "" or value)
        obsDirText = nil
    end
    if ui.itemHovered() then
        ui.setTooltip("Folder OBS saves the videos in. Clear it to go back to Videos\\LFM Auto Report")
    end
end

-- Collapsible, and collapsed when the app opens (tree nodes start closed).
local function settingsView()
    ui.pushFont(ui.Font.Title)
    local isOpen = ui.beginTreeNode("Settings", ui.TreeNodeFlags.Framed)
    ui.popFont()
    if not isOpen then return end
    ui.dummy(vec2(0, 4))

    ui.pushStyleVar(ui.StyleVar.FrameBorderSize, 1)
    ui.pushStyleColor(ui.StyleColor.Border, rgbm(1,1,1,.2))

    if ui.checkbox("Show Help", state.settings.uiMode == "detailed") then
        state.settings.uiMode = state.settings.uiMode == "detailed" and "simple" or "detailed"
        state.settings.settingsini:setAndSave("UI_OPTIONS", "UI_MODE", state.settings.uiMode)
    end
    if ui.itemHovered() then
        ui.setTooltip("Shows instructions and an explanation under each setting")
    end

    ui.dummy(vec2(0, 4))
    if ui.checkbox("Driver Names", state.init.showDriverNames) then
        state.init.showDriverNames = not state.init.showDriverNames
    end
    if state.settings.uiMode == "detailed" then
        ui.textWrapped("Required for a report submission. Disable if you want to share in the LFM Discord")
    end

    ui.dummy(vec2(0, 4))
    if ui.checkbox("Ideal Visibility", state.isClearConditions()) then
        state.setClearConditions(not state.isClearConditions())
    end
    if ui.itemHovered() then
        ui.setTooltip("Shows the replay with clear skies, a dry track and the sun at midday")
    end
    if state.settings.uiMode == "detailed" then
        ui.textWrapped("Keeps the replay visible regardless of rain, fog or time of day")
    end

    ui.dummy(vec2(0, 4))
    if ui.checkbox("Show Relative During Playback", state.settings.showPlaybackRelative) then
        state.setShowPlaybackRelative(not state.settings.showPlaybackRelative)
    end
    if ui.itemHovered() then
        ui.setTooltip("Opens a window with the cars around the viewed car while replaying")
    end
    if ui.checkbox("Show Inputs During Playback", state.settings.showPlaybackInputs) then
        state.setShowPlaybackInputs(not state.settings.showPlaybackInputs)
    end
    if ui.itemHovered() then
        ui.setTooltip("Opens a window with each driver's pedals, gear, speed and steering while replaying")
    end
    if state.settings.uiMode == "detailed" then
        ui.textWrapped("Each playback window can be moved by dragging its title bar, shown on hover")
    end

    ui.dummy(vec2(0, 4))
    obsSettingsView()

    ui.popStyleColor()
    ui.popStyleVar()
    ui.endTreeNode()
end

local function startButtonView()
    ui.pushStyleColor(ui.StyleColor.Button, rgbm(0, 186, 0, .5))
    ui.setNextTextBold()
    if ui.button("Start Replay Capture", vec2(230, 35)) then
        state.startReplayJob()
    end
    ui.popStyleColor(1)
end

local function warningsView()
    if state.settings.uiMode == "detailed" and not state.isObsRecording() then
        ui.icon(ui.Icons.Warning, vec2(15, 15), rgbm.colors.red)
        ui.sameLine()
        ui.setNextTextBold()
        ui.text("Don't forget to start screen recording")
        ui.sameLine()
        ui.icon(ui.Icons.Warning, vec2(15, 15), rgbm.colors.red)
    end

    if ac.getSim().hideSteeringWheel then
        ui.icon(ui.Icons.Warning, vec2(15, 15), rgbm.colors.red)
        ui.sameLine()
        ui.setNextTextBold()
        ui.text("Steering Wheel Not Visible")
        ui.sameLine()
        ui.icon(ui.Icons.Warning, vec2(15, 15), rgbm.colors.red)
    end
end


local function mainView(sim)
    ui.pushFont(ui.Font.Title)
    ui.text("Report")
    ui.popFont()
    ui.dummy(vec2(0, 10))
    currentView(sim)

    ui.dummy(vec2(0, 10))

    perspectiveTopY = ui.cursorScreenPos().y
    perspectiveView()

    ui.dummy(vec2(0, 10))

    startButtonView()

    ui.dummy(vec2(0, 10))
    warningsView()
    ui.dummy(vec2(0, 10))

    settingsView()
    ui.dummy(vec2(0, 10))
end


local function configView()
    local sim = ac.getSim()
    state.syncDriver1()
    local height = ui.availableSpace().y

    -- Timeline | Relative | report. Timeline and Relative are each as wide as their longest row
    -- needs and the report column is REPORT_WIDTH. The window can't be made wider than that,
    -- so there's no empty space. If it's narrower, the side columns shrink in proportion, and
    -- only then does text get shortened.
    local timelineNeed = math.max(SIDE_MIN_WIDTH, timeline.requiredWidth(sim) + sideOverhead.timelineColumn + TEXT_SLACK)
    local relativeNeed = math.max(SIDE_MIN_WIDTH, leaderboard.requiredWidth(sim) + sideOverhead.relativeColumn + TEXT_SLACK)
    local windowPadding = ui.windowWidth() - ui.availableSpaceX()
    local fixed = REPORT_WIDTH + COLUMN_GAP + ARROW_GAP + windowPadding
    -- Collapsed, the timeline's column is just the strip that opens it.
    local timelineMin = sidebar.open and SIDE_MIN_WIDTH or STRIP_W
    local timelineMax = sidebar.open and timelineNeed or STRIP_W
    setWindowWidthLimits(timelineMin + SIDE_MIN_WIDTH + fixed, timelineMax + relativeNeed + fixed)

    local available = ui.availableSpaceX() - REPORT_WIDTH - COLUMN_GAP - ARROW_GAP
    local relativeWidth
    if sidebar.open then
        local scale = math.min(1, available / (timelineNeed + relativeNeed))
        sidebar.width = math.max(SIDE_MIN_WIDTH, math.floor(timelineNeed * scale))
        relativeWidth = math.max(SIDE_MIN_WIDTH, math.floor(relativeNeed * scale))
    else
        relativeWidth = math.max(SIDE_MIN_WIDTH, math.min(relativeNeed, available - STRIP_W))
    end

    local function sideColumn(id, title, width, content, header, gapAfter)
        ui.childWindow(id, vec2(width, height), true, function()
            -- Padding, border and scrollbar as CSP actually draws them in this column, used
            -- for next frame's width.
            sideOverhead[id] = width - ui.availableSpaceX()
            ui.pushFont(ui.Font.Title)
            ui.text(title)
            ui.popFont()
            if header then header() end
            ui.dummy(vec2(0, 4))
            content()
        end)
        ui.sameLine(0, gapAfter or -1)
    end
    if sidebar.open then
        sideColumn("timelineColumn", "Timeline", sidebar.width, function() timeline.render(sim) end, sidebarHeader)
    else
        sidebarStrip(height, timelineNeed - STRIP_W)
    end
    sideColumn("relativeColumn", "Relative", relativeWidth, function() leaderboard.render(sim) end, nil, ARROW_GAP)
    -- Report column's top-left, window-local and on screen, for placing the arrow afterwards.
    local columnLocal, columnScreen = ui.getCursor(), ui.cursorScreenPos()
    perspectiveTopY = nil
    ui.childWindow("reportColumn", vec2(ui.availableSpaceX(), height), false, function()
        if state.settings.uiMode == "detailed" then
            instructionsView()
        end
        ui.dummy(vec2(0, 10))
        mainView(sim)
    end)

    -- Arrow in the gap, from Relative towards the perspective list, as a hint that the + next
    -- to a driver's name adds a perspective. Hidden when the list is scrolled out of view.
    if perspectiveTopY then
        local half = ARROW_SIZE_HINT / 2
        local y = columnLocal.y + (perspectiveTopY - columnScreen.y) + 11
        if y > columnLocal.y + half and y < columnLocal.y + height - half then
            local cx = columnLocal.x - ARROW_PAD_RIGHT - half
            ui.drawIcon(ui.Icons.ArrowRight, vec2(cx - half, y - half), vec2(cx + half, y + half), COLOR_ARROW)
        end
    end
end

-- While capturing or previewing, the main window is closed and the playback windows are open;
-- afterwards it's the other way round. Called from script.update, since the main window doesn't
-- render while it's closed. The windows being opened go first, so the app (LAZY = FULL) always
-- has an open window and isn't unloaded. nil until the first call, which also closes any
-- playback window CSP reopened from an earlier session.
local wasExecuting = nil

-- Default layout, the first time each playback window opens: side by side along the top right
-- of the screen, list rightmost, then Relative, then Inputs, so none overlap whatever their height.
local PLACE_ORDER = {playbackList = 0, playbackRelative = 1, playbackInputs = 2}
local PLACE_WIDTH = 280 -- room per window (content is RUN_WIDTH plus window padding)
local PLACE_GAP = 10
local PLACE_MARGIN = vec2(20, 80) -- from the screen's right and top edges

function findWindow(id)
    local suffix = "_" .. id
    for _, w in ipairs(ac.getAppWindows()) do
        if w.name:sub(-#suffix) == suffix
            and (w.name:find("LFM Auto Report", 1, true) or w.name:find("LFMAutoReport", 1, true)) then
            local accessor = ac.accessAppWindow(w.name)
            if accessor and accessor:valid() then return accessor end
        end
    end
    return nil
end

-- Tried every frame while executing: a window may not exist yet in the frame it's opened.
local function placeNewWindows()
    for id, slot in pairs(PLACE_ORDER) do
        if not state.settings.playbackPlaced[id] and ac.isWindowOpen(id) then
            local accessor = findWindow(id)
            if accessor then
                local screenW = ac.getUI().windowSize.x
                local x = screenW - PLACE_MARGIN.x - (slot + 1) * PLACE_WIDTH - slot * PLACE_GAP
                accessor:move(vec2(math.max(0, x), PLACE_MARGIN.y))
                state.markPlaybackPlaced(id)
            end
        end
    end
end

function VIEW.update()
    local executing = state.running.isExecuting
    if executing then placeNewWindows() end
    if executing == wasExecuting then return end
    wasExecuting = executing
    if executing then
        -- The perspective list (with Cancel) always opens; the others follow their settings.
        ac.setWindowOpen("playbackList", true)
        ac.setWindowOpen("playbackRelative", state.settings.showPlaybackRelative)
        ac.setWindowOpen("playbackInputs", state.settings.showPlaybackInputs)
        ac.setWindowOpen("main", false)
    else
        inputsLayout = {} -- so the Inputs window is sized again next time it opens
        ac.setWindowOpen("main", true)
        for _, id in ipairs(PLAYBACK_WINDOWS) do ac.setWindowOpen(id, false) end
    end
end

function VIEW.render()
    -- Closed while executing; this covers the frame before update closes it.
    if state.running.isExecuting then return end
    configView()
end

return VIEW