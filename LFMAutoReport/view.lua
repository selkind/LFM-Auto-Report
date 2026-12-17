local state = require("state")
local utils = require("utils")

local VIEW = {}

local function runView()
        ui.setNextTextBold()
        ui.textColored("Replaying Perspective: " .. ac.getDriverName(state.init.selectedDrivers[state.running.currentPass][1]), rgbm(1, 0.8, 0, 1))
        local textWidth = ui.itemRectSize().x
        ui.pushStyleColor(ui.StyleColor.Button, rgbm(155, 0, 0, .5))
        ui.setNextTextBold()
        if ui.button("Cancel", vec2(textWidth, 30)) then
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
        ui.textWrapped("2. Navigate to the start of the incident")
        ui.textWrapped("3. Add or remove driver perspectives")
        ui.textWrapped("4. Set the amount of time to record each perspective")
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

local function currentView(sim)
    if state.settings.uiMode == "detailed" then
    ui.setNextTextBold()
        ui.textWrapped("Use the in-game replay controls to select Driver 1")
    end
    ui.textWrapped(ac.getDriverName(sim.focusedCar))
end

local function addDriverView(n, sim)
    if n ~= #state.init.selectedDrivers or #state.init.selectedDrivers / 2 == sim.carsCount then return end
    if state.settings.uiMode == "detailed" then
        ui.setNextTextBold()
        ui.textWrapped("Add Driver")
    end
    ui.pushID("plus" .. tostring(n))
    if ui.iconButton(ui.Icons.Plus, vec2(230, 25)) then
        table.insert(state.init.selectedDrivers, {n/2, {ac.CameraMode.Drivable, ac.DrivableCamera.Chase2}})
        table.insert(state.init.selectedDrivers, {n/2, {ac.CameraMode.Cockpit, nil}})
    end
    ui.popID()
end

local function perspectiveView(sim)
    for i = 4, #state.init.selectedDrivers, 2 do
        ui.setNextTextBold()
        ui.textWrapped("Driver " .. tostring(i/2))
        ui.pushItemWidth(200)
        if ui.beginCombo("##DriverSelect"..tostring(i), ac.getDriverName(state.init.selectedDrivers[i][1])) then
            for j = 0, sim.carsCount - 1 do
                local driverName = ac.getDriverName(j)
                local isSelected = (j == state.init.selectedDrivers[i][1])

                if ui.selectable(driverName, isSelected) then
                    state.init.selectedDrivers[i][1] = j
                    state.init.selectedDrivers[i-1][1] = j
                end
            end
            ui.endCombo()
            ui.popItemWidth()
        end
        ui.pushID("trash" .. tostring(i))
        ui.sameLine()
        if ui.iconButton(ui.Icons.Trash) then
            table.remove(state.init.selectedDrivers, i)
            table.remove(state.init.selectedDrivers, i - 1)
            ui.popID()
            break
        end
        addDriverView(i, sim)
    end
end

local function durationView()
    ui.setNextTextBold()
    ui.textWrapped("Record each perspective for:")

    ui.pushID("minusDuration")
    if ui.iconButton(ui.Icons.Minus) then
        if state.init.incidentDurationSec > 1 then
            state.init.incidentDurationSec = state.init.incidentDurationSec - 1
        end
    end
    ui.popID()
    ui.sameLine()
    ui.pushItemWidth(25)
    local newDuration, durationChanged = ui.inputText("##Duration Select", tostring(state.init.incidentDurationSec))
    if durationChanged and tonumber(newDuration) then
        state.init.incidentDurationSec = tonumber(newDuration)
    end
    ui.popItemWidth()
    ui.sameLine()
    ui.pushID("plusDuration")
    if ui.iconButton(ui.Icons.Plus) then
        state.init.incidentDurationSec = state.init.incidentDurationSec + 1
    end
    ui.popID()
    ui.sameLine()
    ui.setNextTextBold()
    ui.text("Seconds")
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
    addDriverView(2, sim)

    ui.dummy(vec2(0, 10))

    perspectiveView(sim)

    ui.dummy(vec2(0, 10))

    durationView()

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
    if state.settings.uiMode == "detailed" then
        instructionsView()
    end
    ui.dummy(vec2(0, 10))
    mainView(sim)
    uiModeView()
end

function VIEW.render()
    if state.running.isExecuting then
        ac.setWindowBackground('main', rgbm(0,0,0,0))
        runView()
    else
        ac.setWindowBackground('main', nil)
        configView()
    end
end

return VIEW