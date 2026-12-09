-- ==========================================================
-- Primal Evolved ESP (Matcha)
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
local creatureLevelColor = Color3.fromRGB(0, 255, 100)
local creatureDistanceColor = Color3.fromRGB(255, 80, 80)
local creatureMaleColor = Color3.fromRGB(80, 160, 255)
local creatureFemaleColor = Color3.fromRGB(255, 105, 180)
local creatureTorporColor = Color3.fromRGB(190, 100, 255)
local creatureGenderDefaultColor = Color3.fromRGB(220, 220, 220)

local kbWidgets = {}

local scanBusy = false
local refreshRequested = false

-- ==========================================
-- MATCHA MENU
-- ==========================================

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
        { "creature_level_color", function(c) creatureLevelColor = c end },
        { "creature_torpor_color", function(c) creatureTorporColor = c end },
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

UI.AddTab("Primal Evolved", function(tab)

    -- ======================================
    -- LEFT COLUMN: simple ESPs
    -- ======================================

    -- XP NOTES

    local notes = tab:Section("XP NOTES", "Left")

    notes:Toggle("lid_enabled", "Enable Notes ESP", savedValue("lid_enabled", true))
    kbWidgets.Notes = notes:Keybind("lid_kb", savedValue("lid_kb", 0x70), "toggle") -- F1

    notes:Toggle("notes_text", "Show Text", savedValue("notes_text", true))
    local lid_colorR, lid_colorG, lid_colorB, lid_colorA = savedColour("lid_color", 1, 1, 1, 1)
    notes:ColorPicker("lid_color", lid_colorR, lid_colorG, lid_colorB, lid_colorA, function(c)
        colors.Notes = c
    end)

    notes:Toggle("lid_tracer", "Show Tracers", savedValue("lid_tracer", false))

    notes:SliderInt("notes_range", "Max Distance", 100, 10000, savedValue("notes_range", 2500))
    notes:SliderInt("notes_size", "Text Size", 10, 30, savedValue("notes_size", 14))

    -- CONTAINERS

    local containers = tab:Section("CONTAINERS", "Left")

    containers:Toggle("container_enabled", "Enable Containers ESP", savedValue("container_enabled", true))
    kbWidgets.Containers = containers:Keybind("container_kb", savedValue("container_kb", 0x71), "toggle") -- F2

    containers:Toggle("container_text", "Show Text", savedValue("container_text", true))
    local container_colorR, container_colorG, container_colorB, container_colorA = savedColour("container_color", 0, 1, 0.59, 1)
    containers:ColorPicker("container_color", container_colorR, container_colorG, container_colorB, container_colorA, function(c)
        colors.Containers = c
    end)

    containers:Toggle("container_show_health", "Show Health", savedValue("container_show_health", true))
    containers:Toggle("container_only_destructible", "Hide Non-Destructible", savedValue("container_only_destructible", true))

    containers:Toggle("container_tracer", "Show Tracers", savedValue("container_tracer", false))

    containers:SliderInt("container_range", "Max Distance", 100, 10000, savedValue("container_range", 2500))
    containers:SliderInt("container_size", "Text Size", 10, 30, savedValue("container_size", 14))

    -- TURRETS

    local turrets = tab:Section("TURRETS", "Left")

    turrets:Toggle("turret_enabled", "Enable Turret ESP", savedValue("turret_enabled", true))
    kbWidgets.Turrets = turrets:Keybind("turret_kb", savedValue("turret_kb", 0x75), "toggle") -- F6

    turrets:Toggle("turret_text", "Show Text", savedValue("turret_text", true))
    local turret_colorR, turret_colorG, turret_colorB, turret_colorA = savedColour("turret_color", 1, 0.67, 0.24, 1)
    turrets:ColorPicker("turret_color", turret_colorR, turret_colorG, turret_colorB, turret_colorA, function(c)
        colors.Turrets = c
    end)

    turrets:Toggle("turret_show_health", "Show Health", savedValue("turret_show_health", true))

    turrets:Toggle("turret_tracer", "Show Tracers", savedValue("turret_tracer", false))

    turrets:SliderInt("turret_range", "Max Distance", 100, 10000, savedValue("turret_range", 2500))
    turrets:SliderInt("turret_size", "Text Size", 10, 30, savedValue("turret_size", 14))

    -- SLEEPERS

    local sleepers = tab:Section("SLEEPERS", "Left")

    sleepers:Toggle("sleeper_enabled", "Enable Sleeper ESP", savedValue("sleeper_enabled", true))
    kbWidgets.Sleepers = sleepers:Keybind("sleeper_kb", savedValue("sleeper_kb", 0x73), "toggle") -- F4

    sleepers:Toggle("sleeper_text", "Show Text", savedValue("sleeper_text", true))
    local sleeper_colorR, sleeper_colorG, sleeper_colorB, sleeper_colorA = savedColour("sleeper_color", 0.78, 0.39, 1, 1)
    sleepers:ColorPicker("sleeper_color", sleeper_colorR, sleeper_colorG, sleeper_colorB, sleeper_colorA, function(c)
        colors.Sleepers = c
    end)

    sleepers:Toggle("sleeper_tracer", "Show Tracers", savedValue("sleeper_tracer", false))

    sleepers:SliderInt("sleeper_range", "Max Distance", 100, 10000, savedValue("sleeper_range", 2500))
    sleepers:SliderInt("sleeper_size", "Text Size", 10, 30, savedValue("sleeper_size", 14))

    -- ======================================
    -- RIGHT COLUMN: creatures + settings
    -- (tabbed sections keep the long ones short;
    --  keybinds live on the FIRST page so they
    --  always exist)
    -- ======================================

    -- CREATURES

    local creatures = tab:Section(
        "CREATURES",
        "Right",
        { "General", "Filters" }
    )

    if creatures.page == 0 then

        creatures:Toggle("creature_enabled", "Enable Creature ESP", savedValue("creature_enabled", true))
        kbWidgets.Creatures = creatures:Keybind("creature_kb", savedValue("creature_kb", 0x72), "toggle") -- F3

        creatures:Toggle("creature_show_name", "Show Name", savedValue("creature_show_name", true))
        local creature_name_colorR, creature_name_colorG, creature_name_colorB, creature_name_colorA = savedColour("creature_name_color", 1, 1, 1, 1)
        creatures:ColorPicker("creature_name_color", creature_name_colorR, creature_name_colorG, creature_name_colorB, creature_name_colorA, function(c)
            creatureNameColor = c
        end)

        creatures:Toggle("creature_show_level", "Show Level", savedValue("creature_show_level", true))
        local creature_level_colorR, creature_level_colorG, creature_level_colorB, creature_level_colorA = savedColour("creature_level_color", 0, 1, 0.39, 1)
        creatures:ColorPicker("creature_level_color", creature_level_colorR, creature_level_colorG, creature_level_colorB, creature_level_colorA, function(c)
            creatureLevelColor = c
        end)

        creatures:Toggle("creature_show_gender", "Show Gender", savedValue("creature_show_gender", true))
        creatures:Toggle("creature_show_torpor", "Show Torpor %", savedValue("creature_show_torpor", true))
        local creature_torpor_colorR, creature_torpor_colorG, creature_torpor_colorB, creature_torpor_colorA = savedColour("creature_torpor_color", 0.75, 0.39, 1, 1)
        creatures:ColorPicker("creature_torpor_color", creature_torpor_colorR, creature_torpor_colorG, creature_torpor_colorB, creature_torpor_colorA, function(c)
            creatureTorporColor = c
        end)

        creatures:Toggle("creature_show_distance", "Show Distance", savedValue("creature_show_distance", true))
        local creature_distance_colorR, creature_distance_colorG, creature_distance_colorB, creature_distance_colorA = savedColour("creature_distance_color", 1, 0.31, 0.31, 1)
        creatures:ColorPicker("creature_distance_color", creature_distance_colorR, creature_distance_colorG, creature_distance_colorB, creature_distance_colorA, function(c)
            creatureDistanceColor = c
        end)

        creatures:Toggle("creature_tracer", "Show Tracers", savedValue("creature_tracer", false))
        local creature_colorR, creature_colorG, creature_colorB, creature_colorA = savedColour("creature_color", 1, 0.39, 0.39, 1)
        creatures:ColorPicker("creature_color", creature_colorR, creature_colorG, creature_colorB, creature_colorA, function(c)
            colors.Creatures = c
        end)

        creatures:SliderInt("creature_range", "Max Distance", 100, 10000, savedValue("creature_range", 2500))
        creatures:SliderInt("creature_size", "Text Size", 10, 30, savedValue("creature_size", 14))
        creatures:Tip("Level, gender and torpor are hidden until the game replicates them")

    elseif creatures.page == 1 then

        creatures:InputText("creature_filter", "Names (comma separated)", savedValue("creature_filter", ""))
        creatures:Tip("Part of a name works, e.g. rex, raptor. Empty = no name filter")

        creatures:Combo(
            "creature_filter_mode",
            "Name Filter Mode",
            { "Show only these", "Hide these" },
            savedValue("creature_filter_mode", 0)
        )

        creatures:SliderInt("creature_min_level", "Min Level (0 = off)", 0, 1000, savedValue("creature_min_level", 0))
        creatures:SliderInt("creature_max_level", "Max Level (0 = off)", 0, 1000, savedValue("creature_max_level", 0))
    end

    -- SETTINGS

    local settings = tab:Section(
        "SETTINGS",
        "Right",
        { "Display", "Limits" }
    )

    if settings.page == 0 then

        settings:SliderInt("esp_fps", "Refresh Rate (FPS)", 1, 60, savedValue("esp_fps", 20))
        settings:SliderInt("smooth_speed", "Smoothing", 1, 30, savedValue("smooth_speed", 8))
        settings:SliderInt("scan_interval", "Scan Interval (Seconds)", 1, 30, savedValue("scan_interval", 5))

        settings:Button("Refresh ESP", function()
            refreshRequested = true
        end)

        settings:Toggle("refresh_key_on", "Refresh Keybind", savedValue("refresh_key_on", true))
        kbWidgets.Refresh = settings:Keybind("refresh_kb", savedValue("refresh_kb", 0x74), "toggle") -- F5

        settings:Toggle("panic_hide", "Panic (Hide All)", savedValue("panic_hide", false))
        kbWidgets.Panic = settings:Keybind("panic_kb", savedValue("panic_kb", 0x77), "toggle") -- F8

    elseif settings.page == 1 then

        settings:SliderInt("max_notes", "Max XP Notes", 0, 500, savedValue("max_notes", 100))
        settings:SliderInt("max_containers", "Max Containers", 0, 500, savedValue("max_containers", 100))
        settings:SliderInt("max_turrets", "Max Turrets", 0, 500, savedValue("max_turrets", 100))
        settings:SliderInt("max_creatures", "Max Creatures", 0, 500, savedValue("max_creatures", 60))
        settings:SliderInt("max_sleepers", "Max Sleepers", 0, 500, savedValue("max_sleepers", 100))
        settings:SliderInt("drawing_budget", "Drawing Budget (0 = off)", 0, 6000, savedValue("drawing_budget", 1200))
    end

end)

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

