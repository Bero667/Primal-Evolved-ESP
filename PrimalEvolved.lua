-- ==========================================================
-- Primal Evolved ESP (skeet_lib UI)
-- ==========================================================

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer

-- ==========================================
-- CLEAN UP A PREVIOUS RUN OF THIS SCRIPT
-- ==========================================
-- Re-running used to stack extra loops, render connections and
-- Drawings on top of the old ones. Stop the old copy first.

if type(_G) == "table" and _G.PrimalESP_Cleanup then
    pcall(_G.PrimalESP_Cleanup)
end

local alive = true

local SCAN_BATCH_SIZE = 150
local PRUNE_MARGIN = 1.2 -- drop tracked objects beyond range * this

local MAX_TRACKED = {
    Notes = 100,
    Containers = 100,
    Turrets = 100,
    Creatures = 60,
    Sleepers = 100
}

local tracked = {
    Notes = {},
    Containers = {},
    Turrets = {},
    Creatures = {},
    Sleepers = {}
}

local trackedCount = {
    Notes = 0,
    Containers = 0,
    Turrets = 0,
    Creatures = 0,
    Sleepers = 0
}

-- ==========================================
-- REFRESH SLOTS
-- ==========================================
-- An attribute read costs about 0.4 ms. Refreshing every object on the
-- same tick made a ~160 ms hitch every couple of seconds, so each object
-- is pinned to one of SLOT_COUNT ticks and only that slice refreshes per
-- render. Everyone still refreshes on its own interval, just spread out.

local SLOT_COUNT = 12
local slotCounter = 0

local function nextSlot()
    slotCounter = slotCounter + 1
    return slotCounter % SLOT_COUNT
end

-- ==========================================
-- COLORS
-- ==========================================

local colors = {
    Notes = Color3.fromRGB(255, 255, 255),
    Containers = Color3.fromRGB(0, 255, 150),
    Turrets = Color3.fromRGB(255, 170, 60),
    Creatures = Color3.fromRGB(255, 100, 100),
    Sleepers = Color3.fromRGB(200, 100, 255)
}

local creatureNameColor = Color3.fromRGB(255, 255, 255)
local creatureDistanceColor = Color3.fromRGB(255, 80, 80)

local kbWidgets = {}

local scanBusy = false
local refreshRequested = false

-- ==========================================
-- SAVED SETTINGS
-- ==========================================
-- Widgets are rebuilt with their defaults every time the script runs, so
-- the current values are mirrored to a small file and fed back in as the
-- defaults. A missing or malformed file simply means "use the defaults".

local SETTINGS_FILE = "PrimalEvolved.cfg"

local savedSettings = {}

