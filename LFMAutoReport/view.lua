local state = require("state")
local utils = require("utils")
local leaderboard = require("leaderboard")
local timeline = require("timeline")

local VIEW = {}

local REPORT_WIDTH = 270   -- report column (Driver 1, perspectives, Start button)
local SIDE_MIN_WIDTH = 200 -- Timeline and Relative columns never get narrower than this
local COLUMN_GAP = 8       -- default horizontal item spacing between the two columns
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
local RUN_WIDTH = 260
local RUN_ROW_H = 22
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

local function runView()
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
local function previewButton(index)
    ui.pushID("preview" .. tostring(index))
    if ui.iconButton(ui.Icons.Play) then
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

local function perspectiveView()
    for i = 2, #state.init.selectedDrivers do
        local d = state.init.selectedDrivers[i]
        ui.setNextTextBold()
        ui.textWrapped("Driver " .. tostring(i))
        -- Drivers are picked with the replay controls or the leaderboard, so this is a label.
        ui.textAligned(ac.getDriverName(d.carIndex), vec2(0, 0.5), vec2(170, 22), true)
        ui.sameLine()
        previewButton(i)
        ui.pushID("trash" .. tostring(i))
        ui.sameLine()
        local removed = ui.iconButton(ui.Icons.Trash)
        ui.popID()
        if removed then
            state.removeDriver(i)
            break
        end
        timeRangeView(i)
    end
end

local function driverNamesView()
    ui.pushStyleVar(ui.StyleVar.FrameBorderSize, 1)
    ui.pushStyleColor(ui.StyleColor.Border, rgbm(1,1,1,.2))
    if ui.checkbox("Driver Names", state.init.showDriverNames) then
        state.init.showDriverNames = not state.init.showDriverNames
    end
    ui.popStyleColor()
    ui.popStyleVar()
    if state.settings.uiMode == "detailed" then
        ui.textWrapped("Required for a report submission. Disable if you want to share in the LFM Discord")
    end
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
    if state.settings.uiMode == "detailed" then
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

    perspectiveView()

    ui.dummy(vec2(0, 10))

    driverNamesView()

    ui.dummy(vec2(0, 10))

    startButtonView()

    ui.dummy(vec2(0, 10))
    warningsView()
    ui.dummy(vec2(0, 10))
end

local function uiModeView()
    ui.setNextTextBold()
    ui.textWrapped("Show Help")
    ui.pushStyleVar(ui.StyleVar.FrameBorderSize, 1)
    ui.pushStyleColor(ui.StyleColor.Border, rgbm(1,1,1,.2))
    if ui.checkbox("##UI Mode", state.settings.uiMode == "detailed") then
        if state.settings.uiMode == "detailed" then
            state.settings.uiMode = "simple"
            state.settings.settingsini:setAndSave("UI_OPTIONS", "UI_MODE", "simple")
        else
            state.settings.uiMode = "detailed"
            state.settings.settingsini:setAndSave("UI_OPTIONS", "UI_MODE", "detailed")
        end
    end
    ui.popStyleColor()
    ui.popStyleVar()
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
    local fixed = REPORT_WIDTH + 2 * COLUMN_GAP + windowPadding
    setWindowWidthLimits(2 * SIDE_MIN_WIDTH + fixed, timelineNeed + relativeNeed + fixed)

    local available = ui.availableSpaceX() - REPORT_WIDTH - 2 * COLUMN_GAP
    local scale = math.min(1, available / (timelineNeed + relativeNeed))
    local timelineWidth = math.max(SIDE_MIN_WIDTH, math.floor(timelineNeed * scale))
    local relativeWidth = math.max(SIDE_MIN_WIDTH, math.floor(relativeNeed * scale))

    local function sideColumn(id, title, width, content)
        ui.childWindow(id, vec2(width, height), true, function()
            -- Padding, border and scrollbar as CSP actually draws them in this column, used
            -- for next frame's width.
            sideOverhead[id] = width - ui.availableSpaceX()
            ui.pushFont(ui.Font.Title)
            ui.text(title)
            ui.popFont()
            ui.dummy(vec2(0, 4))
            content()
        end)
        ui.sameLine()
    end
    sideColumn("timelineColumn", "Timeline", timelineWidth, function() timeline.render(sim) end)
    sideColumn("relativeColumn", "Relative", relativeWidth, function() leaderboard.render(sim) end)
    ui.childWindow("reportColumn", vec2(ui.availableSpaceX(), height), false, function()
        if state.settings.uiMode == "detailed" then
            instructionsView()
        end
        ui.dummy(vec2(0, 10))
        mainView(sim)
        uiModeView()
    end)
end

-- While capturing or previewing, the window shrinks to the run overlay's width, keeping its
-- right edge where it was; afterwards it goes back to its old position and size.
local savedWindow -- {position, size} while shrunk
local wasExecuting = false

local function findAppWindow()
    for _, w in ipairs(ac.getAppWindows()) do
        if w.title == "LFM Auto Report" or w.name:find("LFMAutoReport", 1, true) then
            local accessor = ac.accessAppWindow(w.name)
            if accessor and accessor:valid() then return accessor end
        end
    end
    return nil
end

local function shrinkWindow()
    local accessor = findAppWindow()
    if not accessor then return end
    local position, size = accessor:position(), accessor:size()
    local width = math.ceil(RUN_WIDTH + ui.windowWidth() - ui.availableSpaceX())
    if width >= size.x then return end
    savedWindow = {position = position:clone(), size = size:clone()}
    ac.setWindowSizeConstraints("main", vec2(width, MIN_HEIGHT), vec2(width, MAX_HEIGHT))
    windowLimits = {}
    accessor:resize(vec2(width, size.y))
    accessor:move(vec2(position.x + size.x - width, position.y))
end

local function restoreWindow()
    if not savedWindow then return end
    local saved = savedWindow
    savedWindow = nil
    -- Loose limits so the old size isn't clamped; configView sets the real ones next frame.
    ac.setWindowSizeConstraints("main", vec2(0, MIN_HEIGHT), vec2(100000, MAX_HEIGHT))
    windowLimits = {}
    local accessor = findAppWindow()
    if not accessor then return end
    accessor:resize(saved.size)
    accessor:move(saved.position)
end

function VIEW.render()
    local executing = state.running.isExecuting
    if executing ~= wasExecuting then
        wasExecuting = executing
        if executing then shrinkWindow() else restoreWindow() end
    end
    if executing then
        ac.setWindowBackground('main', rgbm(0,0,0,0))
        runView()
    else
        ac.setWindowBackground('main', nil)
        configView()
    end
end

return VIEW