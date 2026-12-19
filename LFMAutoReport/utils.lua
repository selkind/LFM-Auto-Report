local UTILS = {
    keyNames = {
        [1] = "LeftButton",
        [2] = "RightButton",
        [3] = "Cancel",
        [4] = "MiddleButton",
        [5] = "XButton1",
        [6] = "XButton2",
        [8] = "Back",
        [9] = "Tab",
        [12] = "Clear",
        [13] = "Return",
        [16] = "Shift",
        [17] = "Control",
        [18] = "Menu",
        [19] = "Pause",
        [20] = "Capital",
        [21] = "Hangul",
        [23] = "Junja",
        [24] = "Final",
        [25] = "Kanji",
        [27] = "Escape",
        [28] = "Convert",
        [29] = "NonConvert",
        [30] = "Accept",
        [31] = "ModeChange",
        [32] = "Space",
        [33] = "PageUp",
        [34] = "PageDown",
        [35] = "End",
        [36] = "Home",
        [37] = "Left",
        [38] = "Up",
        [39] = "Right",
        [40] = "Down",
        [41] = "Select",
        [42] = "Print",
        [43] = "Execute",
        [44] = "Snapshot",
        [45] = "Insert",
        [46] = "Delete",
        [47] = "Help",
        [48] = "D0",
        [49] = "D1",
        [50] = "D2",
        [51] = "D3",
        [52] = "D4",
        [53] = "D5",
        [54] = "D6",
        [55] = "D7",
        [56] = "D8",
        [57] = "D9",
        [65] = "A",
        [66] = "B",
        [67] = "C",
        [68] = "D",
        [69] = "E",
        [70] = "F",
        [71] = "G",
        [72] = "H",
        [73] = "I",
        [74] = "J",
        [75] = "K",
        [76] = "L",
        [77] = "M",
        [78] = "N",
        [79] = "O",
        [80] = "P",
        [81] = "Q",
        [82] = "R",
        [83] = "S",
        [84] = "T",
        [85] = "U",
        [86] = "V",
        [87] = "W",
        [88] = "X",
        [89] = "Y",
        [90] = "Z",
        [91] = "LeftWin",
        [92] = "RightWin",
        [93] = "Apps",
        [95] = "Sleep",
        [96] = "NumPad0",
        [97] = "NumPad1",
        [98] = "NumPad2",
        [99] = "NumPad3",
        [100] = "NumPad4",
        [101] = "NumPad5",
        [102] = "NumPad6",
        [103] = "NumPad7",
        [104] = "NumPad8",
        [105] = "NumPad9",
        [106] = "Multiply",
        [107] = "Add",
        [108] = "Separator",
        [109] = "Subtract",
        [110] = "Decimal",
        [111] = "Divide",
        [112] = "F1",
        [113] = "F2",
        [114] = "F3",
        [115] = "F4",
        [116] = "F5",
        [117] = "F6",
        [118] = "F7",
        [119] = "F8",
        [120] = "F9",
        [121] = "F10",
        [122] = "F11",
        [123] = "F12",
        [124] = "F13",
        [125] = "F14",
        [126] = "F15",
        [127] = "F16",
        [128] = "F17",
        [129] = "F18",
        [130] = "F19",
        [131] = "F20",
        [132] = "F21",
        [133] = "F22",
        [134] = "F23",
        [135] = "F24",
        [136] = "NavigationView",
        [137] = "NavigationMenu",
        [138] = "NavigationUp",
        [139] = "NavigationDown",
        [140] = "NavigationLeft",
        [141] = "NavigationRight",
        [142] = "NavigationAccept",
        [143] = "NavigationCancel",
        [144] = "NumLock",
        [145] = "Scroll",
        [146] = "OemFjJisho",
        [147] = "OemFjMasshou",
        [148] = "OemFjTouroku",
        [149] = "OemFjLoya",
        [150] = "OemFjRoya",
        [160] = "LeftShift",
        [161] = "RightShift",
        [162] = "LeftControl",
        [163] = "RightControl",
        [164] = "LeftMenu",
        [165] = "RightMenu",
        [166] = "BrowserBack",
        [167] = "BrowserForward",
        [168] = "BrowserRefresh",
        [169] = "BrowserStop",
        [170] = "BrowserSearch",
        [171] = "BrowserFavorites",
        [172] = "BrowserHome",
        [173] = "VolumeMute",
        [174] = "VolumeDown",
        [175] = "VolumeUp",
        [176] = "MediaNextTrack",
        [177] = "MediaPrevTrack",
        [178] = "MediaStop",
        [179] = "MediaPlayPause",
        [180] = "LaunchMail",
        [181] = "LaunchMediaSelect",
        [182] = "LaunchApp1",
        [183] = "LaunchApp2",
        [186] = "Oem1",
        [187] = "OemPlus",
        [188] = "OemComma",
        [189] = "OemMinus",
        [190] = "OemPeriod",
        [191] = "Oem2",
        [192] = "Oem3",
        [195] = "GamepadA",
        [196] = "GamepadB",
        [197] = "GamepadX",
        [198] = "GamepadY",
        [199] = "GamepadRightShoulder",
        [200] = "GamepadLeftShoulder",
        [201] = "GamepadLeftTrigger",
        [202] = "GamepadRightTrigger",
        [203] = "GamepadDpadUp",
        [204] = "GamepadDpadDown",
        [205] = "GamepadDpadLeft",
        [206] = "GamepadDpadRight",
        [207] = "GamepadMenu",
        [208] = "GamepadView",
        [209] = "GamepadLeftThumbstickButton",
        [210] = "GamepadRightThumbstickButton",
        [211] = "GamepadLeftThumbstickUp",
        [212] = "GamepadLeftThumbstickDown",
        [213] = "GamepadLeftThumbstickRight",
        [214] = "GamepadLeftThumbstickLeft",
        [215] = "GamepadRightThumbstickUp",
        [216] = "GamepadRightThumbstickDown",
        [217] = "GamepadRightThumbstickRight",
        [218] = "GamepadRightThumbstickLeft",
        [219] = "SquareOpenBracket",
        [221] = "SquareCloseBracket",

    }
}