local textKeys = {
    Notes = "notes_text",
    Containers = "container_text",
    Turrets = "turret_text",
    Sleepers = "sleeper_text"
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

-- Unknown stats stay nil; the label drops the field instead of drawing
-- a "?" in its place (this build only replicates them for streamed
-- creatures, so most wild entries have none).

local function getCreatureLevel(model)

    local level = model:GetAttribute("Level")

    if level ~= nil then
        return tostring(level)
    end

    return nil
end

local function getCreatureGender(model)

    local female = model:GetAttribute("Female")

    if type(female) ~= "boolean" then
        return nil, nil
    end

    if female then
        return "F", creatureFemaleColor
    end

    return "M", creatureMaleColor
end

local function getCreatureTorporPercent(model)

    local current = model:GetAttribute("Torpor")
    if current == nil then current = model:GetAttribute("CurrentTorpor") end
    if current == nil then current = model:GetAttribute("TorporValue") end

    local maximum = model:GetAttribute("MaxTorpor")
    current = tonumber(current)
    maximum = tonumber(maximum)

    if current == nil or maximum == nil or maximum <= 0 then
        return nil
    end

    return math.clamp((current / maximum) * 100, 0, 100)
end

-- ==========================================
-- WILD NAME TAGS (level and gender)
-- ==========================================
-- Wild models carry no Level/Female attributes in this build, but the
-- game draws its own nameplate for nearby wilds in PlayerGui:
-- "Wild Male Triceratops (Lv 115)". Those tags are the only place a
-- wild creature's level and gender exist on the client, so they are
-- parsed here and cached per creature. Once a creature has been close
-- enough for the game to tag it, its level and gender stay on the ESP
-- while it is tracked.

local wildTagCache = {}

local function parseWildTag(text)

    if type(text) ~= "string" then
        return nil
    end

    local body = string.match(text, "^Wild%s+(.+)$")

    if not body then
        return nil
    end

    local level = tonumber(string.match(body, "%(Lv%s*(%d+)%)"))

    -- Drop the "(Lv 115)" tail, and anything the game appends after it.
    local name = string.match(body, "^(.-)%s*%(Lv")

    if not name then
        name = body
    end

    local female
    local sex, rest = string.match(name, "^(%a+)%s+(.+)$")

    if sex == "Male" or sex == "Female" then
        female = sex == "Female"
        name = rest
    end

    name = string.match(name, "^%s*(.-)%s*$")

    if not name or name == "" then
        return nil
    end

    return {
        Name = name,
        Level = level,
        Female = female
    }
end

-- "Alpha Raptor" (tag) vs "Raptor" (model name) is the same creature.
local function wildNamesMatch(modelName, tagName)

    local modelLower = string.lower(modelName)
    local tagLower = string.lower(tagName)

    if modelLower == tagLower then
        return true
    end

    return string.sub(tagLower, -#modelLower) == modelLower
end

local function cacheWildTag(model, info)

    local entry = wildTagCache[model]

    if not entry then
        entry = {}
        wildTagCache[model] = entry
    end

    if info.Level then
        entry.Level = info.Level
    end

    if info.Female ~= nil then
        entry.Female = info.Female
    end
end

local function scanWildTags()

    local playerGui = LocalPlayer and LocalPlayer:FindFirstChild("PlayerGui")

    if not playerGui then
        return
    end

    local tags = {}

    for _, child in ipairs(playerGui:GetChildren()) do

        if child.Name == "BW_WildName" then

            local label = child:FindFirstChild("Tag")
            local info = label and parseWildTag(label.Text)

            if info then
                tags[#tags + 1] = info
            end
        end
    end

    if #tags == 0 then
        return
    end

    local character = LocalPlayer.Character
    local root = character and character:FindFirstChild("HumanoidRootPart")
    local origin = root and root.Position
    local creatures = tracked.Creatures
    local claimed = {}

    for _, info in ipairs(tags) do

        local best, bestDistance = nil, math.huge

        for obj, data in pairs(creatures) do

            local entry = wildTagCache[obj]

            -- Only creatures that still lack a level need a tag, and one
            -- tag can only describe one creature.
            if not claimed[obj] and (not entry or entry.Level == nil) then

                local label = data.Label or obj.Name

                if wildNamesMatch(label, info.Name) then

                    local part = data.Part

                    if not part or not part.Parent then
                        part = findPositionPart(obj)
                    end

                    local distance = 0

                    if part and origin then
                        distance = (part.Position - origin).Magnitude
                    end

                    if distance < bestDistance then
                        bestDistance = distance
                        best = obj
                    end
                end
            end
        end

        if best then
            claimed[best] = true
            cacheWildTag(best, info)
        end
    end

    -- Forget creatures the game has removed.
    for model in pairs(wildTagCache) do
        if not model.Parent then
            wildTagCache[model] = nil
        end
    end
end

local function applyWildTag(model, data)

    local entry = wildTagCache[model]

    if not entry then
        return
    end

    if not data.Level and entry.Level then
        data.Level = tostring(entry.Level)
    end

    if not data.Gender and entry.Female ~= nil then
        data.Gender = entry.Female and "F" or "M"
        data.GenderColor = entry.Female and creatureFemaleColor or creatureMaleColor
    end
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

local function creaturePasses(name, levelText)

    local names = getNameFilter()

    if #names > 0 then

        local lowered = tostring(name):lower()
        local matched = false

        for _, wanted in ipairs(names) do

            if lowered:find(wanted, 1, true) then
                matched = true
                break
            end
        end

        local mode = UI.GetValue("creature_filter_mode") or 0

        if mode == 0 and not matched then
            return false
        end

        if mode == 1 and matched then
            return false
        end
    end

    -- Unreadable levels (nil) are never filtered out by level.
    local level = tonumber(levelText)

    if level then

        local minLevel = UI.GetValue("creature_min_level") or 0
        local maxLevel = UI.GetValue("creature_max_level") or 0

        if minLevel > 0 and level < minLevel then
            return false
        end

        if maxLevel > 0 and level > maxLevel then
            return false
        end
    end

    return true
end

-- ==========================================
-- DRAWINGS (created lazily, only when first shown)
-- ==========================================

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

            -- The five Texts appear together or not at all, so a failed
            -- budget check never leaves a half-built row behind.
            if not canCreateDrawings(5) then
                return false
            end

            data.NameText = createText(false)
            data.LevelText = createText(false)
            data.GenderText = createText(false)
            data.TorporText = createText(false)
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
    setVisible(data, "LevelShown", data.LevelText, false)
    setVisible(data, "GenderShown", data.GenderText, false)
    setVisible(data, "TorporShown", data.TorporText, false)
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
        data.Level = getCreatureLevel(obj)
        data.Gender, data.GenderColor = getCreatureGender(obj)
        data.TorporPercent = getCreatureTorporPercent(obj)
        data.NextTorporUpdate = 0
        applyWildTag(obj, data)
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
    releaseDrawing(data.LevelText)
    releaseDrawing(data.GenderText)
    releaseDrawing(data.TorporText)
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
                    return creaturePasses(model.Name, getCreatureLevel(model))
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
-- you chose (kb:GetKey()) and watch it with iskeypressed.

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
                    return kb:GetKey()
                end)

                if ok then
                    vk = toVK(key)
                end
            end

            if lastVK[name] ~= vk then

                lastVK[name] = vk
                print("ESP keybind", name, "-> VK", vk)
            end

            if vk ~= 0 then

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
    "lid_enabled", "notes_text", "lid_tracer", "notes_range", "notes_size",
    "container_enabled", "container_text", "container_show_health",
    "container_only_destructible", "container_tracer",
    "container_range", "container_size",
    "turret_enabled", "turret_text", "turret_show_health", "turret_tracer",
    "turret_range", "turret_size",
    "sleeper_enabled", "sleeper_text", "sleeper_tracer",
    "sleeper_range", "sleeper_size",
    "creature_enabled", "creature_show_name", "creature_show_level",
    "creature_show_gender", "creature_show_torpor", "creature_show_distance",
    "creature_tracer", "creature_range", "creature_size",
    "creature_filter", "creature_filter_mode",
    "creature_min_level", "creature_max_level",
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
    creature_level_color = function() return creatureLevelColor end,
    creature_torpor_color = function() return creatureTorporColor end,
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
                return toVK(widget:GetKey())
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
                    and not creaturePasses(data.Label, data.Level) then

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

local function buildCreatureLayout(
    data, textSize,
    showName, showLevel, showGender, showTorpor
)

    local name = tostring(data.Label or "Creature")

    -- Fields the game has not replicated are left out, not drawn as "?".
    showLevel = showLevel and data.Level ~= nil
    showGender = showGender and data.Gender ~= nil
    showTorpor = showTorpor and data.TorporPercent ~= nil

    local level = showLevel and ("[lvl " .. tostring(data.Level) .. "]") or ""
    local genderLabel = showGender and ("[" .. data.Gender .. "]") or ""
    local torporLabel = showTorpor
        and string.format("[T %.0f%%]", data.TorporPercent)
        or ""

    local gap = textSize * 0.35

    local nameWidth = showName and math.max(#name * textSize * 0.55, textSize) or 0
    local levelWidth = showLevel and math.max(#level * textSize * 0.55, textSize) or 0
    local genderWidth = showGender and math.max(#genderLabel * textSize * 0.55, textSize) or 0
    local torporWidth = showTorpor and math.max(#torporLabel * textSize * 0.55, textSize) or 0

    local visibleCount = 0
    if showName then visibleCount = visibleCount + 1 end
    if showLevel then visibleCount = visibleCount + 1 end
    if showGender then visibleCount = visibleCount + 1 end
    if showTorpor then visibleCount = visibleCount + 1 end

    local staticWidth = nameWidth + levelWidth + genderWidth + torporWidth
        + math.max(0, visibleCount - 1) * gap

    -- Offsets from the left edge of the non-distance group.
    local levelX = showName and nameWidth + gap or 0
    local genderX = levelX + (showLevel and levelWidth + gap or 0)
    local torporX = genderX + (showGender and genderWidth + gap or 0)

    data.NameText.Text = name
    data.NameText.Size = textSize
    data.LevelText.Text = level
    data.LevelText.Size = textSize
    data.GenderText.Text = genderLabel
    data.GenderText.Size = textSize
    data.TorporText.Text = torporLabel
    data.TorporText.Size = textSize

    return {
        size = textSize,
        label = data.Label,
        level = data.Level,
        gender = data.Gender,
        torpor = data.TorporPercent,
        showName = showName,
        showLevel = showLevel,
        showGender = showGender,
        showTorpor = showTorpor,
        staticWidth = staticWidth,
        visibleCount = visibleCount,
        levelX = levelX,
        genderX = genderX,
        torporX = torporX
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

    -- A wild creature's level and gender only exist in the game's own
    -- name tag, which is redrawn a few times a second; twice a second is
    -- plenty and keeps this off the per-frame path.
    if renderTick % 10 == 0 then
        scanWildTags()
    end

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
    local showCreatureLevel = UI.GetValue("creature_show_level") ~= false
    local showCreatureGender = UI.GetValue("creature_show_gender") ~= false
    local showCreatureTorpor = UI.GetValue("creature_show_torpor") ~= false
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
        local showCategoryText = textKeys[category] ~= nil
            and UI.GetValue(textKeys[category]) ~= false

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

                -- Attributes are replicated late (and level can arrive
                -- after the creature is first tracked), so all three are
                -- re-read every two seconds, one creature per tick.
                if now >= (data.NextTorporUpdate or 0)
                    and data.Slot == refreshSlot then
                    data.Level = getCreatureLevel(obj)
                    data.Gender, data.GenderColor = getCreatureGender(obj)
                    data.TorporPercent = getCreatureTorporPercent(obj)
                    data.NextTorporUpdate = now + 2
                    applyWildTag(obj, data)
                end

                local layout = data.Layout

                -- Rebuild the strings, widths and offsets only when something
                -- that affects them changed. Distance is not part of this
                -- layout, so a moving target only moves the texts.
                if not layout
                    or layout.size ~= textSize
                    or layout.label ~= data.Label
                    or layout.level ~= data.Level
                    or layout.gender ~= data.Gender
                    or layout.torpor ~= data.TorporPercent
                    or layout.showName ~= showCreatureName
                    or layout.showLevel ~= showCreatureLevel
                    or layout.showGender ~= showCreatureGender
                    or layout.showTorpor ~= showCreatureTorpor then

                    layout = buildCreatureLayout(
                        data,
                        textSize,
                        showCreatureName,
                        showCreatureLevel,
                        showCreatureGender,
                        showCreatureTorpor
                    )

                    data.Layout = layout
                end

                local nameText = data.NameText
                local levelText = data.LevelText
                local genderText = data.GenderText
                local torporText = data.TorporText
                local distanceText = data.DistanceText

                local genderColor = data.GenderColor or creatureGenderDefaultColor

                if data.LastNameColor ~= creatureNameColor then
                    data.LastNameColor = creatureNameColor
                    nameText.Color = creatureNameColor
                end

                if data.LastLevelColor ~= creatureLevelColor then
                    data.LastLevelColor = creatureLevelColor
                    levelText.Color = creatureLevelColor
                end

                if data.LastGenderColor ~= genderColor then
                    data.LastGenderColor = genderColor
                    genderText.Color = genderColor
                end

                if data.LastTorporColor ~= creatureTorporColor then
                    data.LastTorporColor = creatureTorporColor
                    torporText.Color = creatureTorporColor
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

                if showCreatureDistance and layout.visibleCount > 0 then
                    distanceX = distanceX + gap
                    totalWidth = totalWidth + gap
                end

                local originX = data.Position.X - totalWidth / 2
                local y = data.Position.Y

                setVisible(data, "NameShown", nameText, layout.showName)
                setVisible(data, "LevelShown", levelText, layout.showLevel)
                setVisible(data, "GenderShown", genderText, layout.showGender)
                setVisible(data, "TorporShown", torporText, layout.showTorpor)
                setVisible(data, "DistShown", distanceText, showCreatureDistance)

                -- All five texts follow the same smoothed position, so a
                -- stationary target (or an unchanged layout) writes none.
                if data.LastPX ~= data.Position.X
                    or data.LastPY ~= y
                    or data.LastTotalWidth ~= totalWidth
                    or data.LastLayout ~= layout then

                    data.LastPX = data.Position.X
                    data.LastPY = y
                    data.LastTotalWidth = totalWidth
                    data.LastLayout = layout

                    if layout.showName then
                        nameText.Position = Vector2.new(originX, y)
                    end

                    if layout.showLevel then
                        levelText.Position = Vector2.new(originX + layout.levelX, y)
                    end

                    if layout.showGender then
                        genderText.Position = Vector2.new(originX + layout.genderX, y)
                    end

                    if layout.showTorpor then
                        torporText.Position = Vector2.new(originX + layout.torporX, y)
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
-- CLEANUP HOOK (used by the next re-run)
-- ==========================================

local function cleanup()

    alive = false

    pcall(function()
        renderConnection:Disconnect()
    end)

    pcall(clearAll)

    pcall(function()
        UI.RemoveTab("Primal Evolved")
    end)
end

if type(_G) == "table" then
    _G.PrimalESP_Cleanup = cleanup
end

print("loaded successfully!")