-- Settings are stored one per line as "id=value" and parsed as text:
-- Matcha runs loadstring chunks in their own environment and drops their
-- return values, so a Lua-literal settings file could never be read back.
do
    local ok, content = pcall(readfile, SETTINGS_FILE)

    if ok and type(content) == "string" then

        for line in content:gmatch("[^\r\n]+") do

            local key, raw = line:match("^([%w_]+)=(.*)$")

            if key then

                if raw == "true" then
                    savedSettings[key] = true
                elseif raw == "false" then
                    savedSettings[key] = false
                elseif raw:match("^{.*}$") then
                    local numbers = {}
                    for number in raw:gmatch("[^,{}]+") do
                        numbers[#numbers + 1] = tonumber(number)
                    end
                    if #numbers >= 3 then
                        savedSettings[key] = numbers
                    end
                else
                    local number = tonumber(raw)
                    savedSettings[key] = number or raw
                end
            end
        end
    end
end

local function formatValue(value)

    local kind = type(value)

    if kind == "number" or kind == "boolean" then
        return tostring(value)
    end

    if kind == "string" then
        return (value:gsub("[\r\n]+", " "))
    end

    if kind == "table" then

        return "{" .. table.concat({
            tostring(value[1]), tostring(value[2]),
            tostring(value[3]), tostring(value[4])
        }, ",") .. "}"
    end

    return ""
end

local function saveSettings()

    local lines = {}

    for key, value in pairs(savedSettings) do
        lines[#lines + 1] = key .. "=" .. formatValue(value)
    end

    pcall(writefile, SETTINGS_FILE, table.concat(lines, "\n") .. "\n")
end

-- Widget default read from the saved file. Anything missing, or saved as
-- a different type than the widget expects, keeps the normal default.
local builtSettings = {}

local function savedValue(id, fallback)

    builtSettings[id] = true

    local value = savedSettings[id]

    if type(value) ~= type(fallback) then
        return fallback
    end

    return value
end

local function savedColour(id, r, g, b, a)

    local value = savedSettings[id]

    if type(value) ~= "table" then
        return r, g, b, a
    end

    return tonumber(value[1]) or r,
        tonumber(value[2]) or g,
        tonumber(value[3]) or b,
        tonumber(value[4]) or a
end

-- Colours are also applied straight away: the tab is built lazily, so the
-- picker callbacks that normally set these may not have run yet.
do
    local colourSetters = {
        { "lid_color", function(c) colors.Notes = c end },
        { "container_color", function(c) colors.Containers = c end },
        { "turret_color", function(c) colors.Turrets = c end },
        { "sleeper_color", function(c) colors.Sleepers = c end },
        { "creature_color", function(c) colors.Creatures = c end },
        { "creature_name_color", function(c) creatureNameColor = c end },
        { "creature_distance_color", function(c) creatureDistanceColor = c end }
    }

    for _, entry in ipairs(colourSetters) do

        local saved = savedSettings[entry[1]]

        if type(saved) == "table" and tonumber(saved[1]) then

            entry[2](Color3.new(
                tonumber(saved[1]) or 0,
                tonumber(saved[2]) or 0,
                tonumber(saved[3]) or 0
            ))
        end
    end
end

-- ==========================================
-- SETTING VALUES
-- ==========================================
-- The ESP logic reads its options through UI.GetValue(id), the same call the
-- old Matcha menu offered. Here a plain table holds the values and the skeet
-- widgets keep it up to date.

local values = {}
local elements = {}

local UI = {}

function UI.GetValue(id)
    return values[id]
end

function UI.SetValue(id, value)

    local element = elements[id]

    if element and element.Set then
        pcall(function()
            element:Set(value)
        end)
    else
        values[id] = value
    end
end

-- ==========================================
-- SKEET MENU
-- ==========================================
-- The menu is skeet_lib (github.com/Bero667/skeet_lib). Matcha drops the
-- return value of a chunk, so the source and its baked fonts are stitched
-- together here and the library hands itself out as _G.SkeetLib.

local SKEET_BASE = "https://raw.githubusercontent.com/Bero667/skeet_lib/main/"

local function loadSkeet()

    local source = httpget(SKEET_BASE .. "src/skeet_lib.lua")
    local fonts = httpget(SKEET_BASE .. "fonts/skeet_fonts.lua")

    if type(source) ~= "string" or source == "" then
        error("skeet_lib: source download failed")
    end

    if type(fonts) ~= "string" or fonts == "" then
        error("skeet_lib: font download failed")
    end

    fonts = fonts:gsub("^%s*return%s+", "")

    local at = source:find("__FONTS__", 1, true)

    if not at then
        error("skeet_lib: font placeholder missing")
    end

    loadstring(source:sub(1, at - 1) .. fonts .. source:sub(at + 9))()

    return _G.SkeetLib
end

local Lib = loadSkeet()

if not Lib then
    error("skeet_lib did not load")
end

print("skeet_lib loaded")

local window = Lib:Window({
    Name = "Primal Evolved",
    Key = "Insert",
    Size = { 720, 580 },
    MinSize = { 600, 480 }
})

local espTab = window:Tab({ Name = "ESP" })
local creatureTab = window:Tab({ Name = "Creatures" })
local settingsTab = window:Tab({ Name = "Settings" })

-- ==========================================
-- WIDGET HELPERS
-- ==========================================

local function addToggle(group, id, name, default)

    local box = group:Checkbox({
        Name = name,
        Default = default == true,
        Callback = function(value)
            values[id] = value
        end
    })

    values[id] = default == true
    elements[id] = box

    return box
end

local function addSlider(group, id, name, min, max, default)

    local slider = group:Slider({
        Name = name,
        Min = min,
        Max = max,
        Step = 1,
        Default = default,
        Callback = function(value)
            values[id] = value
        end
    })

    values[id] = slider:Get()
    elements[id] = slider

    return slider
end

-- The game stores the name filter mode as 0 or 1, so the combo index is
-- stored one lower than the option it shows.
local function addMode(group, id, name, options, default)

    local combo = group:Combo({
        Name = name,
        Options = options,
        Default = default + 1,
        Callback = function()
            values[id] = (combo:GetIndex() or 1) - 1
        end
    })

    values[id] = default
    elements[id] = combo

    return combo
end

local function addText(group, id, name, placeholder, default)

    local box = group:Textbox({
        Name = name,
        Placeholder = placeholder,
        Default = default,
        Callback = function(value)
            values[id] = value
        end
    })

    values[id] = tostring(default or "")
    elements[id] = box

    return box
end

local function addColour(group, name, colour, apply)

    local row = group:Label(name)

    row:ColorPicker({
        Default = colour,
        Callback = function(c)
            apply(c)
        end
    })

    return row
end

local function addHotkey(group, id, name, default)

    local row = group:Label(name)

    local key = row:Hotkey({
        Default = default,
        Mode = 2
    })

    kbWidgets[id] = key

    return key
end

-- ==========================================
-- TAB: ESP
-- ==========================================

-- XP NOTES

local notes = espTab:Group({ Name = "XP NOTES", Grid = { 0, 12, 0, 12 } })

addToggle(notes, "lid_enabled", "Enable Notes ESP", savedValue("lid_enabled", true))
addHotkey(notes, "Notes", "Toggle Hotkey", savedValue("lid_kb", 0x70)) -- F1

addColour(notes, "Colour", colors.Notes, function(c)
    colors.Notes = c
end)

addToggle(notes, "lid_tracer", "Show Tracers", savedValue("lid_tracer", false))

addSlider(notes, "notes_range", "Max Distance", 100, 10000, savedValue("notes_range", 2500))
addSlider(notes, "notes_size", "Text Size", 10, 30, savedValue("notes_size", 14))

-- CONTAINERS

local containers = espTab:Group({ Name = "CONTAINERS", Grid = { 0, 12, 12, 12 } })

addToggle(containers, "container_enabled", "Enable Containers ESP", savedValue("container_enabled", true))
addHotkey(containers, "Containers", "Toggle Hotkey", savedValue("container_kb", 0x71)) -- F2

addColour(containers, "Colour", colors.Containers, function(c)
    colors.Containers = c
end)

addToggle(containers, "container_show_health", "Show Health", savedValue("container_show_health", true))
addToggle(containers, "container_only_destructible", "Hide Non-Destructible", savedValue("container_only_destructible", true))
addToggle(containers, "container_tracer", "Show Tracers", savedValue("container_tracer", false))

addSlider(containers, "container_range", "Max Distance", 100, 10000, savedValue("container_range", 2500))
addSlider(containers, "container_size", "Text Size", 10, 30, savedValue("container_size", 14))

-- TURRETS

local turrets = espTab:Group({ Name = "TURRETS", Grid = { 12, 12, 0, 12 } })

addToggle(turrets, "turret_enabled", "Enable Turret ESP", savedValue("turret_enabled", true))
addHotkey(turrets, "Turrets", "Toggle Hotkey", savedValue("turret_kb", 0x75)) -- F6

addColour(turrets, "Colour", colors.Turrets, function(c)
    colors.Turrets = c
end)

addToggle(turrets, "turret_show_health", "Show Health", savedValue("turret_show_health", true))
addToggle(turrets, "turret_tracer", "Show Tracers", savedValue("turret_tracer", false))

addSlider(turrets, "turret_range", "Max Distance", 100, 10000, savedValue("turret_range", 2500))
addSlider(turrets, "turret_size", "Text Size", 10, 30, savedValue("turret_size", 14))

-- SLEEPERS

local sleepers = espTab:Group({ Name = "SLEEPERS", Grid = { 12, 12, 12, 12 } })

addToggle(sleepers, "sleeper_enabled", "Enable Sleeper ESP", savedValue("sleeper_enabled", true))
addHotkey(sleepers, "Sleepers", "Toggle Hotkey", savedValue("sleeper_kb", 0x73)) -- F4

addColour(sleepers, "Colour", colors.Sleepers, function(c)
    colors.Sleepers = c
end)

addToggle(sleepers, "sleeper_tracer", "Show Tracers", savedValue("sleeper_tracer", false))

addSlider(sleepers, "sleeper_range", "Max Distance", 100, 10000, savedValue("sleeper_range", 2500))
addSlider(sleepers, "sleeper_size", "Text Size", 10, 30, savedValue("sleeper_size", 14))

-- ==========================================
-- TAB: CREATURES
-- ==========================================

local creatures = creatureTab:Group({ Name = "CREATURES", Grid = { 0, 12, 0, 14 } })

addToggle(creatures, "creature_enabled", "Enable Creature ESP", savedValue("creature_enabled", true))
addHotkey(creatures, "Creatures", "Toggle Hotkey", savedValue("creature_kb", 0x72)) -- F3

addToggle(creatures, "creature_show_name", "Show Name", savedValue("creature_show_name", true))
addColour(creatures, "Name Colour", creatureNameColor, function(c)
    creatureNameColor = c
end)

addToggle(creatures, "creature_show_distance", "Show Distance", savedValue("creature_show_distance", true))
addColour(creatures, "Distance Colour", creatureDistanceColor, function(c)
    creatureDistanceColor = c
end)

addToggle(creatures, "creature_tracer", "Show Tracers", savedValue("creature_tracer", false))
addColour(creatures, "Tracer Colour", colors.Creatures, function(c)
    colors.Creatures = c
end)

addSlider(creatures, "creature_range", "Max Distance", 100, 10000, savedValue("creature_range", 2500))
addSlider(creatures, "creature_size", "Text Size", 10, 30, savedValue("creature_size", 14))

-- FILTERS

local filters = creatureTab:Group({ Name = "FILTERS", Grid = { 12, 12, 0, 7 } })

addText(
    filters,
    "creature_filter",
    "Names (comma separated)",
    "rex, raptor",
    savedValue("creature_filter", "")
)

filters:Label("Part of a name works. Empty = no filter")

addMode(
    filters,
    "creature_filter_mode",
    "Name Filter Mode",
    { "Show only these", "Hide these" },
    savedValue("creature_filter_mode", 0)
)


-- ==========================================
-- TAB: SETTINGS
-- ==========================================

local settings = settingsTab:Group({ Name = "DISPLAY", Grid = { 0, 12, 0, 13 } })

addSlider(settings, "esp_fps", "Refresh Rate (FPS)", 1, 60, savedValue("esp_fps", 20))
addSlider(settings, "smooth_speed", "Smoothing", 1, 30, savedValue("smooth_speed", 8))
addSlider(settings, "scan_interval", "Scan Interval (Seconds)", 1, 30, savedValue("scan_interval", 5))

settings:Button({
    Name = "Refresh ESP",
    Callback = function()
        refreshRequested = true
    end
})

addToggle(settings, "refresh_key_on", "Refresh Keybind", savedValue("refresh_key_on", true))
addHotkey(settings, "Refresh", "Refresh Hotkey", savedValue("refresh_kb", 0x74)) -- F5

addToggle(settings, "panic_hide", "Panic (Hide All)", savedValue("panic_hide", false))
addHotkey(settings, "Panic", "Panic Hotkey", savedValue("panic_kb", 0x77)) -- F8

local limits = settingsTab:Group({ Name = "LIMITS", Grid = { 12, 12, 0, 13 } })

addSlider(limits, "max_notes", "Max XP Notes", 0, 500, savedValue("max_notes", 100))
addSlider(limits, "max_containers", "Max Containers", 0, 500, savedValue("max_containers", 100))
addSlider(limits, "max_turrets", "Max Turrets", 0, 500, savedValue("max_turrets", 100))
addSlider(limits, "max_creatures", "Max Creatures", 0, 500, savedValue("max_creatures", 60))
addSlider(limits, "max_sleepers", "Max Sleepers", 0, 500, savedValue("max_sleepers", 100))
addSlider(limits, "drawing_budget", "Drawing Budget (0 = off)", 0, 6000, savedValue("drawing_budget", 1200))


-- ==========================================
-- SETTING REFERENCES
-- ==========================================

local enabledKeys = {
    Notes = "lid_enabled",
    Containers = "container_enabled",
    Turrets = "turret_enabled",
    Creatures = "creature_enabled",
    Sleepers = "sleeper_enabled"
}

local tracerKeys = {
    Notes = "lid_tracer",
    Containers = "container_tracer",
    Turrets = "turret_tracer",
    Creatures = "creature_tracer",
    Sleepers = "sleeper_tracer"
}

local rangeKeys = {
    Notes = "notes_range",
    Containers = "container_range",
    Turrets = "turret_range",
    Creatures = "creature_range",
    Sleepers = "sleeper_range"
}

local sizeKeys = {
    Notes = "notes_size",
    Containers = "container_size",
    Turrets = "turret_size",
    Creatures = "creature_size",
    Sleepers = "sleeper_size"
}

local function getRange(category)
    return UI.GetValue(rangeKeys[category]) or 2500
end

local function getTextSize(category)
    return UI.GetValue(sizeKeys[category]) or 14
end

local function updateTrackLimits()

    MAX_TRACKED.Notes = UI.GetValue("max_notes") or 100
    MAX_TRACKED.Containers = UI.GetValue("max_containers") or 100
    MAX_TRACKED.Turrets = UI.GetValue("max_turrets") or 100
    MAX_TRACKED.Creatures = UI.GetValue("max_creatures") or 60
    MAX_TRACKED.Sleepers = UI.GetValue("max_sleepers") or 100

end

-- ==========================================
-- CLASS CHECKS
-- ==========================================
-- Matcha's IsA() ignores its argument and always returns true, so
-- every type test goes through ClassName instead.

local extraPartClasses = {
    UnionOperation = true,
    Seat = true,
    VehicleSeat = true,
    SpawnLocation = true,
    Skid = true,
    Platform = true,
    FlagStand = true
}

local function isPartObject(obj)

    if not obj then
        return false
    end

    local class = obj.ClassName

    if class == nil then
        return false
    end

    if extraPartClasses[class] then
        return true
    end

    return class:sub(-4) == "Part"
end

local function isModelObject(obj)
    return obj ~= nil and obj.ClassName == "Model"
end

local function isFolderObject(obj)
    return obj ~= nil and obj.ClassName == "Folder"
end

local function firstPartChild(obj)

    if not obj then
        return nil
    end

    local children = obj:GetChildren()

    for i = 1, #children do

        if isPartObject(children[i]) and children[i].Parent then
            return children[i]
        end
    end

    for i = 1, #children do

        local found = firstPartChild(children[i])

        if found then
            return found
        end
    end

    return nil
end

-- ==========================================
-- POSITION LOOKUP
-- ==========================================

local function findPositionPart(obj)

    if not obj or not obj.Parent then
        return nil
    end

    if isPartObject(obj) then
        return obj
    end

    -- SLEEPER POSITION

    if obj.Name:match("^Sleeper_") then

        local sleeperBox = obj:FindFirstChild("SleeperBox")

        if isPartObject(sleeperBox) then
            return sleeperBox
        end

        local figure = obj:FindFirstChild("Figure")

        if figure then

            local humanoidRoot = figure:FindFirstChild("HumanoidRootPart")

            if isPartObject(humanoidRoot) then
                return humanoidRoot
            end
        end
    end

    if not isModelObject(obj) then
        return firstPartChild(obj)
    end

    -- CREATURE HITBOX

    if obj.Parent.Name == "BadWaveCreatures" then

        local hitbox = obj:FindFirstChild("Hitbox", true)

        if isPartObject(hitbox) then
            return hitbox
        end
    end

    if isPartObject(obj.PrimaryPart) and obj.PrimaryPart.Parent then
        return obj.PrimaryPart
    end

    return firstPartChild(obj)
end

-- ==========================================
-- RESOURCE HEALTH (containers, turrets)
-- ==========================================
-- Container parts carry their own Health / MaxHealth attributes:
-- Vault 50000/50000, StorageBox 500/500, HeavyAutoTurret 20000/20000.

local function getResourceHealth(obj)

    local current = tonumber(obj:GetAttribute("Health"))

    if current == nil then
        return nil, nil
    end

    local maximum = tonumber(obj:GetAttribute("MaxHealth"))

    if maximum and maximum > 0 then
        return current, maximum
    end

    return current, nil
end

-- ==========================================
-- TURRET CLASSIFICATION
-- ==========================================
-- Turrets live in BadWaveContainers with the other build parts. This
-- build no longer tags them with TurretKind: the part is a plain Part
-- named like "HeavyAutoTurret" and holds an art Model called
-- "TurretArt" whose Kind attribute is Heavy, Auto or Rocket. Older
-- parts still carry TurretKind, so both tests are kept.

local function isTurretObject(obj)

    if obj:GetAttribute("TurretKind") ~= nil then
        return true
    end

    -- Current build: the turret is a Part named like "HeavyAutoTurret"
    -- and its art Model "TurretArt" carries Kind (Heavy, Auto, Rocket).
    if obj:FindFirstChild("TurretArt") then
        return true
    end

    return string.find(string.lower(obj.Name), "turret") ~= nil
end

-- Same priority the game's own TurretStatus.label uses: enabled
-- first, then the TurretState key.

local turretStateNames = {
    nopower = "no power",
    overlimit = "over limit",
    obstructed = "obstructed"
}

local function getTurretPowerTag(obj)

    if obj:GetAttribute("TurretEnabled") == false then
        return "off"
    end

    -- Newer build: power state is published as TurretPowered, and the
    -- reason key moved to TurretWarning.
    if obj:GetAttribute("TurretPowered") == false then
        return "no power"
    end

    local state = obj:GetAttribute("TurretState")

    if type(state) == "string" then
        return turretStateNames[state] or state
    end

    local warning = obj:GetAttribute("TurretWarning")

    if type(warning) == "string" and warning ~= "" then
        return warning
    end

    return nil
end

-- ==========================================
-- CREATURE FILTER
-- ==========================================

local filterCache = { raw = nil, names = {} }

local function getNameFilter()

    local raw = tostring(UI.GetValue("creature_filter") or "")

    if raw ~= filterCache.raw then

        filterCache.raw = raw

        local list = {}

        for token in raw:gmatch("[^,]+") do

            token = token:lower():match("^%s*(.-)%s*$")

            if token ~= "" then
                list[#list + 1] = token
            end
        end

        filterCache.names = list
    end

    return filterCache.names
end

local function creaturePasses(name)

    local names = getNameFilter()

    if #names == 0 then
        return true
    end

    local lowered = tostring(name):lower()
    local matched = false

    for _, wanted in ipairs(names) do

        if lowered:find(wanted, 1, true) then
            matched = true
            break
        end
    end

    local mode = UI.GetValue("creature_filter_mode") or 0

    if mode == 0 then
        return matched
    end

    return not matched
end

-- ==========================================
-- DRAWING BUDGET
-- ==========================================
-- Every Text and Line is one Drawing. A single creature row is five
-- Texts, so a high track limit can create thousands of Drawings and
-- stall the frame. The budget caps how many may exist at once; objects
-- past the cap simply stay hidden. 0 disables the cap.

local drawingBudget = 0
local drawingCount = 0

local function canCreateDrawings(count)

    if drawingBudget <= 0 then
        return true
    end

    return drawingCount + count <= drawingBudget
end

local function releaseDrawing(drawing)

    if not drawing then
        return
    end

    drawing:Remove()
    drawingCount = math.max(0, drawingCount - 1)
end

local function createText(centered)

    if not canCreateDrawings(1) then
        return nil
    end

    local drawing = Drawing.new("Text")

    drawing.Center = centered
    drawing.Outline = true
    drawing.Size = 14
    drawing.Visible = false

    drawingCount = drawingCount + 1

    return drawing
end

local function createLine()

    if not canCreateDrawings(1) then
        return nil
    end

    local line = Drawing.new("Line")

    line.Thickness = 1
    line.Visible = false

    drawingCount = drawingCount + 1

    return line
end

local function ensureText(data, category)

    if category == "Creatures" then

        if not data.NameText then

            -- The name and distance Texts appear together or not at
            -- all, so a failed budget check never leaves a half-built
            -- row behind.
            if not canCreateDrawings(2) then
                return false
            end

            data.NameText = createText(false)
            data.DistanceText = createText(false)
        end

    elseif not data.Text then

        data.Text = createText(true)

        if not data.Text then
            return false
        end
    end

    return true
end

local function ensureLine(data)

    if not data.Line then
        data.Line = createLine()
    end

    return data.Line ~= nil
end

-- A Drawing property write is the expensive part of a render tick, so
-- every write below goes through a cached check: the value is written
-- only when it actually differs from what was written last time. An
-- object that stays hidden therefore costs a few comparisons, not seven
-- property writes, on every tick.
local function setVisible(data, key, drawing, visible)

    if not drawing then
        return
    end

    if visible then
        data.Hidden = false
    end

    if data[key] == visible then
        return
    end

    data[key] = visible
    drawing.Visible = visible
end

local function hideData(data)

    -- Already hidden: nothing to write.
    if data.Hidden then
        return
    end

    data.Hidden = true

    setVisible(data, "TextShown", data.Text, false)
    setVisible(data, "NameShown", data.NameText, false)
    setVisible(data, "DistShown", data.DistanceText, false)
    setVisible(data, "LineShown", data.Line, false)
end

-- ==========================================
-- READABLE NAMES
-- ==========================================
-- The game masks some names with '#' (e.g. "#######"), so a masked
-- Title falls back to the object name, which is always readable.

local function isMaskedText(value)

    if type(value) ~= "string" then
        return false
    end

    local text = value:match("^%s*(.-)%s*$")

    if text == "" then
        return false
    end

    local hashes = 0

    for i = 1, #text do
        if text:sub(i, i) == "#" then
            hashes = hashes + 1
        end
    end

    return hashes > 0 and (hashes / #text) >= 0.6
end

local function getReadableName(obj)

    local title = obj:GetAttribute("Title")

    if type(title) == "string" and not isMaskedText(title) then
        return title
    end

    return obj.Name
end

-- The game's wild nameplate reads DisplayName too, which is prettier than
-- the model name ("Alpha Raptor" instead of "Raptor").
local function getCreatureName(model)

    local name = model:GetAttribute("DisplayName")

    if type(name) == "string" and name ~= "" and not isMaskedText(name) then
        return name
    end

    return model.Name
end

-- A sleeping body is only named "Sleeper_<userId>"; who it belongs to
-- lives on the game's own nameplate, a BillboardGui under the body's
-- SleeperBox part that reads "Sleeping (ACE)".

local function sleeperNameFromText(text)

    if type(text) ~= "string" then
        return nil
    end

    local name = text:match("^%s*Sleeping%s*%((.-)%)%s*$") or text
    name = name:match("^%s*(.-)%s*$")

    if name == "" or isMaskedText(name) then
        return nil
    end

    return name
end

local function getSleeperName(model)

    local box = model:FindFirstChild("SleeperBox")

    if not isPartObject(box) then
        return nil
    end

    local name = sleeperNameFromText(box:GetAttribute("BodyOf"))
        or sleeperNameFromText(box:GetAttribute("Title"))

    if name then
        return name
    end

    local plate = box:FindFirstChild("SleeperName")

    if not plate then
        return nil
    end

    for _, label in ipairs(plate:GetDescendants()) do

        if label.ClassName == "TextLabel" then

            name = sleeperNameFromText(label.Text)

            if name then
                return name
            end
        end
    end

    return nil
end

-- ==========================================
-- ADD / REMOVE OBJECTS
-- ==========================================

local function addObject(obj, category, knownPart)

    if not alive then
        return
    end

    if not obj or not obj.Parent then
        return
    end

    if tracked[category][obj] then
        return
    end

    if trackedCount[category] >= MAX_TRACKED[category] then
        return
    end

    local part = knownPart or findPositionPart(obj)

    if not part then
        return
    end

    local data = {
        Part = part,
        Position = nil,
        Slot = nextSlot(),
        Label = obj.Name
    }

    if category == "Containers" or category == "Turrets" then
        -- Title is the readable name, e.g. "Heavy Auto Turret".
        data.Label = getReadableName(obj)
    end

    -- Current build gives turrets no Title, so the art Kind (Heavy, Auto,
    -- Rocket) is used to build a readable name.
    if category == "Turrets" and data.Label == obj.Name then

        local art = obj:FindFirstChild("TurretArt")
        local kind = art and art:GetAttribute("Kind")

        if type(kind) == "string" and kind ~= "" then
            data.Label = kind .. " Turret"
        end
    end

    if category == "Sleepers" then
        data.SleeperName = getSleeperName(obj)
    end

    if category == "Creatures" then
        -- DisplayName is what the game's own wild nameplate shows.
        data.Label = getCreatureName(obj)
    end

    tracked[category][obj] = data
    trackedCount[category] = trackedCount[category] + 1
end

local function removeObject(obj, category)

    local data = tracked[category][obj]

    if not data then
        return
    end

    hideData(data)

    releaseDrawing(data.Text)

    releaseDrawing(data.NameText)
    releaseDrawing(data.DistanceText)

    releaseDrawing(data.Line)

    tracked[category][obj] = nil
    trackedCount[category] = math.max(0, trackedCount[category] - 1)
end

local function clearAll()

    for category, bucket in pairs(tracked) do

        local objects = {}

        for obj in pairs(bucket) do
            objects[#objects + 1] = obj
        end

        for _, obj in ipairs(objects) do
            removeObject(obj, category)
        end
    end
end

-- ==========================================
-- SCANNING
-- ==========================================
-- Candidates in range are collected first, then added nearest
-- first, so the track limit is filled with the CLOSEST objects.

local function addNearest(category, candidates)

    table.sort(candidates, function(a, b)
        return a.d < b.d
    end)

    for _, candidate in ipairs(candidates) do

        if trackedCount[category] >= MAX_TRACKED[category] then
            break
        end

        addObject(candidate.obj, category, candidate.part)
    end
end

local function scanTree(folder, category, root, notesOnly, filterFn)

    if not folder or not root or not root.Parent then
        return
    end

    if trackedCount[category] >= MAX_TRACKED[category] then
        return
    end

    local rootPosition = root.Position
    local range = getRange(category)
    local rangeSquared = range * range

    local candidates = {}
    local stack = {}

    for _, child in ipairs(folder:GetChildren()) do
        stack[#stack + 1] = child
    end

    local checked = 0

    while #stack > 0 do

        if not alive then
            return
        end

        local obj = stack[#stack]
        stack[#stack] = nil

        if obj and obj.Parent then

            if notesOnly then

                if isPartObject(obj)
                    and obj.Name == "Lid"
                    and not tracked.Notes[obj] then

                    local offset = rootPosition - obj.Position
                    local d = offset:Dot(offset)

                    if d <= rangeSquared then
                        candidates[#candidates + 1] =
                            { obj = obj, part = obj, d = d }
                    end
                end

                for _, child in ipairs(obj:GetChildren()) do
                    stack[#stack + 1] = child
                end

            else

                if (isModelObject(obj) or isPartObject(obj))
                    and not tracked[category][obj]
                    and (not filterFn or filterFn(obj)) then

                    local part

                    if isModelObject(obj) then
                        part = findPositionPart(obj)
                    else
                        part = obj
                    end

                    if part and part.Parent then

                        local offset = rootPosition - part.Position
                        local d = offset:Dot(offset)

                        if d <= rangeSquared then
                            candidates[#candidates + 1] =
                                { obj = obj, part = part, d = d }
                        end
                    end
                end

                if isFolderObject(obj) then

                    for _, child in ipairs(obj:GetChildren()) do
                        stack[#stack + 1] = child
                    end
                end
            end
        end

        checked = checked + 1

        if checked >= SCAN_BATCH_SIZE then
            checked = 0
            task.wait()
        end
    end

    addNearest(category, candidates)
end

-- Creatures and Sleepers share one scanner (flat folder of models).

local function scanModels(folderName, category, root, namePattern, filterFn)

    local folder = workspace:FindFirstChild(folderName)

    if not folder or not root or not root.Parent then
        return
    end

    if trackedCount[category] >= MAX_TRACKED[category] then
        return
    end

    local rootPosition = root.Position
    local range = getRange(category)
    local rangeSquared = range * range

    local candidates = {}

    for _, model in ipairs(folder:GetChildren()) do

        if isModelObject(model)
            and not tracked[category][model]
            and (not namePattern or model.Name:match(namePattern))
            and (not filterFn or filterFn(model)) then

            local part = findPositionPart(model)

            if part and part.Parent then

                local offset = rootPosition - part.Position
                local d = offset:Dot(offset)

                if d <= rangeSquared then
                    candidates[#candidates + 1] =
                        { obj = model, part = part, d = d }
                end
            end
        end
    end

    addNearest(category, candidates)
end

local function scanAll()

    if scanBusy then
        return
    end

    updateTrackLimits()

    scanBusy = true

    local success, err = pcall(function()

        local character = LocalPlayer.Character
        local root = character and character:FindFirstChild("HumanoidRootPart")

        if not root then
            return
        end

        if UI.GetValue("lid_enabled") ~= false then
            local expansion = workspace:FindFirstChild("ExpansionPOI")
            scanTree(
                expansion and expansion:FindFirstChild("Notes"),
                "Notes",
                root,
                true
            )
        end

        local containerFolder = workspace:FindFirstChild("BadWaveContainers")

        local onlyDestructible = UI.GetValue("container_only_destructible") ~= false

        if UI.GetValue("container_enabled") ~= false then
            scanTree(
                containerFolder,
                "Containers",
                root,
                false,
                function(obj)

                    if isTurretObject(obj) then
                        return false
                    end

                    if onlyDestructible then

                        local health = tonumber(obj:GetAttribute("Health"))

                        -- The game no longer publishes Health for every
                        -- build part: most parts now report no attributes
                        -- at all. Hide only a part that reports attributes
                        -- and has no Health, so unknown parts stay visible.
                        if health == nil and #obj:GetAttributes() > 0 then
                            return false
                        end
                    end

                    return true
                end
            )
        end

        if UI.GetValue("turret_enabled") ~= false then
            -- Turrets live in the same folder as the containers.
            scanTree(
                containerFolder,
                "Turrets",
                root,
                false,
                isTurretObject
            )
        end

        if UI.GetValue("creature_enabled") ~= false then
            scanModels(
                "BadWaveCreatures",
                "Creatures",
                root,
                nil,
                function(model)
                    return creaturePasses(model.Name)
                end
            )
        end

        if UI.GetValue("sleeper_enabled") ~= false then
            scanModels("BadWaveSleepers", "Sleepers", root, "^Sleeper_")
        end
    end)

    if not success then
        warn("ESP scan error:", err)
    end

    scanBusy = false
end

-- ==========================================
-- KEYBINDS -> FLIP THE CHECKBOX
-- ==========================================
-- The menu keybind widget is only a key picker. We read the key
-- you chose (kb:Get()) and watch it with iskeypressed.

local nameToVK = {
    MouseButton1 = 0x01, MouseButton2 = 0x02, MouseButton3 = 0x04,
    Backspace = 0x08, Tab = 0x09, Return = 0x0D, Escape = 0x1B,
    Space = 0x20, PageUp = 0x21, PageDown = 0x22, End = 0x23,
    Home = 0x24, Left = 0x25, Up = 0x26, Right = 0x27, Down = 0x28,
    Insert = 0x2D, Delete = 0x2E,
    LeftShift = 0xA0, RightShift = 0xA1,
    LeftControl = 0xA2, RightControl = 0xA3,
    LeftAlt = 0xA4, RightAlt = 0xA5,
    Zero = 0x30, One = 0x31, Two = 0x32, Three = 0x33, Four = 0x34,
    Five = 0x35, Six = 0x36, Seven = 0x37, Eight = 0x38, Nine = 0x39
}

local function toVK(key)

    if key == nil then
        return 0
    end

    if type(key) == "number" then
        return key
    end

    local ok, name = pcall(function()
        return key.Name
    end)

    if not ok or type(name) ~= "string" then
        name = tostring(key):match("([^%.]+)$") or ""
    end

    if nameToVK[name] then
        return nameToVK[name]
    end

    if #name == 1 and name:match("%a") then
        return string.byte(name:upper())
    end

    local fn = name:match("^F(%d+)$")

    if fn and tonumber(fn) >= 1 and tonumber(fn) <= 12 then
        return 0x6F + tonumber(fn)
    end

    return 0
end

local hotkeyActions = {}

for category, id in pairs(enabledKeys) do

    hotkeyActions[category] = function()
        UI.SetValue(id, not UI.GetValue(id))
    end
end

hotkeyActions.Refresh = function()

    if UI.GetValue("refresh_key_on") ~= false then
        refreshRequested = true
    end
end

hotkeyActions.Panic = function()
    UI.SetValue("panic_hide", not UI.GetValue("panic_hide"))
end

task.spawn(function()

    local wasDown = {}
    local lastVK = {}

    while alive do

        for name, action in pairs(hotkeyActions) do

            local kb = kbWidgets[name]
            local vk = 0

            if kb then

                local ok, key = pcall(function()
                    return kb:Get()
                end)

                if ok then
                    vk = toVK(key)
                end
            end

            if lastVK[name] ~= vk then

                lastVK[name] = vk
                print("ESP keybind", name, "-> VK", vk)
            end

            -- a key being typed into the menu must not fire an ESP keybind
            local capturing = Lib.Capturing == true

            if vk ~= 0 and not capturing then

                local ok, down = pcall(iskeypressed, vk)
                down = ok and down == true

                if down and not wasDown[name] then
                    action()
                end

                wasDown[name] = down

            else

                wasDown[name] = false
            end
        end

        task.wait(0.03)
    end
end)

-- ==========================================
-- SETTINGS SAVER
-- ==========================================
-- Values are read back twice a second and written only when something
-- changed, so normal dragging does not spam the disk. Widgets on a page
-- that is not built yet return nil and are simply skipped.

local savedIds = {
    "lid_enabled", "lid_tracer", "notes_range", "notes_size",
    "container_enabled", "container_show_health",
    "container_only_destructible", "container_tracer",
    "container_range", "container_size",
    "turret_enabled", "turret_show_health", "turret_tracer",
    "turret_range", "turret_size",
    "sleeper_enabled", "sleeper_tracer",
    "sleeper_range", "sleeper_size",
    "creature_enabled", "creature_show_name", "creature_show_distance",
    "creature_tracer", "creature_range", "creature_size",
    "creature_filter", "creature_filter_mode",
    "esp_fps", "smooth_speed", "scan_interval", "refresh_key_on",
    "panic_hide", "max_notes", "max_containers", "max_turrets",
    "max_creatures", "max_sleepers", "drawing_budget"
}

local colourGetters = {
    lid_color = function() return colors.Notes end,
    container_color = function() return colors.Containers end,
    turret_color = function() return colors.Turrets end,
    sleeper_color = function() return colors.Sleepers end,
    creature_name_color = function() return creatureNameColor end,
    creature_distance_color = function() return creatureDistanceColor end,
    creature_color = function() return colors.Creatures end
}

-- Keys left behind by older versions (or by features since removed) would
-- otherwise be written back to the file forever, so drop them here.
do
    local known = {}

    for _, id in ipairs(savedIds) do
        known[id] = true
    end

    for id in pairs(colourGetters) do
        known[id] = true
    end

    local removed = false

    for key in pairs(savedSettings) do

        if not known[key] and not key:match("^kb_") then
            savedSettings[key] = nil
            removed = true
        end
    end

    if removed then
        saveSettings()
    end
end

task.spawn(function()

    while alive do

        task.wait(2)

        local changed = false

        for _, id in ipairs(savedIds) do

            -- Only ids whose widget has actually been built: a section on
            -- a never-opened page returns nothing useful and would
            -- overwrite the saved value with a default.
            local ok, value = false, nil

            if builtSettings[id] then
                ok, value = pcall(function()
                    return UI.GetValue(id)
                end)
            end

            if ok and value ~= nil and savedSettings[id] ~= value then
                savedSettings[id] = value
                changed = true
            end
        end

        for id, getter in pairs(colourGetters) do

            local colour = getter()

            if colour then

                local stored = savedSettings[id]

                if type(stored) ~= "table"
                    or stored[1] ~= colour.R
                    or stored[2] ~= colour.G
                    or stored[3] ~= colour.B then

                    savedSettings[id] = { colour.R, colour.G, colour.B, 1 }
                    changed = true
                end
            end
        end

        for name, widget in pairs(kbWidgets) do

            -- GetKey() can still be nil right after a rebuild; converting
            -- inside the pcall keeps one bad widget from killing the loop.
            local ok, vk = pcall(function()
                return toVK(widget:Get())
            end)

            if ok and vk and savedSettings["kb_" .. name] ~= vk then
                savedSettings["kb_" .. name] = vk
                changed = true
            end
        end

        if changed then
            saveSettings()
        end
    end
end)

-- ==========================================
-- BACKGROUND SCAN
-- ==========================================
-- Remembers when the last scan STARTED and compares it with the
-- live slider value every tick, so slider changes apply at once.

task.spawn(function()

    local lastScanStart = nil

    while alive do

        if refreshRequested then

            refreshRequested = false
            clearAll()
            lastScanStart = nil
        end

        local interval = UI.GetValue("scan_interval") or 5
        interval = math.clamp(interval, 1, 30)

        local now = os.clock()

        if not scanBusy
            and (lastScanStart == nil
                or (now - lastScanStart) >= interval) then

            lastScanStart = now
            scanAll()
        end

        task.wait(0.05)
    end
end)

-- ==========================================
-- CLEANUP LOOP
-- ==========================================
-- Drops destroyed objects AND objects that are now far out of
-- range, so old objects never hog the track limit.

task.spawn(function()

    while alive do

        local character = LocalPlayer.Character
        local root = character and character:FindFirstChild("HumanoidRootPart")
        local rootPosition = root and root.Position

        for category, bucket in pairs(tracked) do

            local removeList = {}
            local pruneRange = getRange(category) * PRUNE_MARGIN
            local pruneSquared = pruneRange * pruneRange

            for obj, data in pairs(bucket) do

                if not obj.Parent then

                    removeList[#removeList + 1] = obj

                elseif category == "Creatures"
                    and not creaturePasses(data.Label) then

                    removeList[#removeList + 1] = obj

                elseif data.Part and not data.Part.Parent then

                    data.Part = nil

                elseif rootPosition and data.Part then

                    local offset = rootPosition - data.Part.Position

                    if offset:Dot(offset) > pruneSquared then
                        removeList[#removeList + 1] = obj
                    end
                end
            end

            for _, obj in ipairs(removeList) do
                removeObject(obj, category)
            end
        end

        task.wait(3)
    end
end)

-- ==========================================
-- CREATURE LABEL LAYOUT
-- ==========================================
-- The non-distance pieces are packed into one centred line. Their
-- strings, widths and offsets only depend on the text, the size and
-- the visible fields, so they are built once per change and reused
-- while the target moves. Distance changes constantly and is laid out
-- separately in the render loop, so it never forces a rebuild here.

local function buildCreatureLayout(data, textSize)

    local name = tostring(data.Label or "Creature")

    data.NameText.Text = name
    data.NameText.Size = textSize

    return {
        size = textSize,
        label = data.Label,
        staticWidth = math.max(#name * textSize * 0.55, textSize)
    }
end

-- ==========================================
-- RENDER
-- ==========================================

local accumulator = 0
local renderTick = 0

local function renderFrame(dt)

    local selectedFPS = UI.GetValue("esp_fps") or 20
    selectedFPS = math.clamp(selectedFPS, 1, 60)

    accumulator = accumulator + dt

    if accumulator < 1 / selectedFPS then
        return
    end

    local elapsed = accumulator
    accumulator = 0
    renderTick = renderTick + 1

    -- A Parent read costs ~24 us and only changes when the game removes
    -- something, so it runs every 10th render. The cleanup loop still
    -- drops destroyed objects every 3 s.
    local verifyParents = (renderTick % 10) == 0
    local verifySlot = renderTick % 10
    local stickySlot = renderTick % 4
    local refreshSlot = renderTick % SLOT_COUNT


    -- PANIC: hide every label and tracer at once without touching the
    -- category toggles, so pressing the key again brings everything back.
    if UI.GetValue("panic_hide") == true then

        for _, bucket in pairs(tracked) do
            for _, data in pairs(bucket) do
                hideData(data)
            end
        end

        return
    end

    local camera = workspace.CurrentCamera
    local character = LocalPlayer.Character
    local root = character and character:FindFirstChild("HumanoidRootPart")

    if not camera or not root then
        return
    end

    local rootPosition = root.Position
    -- Split into components once so the per-object distance never has to
    -- build a Vector3 just to dot it with itself.
    local rootX, rootY, rootZ = rootPosition.X, rootPosition.Y, rootPosition.Z
    local viewport = camera.ViewportSize

    local tracerOrigin = Vector2.new(viewport.X / 2, viewport.Y)

    local smoothSpeed = UI.GetValue("smooth_speed") or 8
    local alpha = 1 - math.exp(-smoothSpeed * elapsed)
    local now = os.clock()

    -- Read UI controls once per render tick, not once for every tracked creature.
    local creatureEnabled = UI.GetValue("creature_enabled") ~= false
    local showCreatureName = UI.GetValue("creature_show_name") ~= false
    local showCreatureDistance = UI.GetValue("creature_show_distance") ~= false
    local creatureTracer = UI.GetValue("creature_tracer") ~= false
    local showContainerHealth = UI.GetValue("container_show_health") ~= false
    local showTurretHealth = UI.GetValue("turret_show_health") ~= false
    -- The Limits page is built on demand, so this reads nil until it has
    -- been opened once; fall back to the same default the slider shows.
    drawingBudget = UI.GetValue("drawing_budget") or 1200

    local objIndex = 0

    for category, bucket in pairs(tracked) do

        local enabled
        local tracer

        if category == "Creatures" then
            enabled = creatureEnabled
            tracer = creatureTracer
        else
            enabled = UI.GetValue(enabledKeys[category])
            tracer = UI.GetValue(tracerKeys[category])
        end
        local range = getRange(category)
        local rangeSquared = range * range
        local color = colors[category]
        local textSize = getTextSize(category)
        -- every ESP label is always on now (the Show Text toggles are gone)
        local showCategoryText = category ~= "Creatures"

        for obj, data in pairs(bucket) do

            objIndex = objIndex + 1

            if not enabled then
                hideData(data)
                continue
            end

            -- A hidden object only needs a position read to find out that
            -- it came back. Checking each one on three ticks out of four
            -- is invisible (50 ms at 60 fps) and skips three quarters of
            -- its ~35 us position reads while it stays off screen or far.
            if data.Hidden and (objIndex % 4) ~= stickySlot then
                continue
            end

            -- A Parent read costs ~24 us. Every object used to pay for it
            -- on the same tick; now each object pays it on one tick in ten,
            -- which costs the same overall and removes the spike.
            local checkParents =
                verifyParents and (objIndex % 10) == verifySlot

            if checkParents and not obj.Parent then
                hideData(data)
                continue
            end

            local part = data.Part

            if not part or (checkParents and not part.Parent) then

                data.Part = findPositionPart(obj)
                part = data.Part
            end

            if not part then
                hideData(data)
                continue
            end

            local position = part.Position
            local dxWorld = position.X - rootX
            local dyWorld = position.Y - rootY
            local dzWorld = position.Z - rootZ
            local distanceSquared = dxWorld * dxWorld
                + dyWorld * dyWorld
                + dzWorld * dzWorld

            if distanceSquared > rangeSquared then
                hideData(data)
                continue
            end

            local distance = math.sqrt(distanceSquared)

            -- One pcall per object was a measurable cost. renderFrame is
            -- itself wrapped in a pcall by the connection handler.
            local screenPos, onScreen = WorldToScreen(position)

            if not screenPos or not onScreen then

                hideData(data)
                data.Position = nil

                continue
            end

            local target = screenPos

            if data.Position then

                local dx = target.X - data.Position.X
                local dy = target.Y - data.Position.Y

                -- Sub-pixel moves are invisible but still cost a write,
                -- and skipping them lets the cached position settle so a
                -- stationary object writes nothing at all.
                if dx * dx + dy * dy > 0.25 then

                    data.Position = Vector2.new(
                        data.Position.X + dx * alpha,
                        data.Position.Y + dy * alpha
                    )
                end

            else
                data.Position = target
            end

            -- ======================================
            -- CREATURE LABELS
            -- ======================================

            if category == "Creatures" then

                if not ensureText(data, category) then
                    hideData(data)
                    continue
                end

                local layout = data.Layout

                -- Only the name and its width live in the layout; distance
                -- is laid out below and changes on its own.
                if not layout
                    or layout.size ~= textSize
                    or layout.label ~= data.Label then

                    layout = buildCreatureLayout(data, textSize)
                    data.Layout = layout
                end

                local nameText = data.NameText
                local distanceText = data.DistanceText

                if data.LastNameColor ~= creatureNameColor then
                    data.LastNameColor = creatureNameColor
                    nameText.Color = creatureNameColor
                end

                if data.LastDistanceColor ~= creatureDistanceColor then
                    data.LastDistanceColor = creatureDistanceColor
                    distanceText.Color = creatureDistanceColor
                end

                -- Distance only touches its own Text, so it is cheap to
                -- rebuild every frame and cannot invalidate the layout.
                local gap = textSize * 0.35
                local distanceM = math.floor(distance)
                local distanceLabel = data.LastDistanceLabel

                -- The label only changes when the whole metre changes, so
                -- the concat is skipped on most ticks.
                if distanceLabel == nil or data.LastDistanceM ~= distanceM then
                    distanceLabel = "[" .. distanceM .. "m]"
                    data.LastDistanceM = distanceM
                    data.LastDistanceLabel = distanceLabel
                end

                local distanceWidth = 0

                if showCreatureDistance then

                    distanceWidth = math.max(#distanceLabel * textSize * 0.55, textSize)

                    if data.WrittenDistanceLabel ~= distanceLabel
                        or data.WrittenDistanceSize ~= textSize then

                        distanceText.Text = distanceLabel
                        distanceText.Size = textSize
                        data.WrittenDistanceLabel = distanceLabel
                        data.WrittenDistanceSize = textSize
                    end
                end

                local distanceX = layout.staticWidth
                local totalWidth = layout.staticWidth + distanceWidth

                if showCreatureDistance then
                    distanceX = distanceX + gap
                    totalWidth = totalWidth + gap
                end

                local originX = data.Position.X - totalWidth / 2
                local y = data.Position.Y

                setVisible(data, "NameShown", nameText, showCreatureName)
                setVisible(data, "DistShown", distanceText, showCreatureDistance)

                -- Both texts follow the same smoothed position, so a
                -- stationary target writes none.
                if data.LastPX ~= data.Position.X
                    or data.LastPY ~= y
                    or data.LastTotalWidth ~= totalWidth
                    or data.LastLayout ~= layout then

                    data.LastPX = data.Position.X
                    data.LastPY = y
                    data.LastTotalWidth = totalWidth
                    data.LastLayout = layout

                    if showCreatureName then
                        nameText.Position = Vector2.new(originX, y)
                    end

                    if showCreatureDistance then
                        distanceText.Position = Vector2.new(originX + distanceX, y)
                    end
                end

            -- ======================================
            -- NORMAL LABELS
            -- ======================================

            else

                if not ensureText(data, category) then
                    hideData(data)
                    continue
                end

                local text = data.Text
                local label

                local showHealth = false

                if category == "Containers" then
                    showHealth = showContainerHealth
                elseif category == "Turrets" then
                    showHealth = showTurretHealth
                end

                local healthLabel = ""

                local turretLabel = ""

                if category == "Turrets" then

                    if now >= (data.NextPowerUpdate or 0)
                        and data.Slot == refreshSlot then

                        data.PowerTag = getTurretPowerTag(obj)
                        data.NextPowerUpdate = now + 0.5
                    end

                    if data.PowerTag then
                        turretLabel = " [" .. data.PowerTag .. "]"
                    end
                end

                if showHealth then

                    -- Two ~0.4 ms attribute reads, so every two seconds
                    -- instead of twice a second.
                    if now >= (data.NextHealthUpdate or 0)
                        and data.Slot == refreshSlot then

                        data.HealthCurrent, data.HealthMax = getResourceHealth(obj)
                        data.NextHealthUpdate = now + 2
                    end

                    local hpText = nil

                    if data.HealthCurrent and data.HealthMax then

                        hpText = string.format(
                            "%d/%d",
                            math.floor(data.HealthCurrent),
                            math.floor(data.HealthMax)
                        )

                    elseif data.HealthCurrent then

                        hpText = tostring(math.floor(data.HealthCurrent))
                    end

                    if hpText then
                        healthLabel = " [HP " .. hpText .. "]"
                    end
                end

                local meters = math.floor(distance)

                -- Rebuild the string only when a piece of it changed; a
                -- stationary container used to rebuild it every tick.
                if data.LastMeters ~= meters
                    or data.LastHealthText ~= healthLabel
                    or data.LastTurretText ~= turretLabel then

                    data.LastMeters = meters
                    data.LastHealthText = healthLabel
                    data.LastTurretText = turretLabel

                    if category == "Notes" then
                        label = "XP Node [" .. meters .. "m]"

                    elseif category == "Sleepers" then
                        label = (data.SleeperName or "Sleeper")
                            .. " [" .. meters .. "m]"

                    else
                        label = data.Label
                            .. " [" .. meters .. "m]"
                            .. healthLabel
                            .. turretLabel
                    end

                    if data.LastLabel ~= label then

                        text.Text = label
                        data.LastLabel = label
                    end
                end

                if data.LastSize ~= textSize then

                    text.Size = textSize
                    data.LastSize = textSize
                end

                if data.LastPX ~= data.Position.X
                    or data.LastPY ~= data.Position.Y then

                    data.LastPX = data.Position.X
                    data.LastPY = data.Position.Y
                    text.Position = data.Position
                end

                if data.LastColor ~= color then
                    data.LastColor = color
                    text.Color = color
                end

                setVisible(data, "TextShown", text, showCategoryText)
            end

            -- ======================================
            -- TRACERS
            -- ======================================

            if tracer and ensureLine(data) then

                local line = data.Line

                if data.LastLineFromX ~= tracerOrigin.X
                    or data.LastLineFromY ~= tracerOrigin.Y then

                    data.LastLineFromX = tracerOrigin.X
                    data.LastLineFromY = tracerOrigin.Y
                    line.From = tracerOrigin
                end

                if data.LastLineTo ~= data.Position then
                    data.LastLineTo = data.Position
                    line.To = data.Position
                end

                if data.LastLineColor ~= color then
                    data.LastLineColor = color
                    line.Color = color
                end

                setVisible(data, "LineShown", line, true)

            else

                setVisible(data, "LineShown", data.Line, false)
            end
        end
    end
end

local lastRenderWarn = 0

local renderConnection = RunService.RenderStepped:Connect(function(dt)

    if not alive then
        return
    end

    -- One bad object must not kill all drawing.
    local ok, err = pcall(renderFrame, dt)

    if not ok and (os.clock() - lastRenderWarn) > 5 then

        lastRenderWarn = os.clock()
        warn("ESP render error:", err)
    end
end)

-- ==========================================
-- START THE MENU
-- ==========================================
-- skeet_lib builds the widgets without drawing them. Init() starts its own
-- render loop, which paints the window, the tabs and the notifications.

Lib:Init()

print("menu drawing")

-- ==========================================
-- CLEANUP HOOK (used by the next re-run)
-- ==========================================

local function cleanup()

    alive = false

    pcall(function()
        renderConnection:Disconnect()
    end)

    pcall(clearAll)

    pcall(function()
        if Lib and Lib.Unload then
            Lib:Unload()
        end
    end)
end

if type(_G) == "table" then
    _G.PrimalESP_Cleanup = cleanup
end

print("menu built")

pcall(function()
    Lib:Notify("Primal Evolved ESP loaded", 4)
end)

print("loaded successfully!")