local function sanitizeFilename(str)

    if not str or str == "" then return "Unknown" end

    local clean = str:gsub("[%c%s%z%\\%/%:%*%?%\"%<\">%|]", "_")

    return clean:gsub("_+", "_")
end 

local function getCleanDriverName(carIndex)

    local car = ac.getDriverName(carIndex)

    return sanitizeFilename(car)
end 

function UTILS.generateClipFilename(reportingDriver, reportedDriver, reportLap, reportLapTime)
    return sanitizeFilename(string.format("%s_%s_%s_Lap_%d_%d_Sec_LFM_Report.mp4", ac.getTrackName(), reportingDriver, reportedDriver, reportLap, reportLapTime))
end

-- Replay time helpers. AC addresses the replay by frame index; the UI and state use seconds.
function UTILS.frameToSec(frame)
    return frame * ac.getSim().replayFrameMs / 1000
end

function UTILS.secToFrame(sec)
    return math.floor(sec * 1000 / ac.getSim().replayFrameMs + 0.5)
end

function UTILS.replayNowSec()
    return UTILS.frameToSec(ac.getSim().replayCurrentFrame)
end

-- Last valid replay time in seconds, or nil if the replay length is unknown.
function UTILS.replayMaxSec()
    local frames = ac.getSim().replayFrames
    if not frames or frames <= 0 then return nil end
    return UTILS.frameToSec(frames - 1)
end

function UTILS.formatTime(sec)
    local whole = math.floor(sec)
    return string.format("%d:%02d", math.floor(whole / 60), whole % 60)
end

function UTILS.dumpRef(ref, label)
  ac.log(string.format('--- %s: %d element(s) ---', label or 'ref', ref:size()))
  local children = ref:getChildren()
  for i = 1, children:size() do
    ac.log(string.format(
      '[%d] name=%s class=%s active=%s visible=%s',
      i, children:name(i), tostring(children:class(i)), tostring(children:isActive(i)), tostring(children:isVisible(i))
    ))
  end
end
-- local carsRoot = const(ac.findNodes('carsRoot:yes'))
-- UTILS.dumpRef(carsRoot, 'wheels')

return UTILS