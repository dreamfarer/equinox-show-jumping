-- Equinox Show Jumping, the part that runs in the game: a UE4SS Lua mod.
--
-- It builds a course of the game's own show jumping obstacles from a JSON file
-- and judges a round over it: time, knockdowns, refusals.
--
-- The obstacles exist on this computer only. The jump itself is the game's:
-- the client asks the server to jump along a path, as it does at every other
-- obstacle of the game, and the server doesn't need to know the obstacle.
--
-- A course is chosen at the race board next to the arena, which gets a second
-- point to interact with. What is next has the game's arrow over it, and a
-- round is shown in the game's own display of a race. `esj` in the console of
-- the game measures the arena and says what the mod sees, see HELP below.

local json = require("json")
local UEHelpers = require("UEHelpers")


local function log(text)
    print("[EquinoxShowJumping] " .. text .. "\n")
end

-- The same message is logged once, not on every tick.
local logged = {}
local function log_once(text)
    if logged[text] then return end
    logged[text] = true
    log(text)
end

-- Runs a step that may fail after a game update. Says which one failed, once.
local function try(label, step)
    local ok, result = pcall(step)
    if not ok then
        log_once(label .. " failed: " .. tostring(result))
        return nil
    end
    return result
end

local function valid(object)
    return type(object) == "userdata" and object:IsValid()
end

---------------------------------------------------------------------------
-- What the game offers
---------------------------------------------------------------------------

-- The obstacles of the game's races. An actor of these looks along its X
-- axis, which is the direction it is jumped in; the rails lie along Y.
-- `width` and `height` are what the blueprint is built for, in metres. The
-- game never scales these; another size is built from the parts of the
-- obstacle, see `shape_obstacle`.
local OBSTACLES = {
    vertical = { asset = "/Game/Blueprints/Races/Objectives/Jumps/BP_JumpingObstacle_Vertical", width = 4.0, height = 1.0 },
}
-- The game sorts an obstacle by its height into five bands of 25 cm, from
-- "very low" to "very high", and a horse refuses what is higher than the
-- last one, at about 1.62 m. These are the middles of the bands.
local HEIGHTS = { 0.5, 0.75, 1.0, 1.25, 1.5 }
-- The game has rails of these lengths.
local WIDTHS = { 3, 4, 5 }
local RAIL_ASSET = "/Game/Art/Environment/RaceObjects/SM_JumpPosts_HorisontalBarrier_%dm_A"
local START_ASSET = "/Game/Blueprints/Races/Objectives/Gates/BP_RaceGate"
local FINISH_ASSET = "/Game/Blueprints/Races/Objectives/BP_RaceFinishLine"
local GATE_WIDTH = 4.0 -- between the flags of the two blueprints above
local FEEDBACK_FUNCTION = "/Game/Blueprints/Components/AC_MountJumpingComponent.AC_MountJumpingComponent_C:HandleJumpOutcomeFeedback"

-- EMountJumpOutcome
local SOFT_REFUSAL, HARD_REFUSAL, BAD = 1, 2, 3

-- The class of a blueprint, loaded if the game hasn't yet.
local function load_class(asset)
    local name = asset:match("[^/]+$")
    local class_path = asset .. "." .. name .. "_C"
    local class = StaticFindObject(class_path)
    if valid(class) then return class end
    for _, path in ipairs({ class_path, asset .. "." .. name }) do
        pcall(LoadAsset, path)
        class = StaticFindObject(class_path)
        if valid(class) then return class end
    end
    log_once("The game doesn't have " .. asset .. " or it can't be loaded.")
    return nil
end

-- An asset that is no blueprint, as a mesh, loaded if the game hasn't yet.
local function load_object(asset)
    local path = asset .. "." .. asset:match("[^/]+$")
    local found = StaticFindObject(path)
    if valid(found) then return found end
    pcall(LoadAsset, path)
    found = StaticFindObject(path)
    if valid(found) then return found end
    log_once("The game doesn't have " .. asset .. " or it can't be loaded.")
    return nil
end

local controller_cache
local function get_controller()
    if not valid(controller_cache) then controller_cache = FindFirstOf("ThunderPlayerController") end
    return valid(controller_cache) and controller_cache or nil
end

-- Who is judged: the horse if the player rides it, otherwise the player.
-- Returns the actor, whether it is ridden, and the horse.
local function get_subject()
    local controller = get_controller()
    if not controller then return nil end
    local mount = controller.OwnedMountCharacter
    if valid(mount) and valid(try("GetRider", function() return mount:GetRider() end)) then
        return mount, true, mount
    end
    local character = controller.PlayerCharacter
    if valid(character) then return character, false, nil end
    return nil
end

-- Where the actor stands: the point on the ground under it, and its heading.
local function feet_of(actor)
    local location = actor:K2_GetActorLocation()
    local half_height = try("capsule height", function() return actor.CapsuleComponent:GetScaledCapsuleHalfHeight() end) or 0
    return { x = location.X, y = location.Y, z = location.Z - half_height, yaw = actor:K2_GetActorRotation().Yaw }
end

local function game_time(world)
    return UEHelpers.GetKismetSystemLibrary():GetGameTimeInSeconds(world)
end

local function make_text(text)
    if type(FText) == "function" or type(FText) == "table" or type(FText) == "userdata" then
        local ok, result = pcall(FText, text)
        if ok and result then return result end
    end
    return UEHelpers.GetKismetTextLibrary():Conv_StringToText(text)
end

-- Listens to a function of the game: `callback` is called when the game calls it.
local listening = {}
local function listen(path, callback)
    if listening[path] then return true end
    local ok, problem = pcall(RegisterHook, path, callback)
    if ok then
        listening[path] = true
    else
        log_once("The game's " .. path:match("[^:]+$") .. " can't be listened to: " .. tostring(problem))
    end
    return ok
end

-- Whether what a function of the game was called on is the object at `address`.
local function is_object(parameter, address)
    local ok, object = pcall(function() return parameter:get() end)
    return ok and address ~= nil and valid(object) and object:GetAddress() == address
end

---------------------------------------------------------------------------
-- Files of the mod: settings.txt, courses/, results.csv
---------------------------------------------------------------------------

local folder = debug.getinfo(1, "S").source:match("^@(.*)[/\\][^/\\]+[/\\][^/\\]+$")

-- Where the middle of the drawing is in the world and where its upper edge
-- points to, in centimetres and degrees of the game: the riding arena of the
-- game (Green Island), as measured with `esj corner` on 2026-12-03, with its
-- size below. `esj corner` and `esj anchor` replace both.
local anchor = { x = 25871.9, y = -13359.5, z = -3506.0, yaw = 120.0 }
local course_name = nil
local arena = { width = 35.4, length = 64.4 } -- in metres; nil after `esj anchor`, which doesn't measure
local corners = {}   -- the corners entered so far

local function load_settings()
    local file = folder and io.open(folder .. "/settings.txt", "r")
    if not file then return end
    local values = {}
    for line in file:lines() do
        local key, value = line:match("^([%w_]+)=(.*)$")
        if key then values[key] = value end
    end
    file:close()
    local x, y, z, yaw = tonumber(values.anchor_x), tonumber(values.anchor_y), tonumber(values.anchor_z), tonumber(values.anchor_yaw)
    if x and y and z and yaw then anchor = { x = x, y = y, z = z, yaw = yaw } end
    if values.course and values.course:match("^[%w_%-]+$") then course_name = values.course end
    local width, length = tonumber(values.arena_width), tonumber(values.arena_length)
    if width and length and width > 0 and length > 0 then arena = { width = width, length = length } end
end

local function save_settings()
    local file = folder and io.open(folder .. "/settings.txt", "w")
    if not file then return log_once("settings.txt can't be written: nothing is remembered.") end
    file:write(string.format("anchor_x=%.1f\nanchor_y=%.1f\nanchor_z=%.1f\nanchor_yaw=%.2f\n", anchor.x, anchor.y, anchor.z, anchor.yaw))
    if course_name then file:write("course=", course_name, "\n") end
    if arena then file:write(string.format("arena_width=%.1f\narena_length=%.1f\n", arena.width, arena.length)) end
    file:close()
end

local function number_in(value, low, high, default)
    if type(value) ~= "number" or value ~= value then return default end
    return math.max(low, math.min(high, value))
end

-- The one of `choices` that is nearest to `value`.
local function nearest(value, choices, default)
    if type(value) ~= "number" or value ~= value then return default end
    local best = choices[1]
    for _, choice in ipairs(choices) do
        if math.abs(choice - value) < math.abs(best - value) then best = choice end
    end
    return best
end

local function read_line(value, label)
    if type(value) ~= "table" then error(label .. " is missing", 0) end
    return {
        x = number_in(value.x, -500, 500, 0),
        y = number_in(value.y, -500, 500, 0),
        rotation = number_in(value.rotation, -360, 360, 0),
        width = number_in(value.width, 2, 12, GATE_WIDTH),
    }
end

-- Reads and checks courses/<name>.json. Everything is checked and limited
-- here: a course may come from someone else.
local function read_course(name)
    if type(name) ~= "string" or not name:match("^[%w_%-]+$") then
        error("the name of a course has letters, digits, - and _ only", 0)
    end
    local file = io.open(folder .. "/courses/" .. name .. ".json", "r")
    if not file then error("there is no " .. name .. ".json in the courses folder of the mod", 0) end
    local text = file:read("a")
    file:close()
    local data = json.decode(text)
    if type(data) ~= "table" or data.version ~= 1 then error("not a course of version 1", 0) end
    if type(data.obstacles) ~= "table" or #data.obstacles < 1 or #data.obstacles > 30 then
        error("a course has 1 to 30 obstacles", 0)
    end

    local rules = type(data.rules) == "table" and data.rules or {}
    local course = {
        name = name,
        title = type(data.name) == "string" and data.name:sub(1, 60) or name,
        start = read_line(data.start, "start"),
        finish = read_line(data.finish, "finish"),
        obstacles = {},
        rules = {
            time_allowed = number_in(rules.timeAllowed, 5, 3600, 90),
            knockdown = number_in(rules.knockdownFaults, 0, 100, 4),
            refusal = number_in(rules.refusalFaults, 0, 100, 4),
            refusals_to_eliminate = math.floor(number_in(rules.refusalsToEliminate, 1, 100, 3)),
            time_fault_seconds = number_in(rules.timeFaultSeconds, 0.1, 60, 4),
        },
    }
    for index, value in ipairs(data.obstacles) do
        local kind_name = type(value) == "table" and value.type
        if not kind_name or not OBSTACLES[kind_name] then
            error(string.format("obstacle %d has no type the mod knows", index), 0)
        end
        local kind = OBSTACLES[kind_name]
        course.obstacles[index] = {
            type = kind_name,
            x = number_in(value.x, -500, 500, 0),
            y = number_in(value.y, -500, 500, 0),
            rotation = number_in(value.rotation, -360, 360, 0),
            width = nearest(value.width, WIDTHS, kind.width),
            height = nearest(value.height, HEIGHTS, kind.height),
            both = value.direction == "both",
        }
    end
    return course
end

local function save_result(course, result)
    local path = folder .. "/results.csv"
    local exists = io.open(path, "r")
    if exists then exists:close() end
    local file = io.open(path, "a")
    if not file then return log_once("results.csv can't be written.") end
    if not exists then file:write("date,course,outcome,time,jump_faults,time_faults,faults,knockdowns,refusals\n") end
    file:write(string.format("%s,%s,%s,%.2f,%d,%d,%d,%d,%d\n", os.date("%Y-%m-%d %H:%M:%S"), course.name, result.outcome,
        result.time, result.jump_faults, result.time_faults, result.faults, result.knockdowns, result.refusals))
    file:close()
end

---------------------------------------------------------------------------
-- From the drawing to the world
--
-- A course is drawn in metres around the middle of the arena: x to the right,
-- y up, a rotation clockwise from up, as a compass. The anchor says where
-- that middle is in the world and which heading "up" has there.
---------------------------------------------------------------------------

local function to_world(origin, x, y, rotation)
    local heading = math.rad(origin.yaw)
    local forward_x, forward_y = math.cos(heading), math.sin(heading)
    local right_x, right_y = -forward_y, forward_x
    return {
        x = origin.x + (forward_x * y + right_x * x) * 100,
        y = origin.y + (forward_y * y + right_y * x) * 100,
        z = origin.z,
        yaw = origin.yaw + rotation,
    }
end

-- A line on the ground that is crossed: at `place`, across its heading.
local function make_line(place, width)
    local heading = math.rad(place.yaw)
    return {
        x = place.x, y = place.y,
        forward_x = math.cos(heading), forward_y = math.sin(heading),
        half = width * 50,
    }
end

-- Whether the way from (x0, y0) to (x1, y1) crosses the line. Returns the
-- direction (1 along its heading, -1 against it) and how far along the way.
local function crossing(line, x0, y0, x1, y1, margin)
    local before = (x0 - line.x) * line.forward_x + (y0 - line.y) * line.forward_y
    local after = (x1 - line.x) * line.forward_x + (y1 - line.y) * line.forward_y
    if (before < 0) == (after < 0) then return nil end
    local fraction = before / (before - after)
    local cross_x, cross_y = x0 + (x1 - x0) * fraction, y0 + (y1 - y0) * fraction
    local aside = -(cross_x - line.x) * line.forward_y + (cross_y - line.y) * line.forward_x
    if math.abs(aside) > line.half + (margin or 0) then return nil end
    return after >= 0 and 1 or -1, fraction
end

---------------------------------------------------------------------------
-- The display of a round
--
-- It is the game's own display of a race. The race component of the
-- controller opens and closes it as for a race, here without one: that puts
-- it on the screen, hides what the game hides in a race, and brings the key
-- to leave a race. Without a race the display doesn't fill itself, so the mod
-- sets what it shows: the name, the time, the banner of a penalty, the result.
---------------------------------------------------------------------------

local RACE_COMPONENT = "/Game/Blueprints/Components/AC_ControllerRace"
local RACE_FUNCTIONS = RACE_COMPONENT .. ".AC_ControllerRace_C:"
local LEAVE_KEY = "InpActEvt_IA_UI_RaceExit_" -- how the function for the key to leave a race begins
local TIME_LIBRARY = "/Game/Blueprints/BFL_UserInterface"
local VISIBLE, COLLAPSED, HIDDEN, NO_HIT, SELF_NO_HIT = 0, 1, 2, 3, 4 -- ESlateVisibility
local RESULT_SECONDS = 10 -- a result stays this long

local display = nil         -- { widget, time, final, close_at, asked } while the display is open
local leave_pressed = false -- the key to leave was pressed since the last tick
local display_taken = false -- a race of the game began while the display was open

local function race_component()
    local component = FindFirstOf("AC_ControllerRace_C")
    return valid(component) and component or nil
end

-- Whether the player is in a race of the game: the display is the race's then.
local function in_race()
    local component = race_component()
    return component ~= nil and valid(component.CurrentRace)
end

-- A time as the game writes it in a race: 00:00:000.
local time_library = nil -- false once it couldn't be used
local function time_text(seconds)
    if time_library == nil then
        time_library = try("the game's way to write a time", function()
            load_class(TIME_LIBRARY)
            local library = StaticFindObject(TIME_LIBRARY .. ".Default__BFL_UserInterface_C")
            return valid(library) and library or false
        end) or false
    end
    if time_library then
        local text = try("writing a time as the game does", function()
            local out = {}
            time_library["Format Time Long"](time_library, seconds, UEHelpers.GetWorld(), out)
            return out.Text:ToString()
        end)
        if type(text) == "string" and text ~= "" then return text end
        time_library = false
    end
    local whole = math.floor(seconds)
    return string.format("%02d:%02d:%03d", whole // 60, whole % 60, math.floor((seconds - whole) * 1000))
end

-- The function of the race component that the key to leave a race calls. The
-- end of its name is given by the game's editor and may change.
local leave_path = nil
local function leave_function()
    if leave_path then return leave_path end
    local name
    try("looking for the key to leave a race", function()
        load_class(RACE_COMPONENT):ForEachFunction(function(candidate)
            local candidate_name = candidate:GetFName():ToString()
            if candidate_name:sub(1, #LEAVE_KEY) == LEAVE_KEY then name = candidate_name end
        end)
    end)
    leave_path = RACE_FUNCTIONS .. (name or LEAVE_KEY .. "K2Node_EnhancedInputActionEvent_1")
    return leave_path
end

local function close_display()
    if not display then return end
    display = nil
    try("closing the game's display of a race", function()
        local component = race_component()
        if component and not valid(component.CurrentRace) then component["Close Race HUD"](component) end
    end)
end

local function open_display(title)
    if display and valid(display.widget) then return true end
    display = nil
    local opened = try("opening the game's display of a race", function()
        local component = race_component()
        if not component then error("the controller has no race component", 0) end
        -- The game only acts on the key in a race of its own; here the mod does.
        listen(leave_function(), function()
            if display then leave_pressed = true end
        end)
        listen(RACE_FUNCTIONS .. "Open Race HUD", function(context, race)
            -- The game doesn't open a second display. If a race of the game
            -- begins now, this one is closed first: the race gets its own.
            local ok, with_race = pcall(function() return valid(race:get()) end)
            if not display or not ok or not with_race then return end
            display, display_taken = nil, true
            pcall(function()
                local own = context:get()
                own["Close Race HUD"](own)
            end)
        end)
        component["Open Race HUD"](component, nil, nil)
        local widget = component["Race HUD Widget Ref"]
        if not valid(widget) then error("the game didn't open it", 0) end
        display = { widget = widget }
        return true
    end)
    if not opened then return false end
    -- What the display shows of itself in a race (its `Display Core Elements`),
    -- without the key to start again.
    local widget = display.widget
    try("the timer of the display", function()
        widget.Border_Timer:SetVisibility(SELF_NO_HIT)
        widget.Panel_RaceTimer:SetVisibility(NO_HIT)
    end)
    try("the key to leave on the display", function() widget.Box_Exit:SetVisibility(SELF_NO_HIT) end)
    try("the key to start again on the display", function() widget.Box_Reset:SetVisibility(HIDDEN) end)
    try("the name of the course on the display", function()
        widget.Text_RaceName:SetText(make_text(title))
        widget.Text_RaceName:SetVisibility(VISIBLE)
    end)
    return true
end

local function show_time(seconds)
    if not display then return end
    local text = time_text(seconds)
    if text == display.time then return end
    display.time = text
    -- Setting the text also takes the display's own source of it away, which
    -- is the timer of a race.
    try("the time on the display", function() display.widget.Text_RaceTime:SetText(make_text(text)) end)
end

-- The game's banner of a penalty, without the time at the obstacle that the
-- game shows over it. It fades by itself.
local function show_penalty(text)
    if not display then return end
    local widget = display.widget
    try("the banner of a penalty", function()
        widget.Text_GateTime:SetVisibility(COLLAPSED)
        widget.Text_GateTimeDelta:SetVisibility(COLLAPSED)
        widget.Text_PenaltyTime:SetText(make_text(text))
        widget.Panel_Penalty:SetVisibility(VISIBLE)
        widget.Panel_GateTime:SetVisibility(SELF_NO_HIT)
        widget:PlayAnimation(widget.GateTimerFade, 0.0, 1, 0, 1.0, false)
    end)
end

-- The end of a round: the rest of the display goes, and where the banner of
-- a penalty is, the time of the round is shown with `penalty` in the banner
-- or `praise` under it. It stays until the display is closed.
local function show_result(seconds, penalty, praise, failed, now)
    if not display then return end
    local widget = display.widget
    display.final, display.close_at = seconds, now + RESULT_SECONDS
    try("taking the timer off the display", function() widget.Panel_RaceTimer:SetVisibility(HIDDEN) end)
    try("taking the name of the course off the display", function() widget.Text_RaceName:SetVisibility(HIDDEN) end)
    local panel = try("the result on the display", function()
        widget.Text_GateTime:SetText(make_text(time_text(seconds)))
        widget.Text_GateTime:SetVisibility(failed and COLLAPSED or SELF_NO_HIT)
        widget.Text_PenaltyTime:SetText(make_text(penalty or ""))
        widget.Panel_Penalty:SetVisibility(penalty and VISIBLE or COLLAPSED)
        widget.Text_GateTimeDelta:SetText(make_text(praise or ""))
        widget.Text_GateTimeDelta:SetVisibility(praise and SELF_NO_HIT or COLLAPSED)
        widget.Panel_GateTime:SetVisibility(SELF_NO_HIT)
        return widget.Panel_GateTime
    end)
    -- A banner that is fading is stopped and put back as it was.
    try("keeping the result on the display", function()
        widget:StopAnimation(widget.GateTimerFade)
        panel:SetRenderOpacity(1.0)
        panel:SetRenderTransform({ Translation = { X = 0, Y = 0 }, Scale = { X = 1, Y = 1 }, Shear = { X = 0, Y = 0 }, Angle = 0 })
    end)
end

---------------------------------------------------------------------------
-- The course in the world
---------------------------------------------------------------------------

local course = nil -- the course that was read
local built = nil  -- what stands in the world: { world, actors, obstacles, start, finish, marked }

local function spawn(world, class, place)
    return world:SpawnActor(class, { X = place.x, Y = place.y, Z = place.z }, { Pitch = 0, Yaw = place.yaw, Roll = 0 })
end

-- The game hides the objectives of a race that isn't running.
local function show_objective(actor)
    try("bHiddenOutsideOfRace", function() actor.bHiddenOutsideOfRace = false end)
    try("ShowObjective", function() actor:ShowObjective() end)
    try("SetActorHiddenInGame", function() actor:SetActorHiddenInGame(false) end)
    try("SetActorEnableCollision", function() actor:SetActorEnableCollision(true) end)
end

local function spawn_label(world, place, text, size)
    local class = StaticFindObject("/Script/Engine.TextRenderActor")
    if not valid(class) then return nil end
    local actor = spawn(world, class, place)
    if not valid(actor) then return nil end
    local component = actor.TextRender
    component:SetHorizontalAlignment(1) -- centred
    component:SetWorldSize(size)
    component:K2_SetText(make_text(text))
    return actor
end

-- The game's arrow over a line is scaled with it. This keeps it as the game
-- shows it.
local function keep_arrow(actor, scale)
    try("the shape of the arrow", function()
        actor.ArrowPivot:SetRelativeScale3D({ X = 1 / scale.X, Y = 1 / scale.Y, Z = 1 / scale.Z })
    end)
end

-- How high the rails of an obstacle lie, in centimetres from the top one
-- down: one rail for a very low obstacle, two for a low one, otherwise three,
-- spread as on the game's own obstacle of 1 m (99, 67 and 36 cm).
local function rail_heights(height)
    local top = height * 100 - 1.2
    local count = height < 0.625 and 1 or height < 0.875 and 2 or 3
    local lowest = math.max(36, top * 0.4)
    local heights = {}
    for index = 1, count do
        heights[index] = count == 1 and top or top - (top - lowest) * (index - 1) / (count - 1)
    end
    return heights
end

local MOVABLE = 2 -- EComponentMobility
local NO_COLLISION = 0

-- Moves a part of an actor within it, by `aside` along its rails and to the
-- height `up` if one is given. The game only moves parts that may move.
local function move_part(part, aside, up)
    part:SetMobility(MOVABLE)
    local at = part.RelativeLocation
    part:K2_SetRelativeLocation({ X = at.X, Y = at.Y + aside, Z = up or at.Z }, false, {}, true)
end

local function hide_part(part)
    part:SetVisibility(false, false)
    part:SetCollisionEnabled(NO_COLLISION)
end

-- Builds the width and the height of an obstacle from its parts, as the game
-- would have: rails of the game's lengths between posts that stand further
-- apart, and rails, with what holds them, further up or down the posts. The
-- actor isn't scaled, which would stretch the posts and the rails.
local function shape_obstacle(actor, obstacle, kind)
    local width, height = obstacle.width, obstacle.height
    local posts = {
        { post = "SM_JumpPosts_Flag_L_A_0", side = -1, holders = { "StaticMesh", "SM_JumpPosts_HorisontalBarrier_Holder_A1", "SM_JumpPosts_HorisontalBarrier_Holder_A" } },
        { post = "SM_JumpPosts_Flag_R_A_0", side = 1, holders = { "StaticMesh2", "StaticMesh1", "SM_JumpPosts_HorisontalBarrier_Holder_A2" } },
    }
    local rails = { "TopRail", "MidRail", "BottomRail" }
    -- The top rail hangs on a point of its own, to which the game puts it back after a knockdown.
    local moved = { "TopRailAnchorPoint", "MidRail", "BottomRail" }
    local heights = rail_heights(height)

    if width ~= kind.width then
        try("the posts of an obstacle", function()
            for _, side in ipairs(posts) do move_part(actor[side.post], side.side * (width - kind.width) * 50) end
        end)
        try("the rails of an obstacle", function()
            local mesh = load_object(RAIL_ASSET:format(width))
            if not mesh then return end
            for _, name in ipairs(rails) do
                actor[name]:SetMobility(MOVABLE)
                actor[name]:SetStaticMesh(mesh)
            end
        end)
    end
    if height ~= kind.height then
        try("the height of the rails", function()
            for index, name in ipairs(moved) do
                if heights[index] then
                    actor[name]:SetMobility(MOVABLE)
                    actor[rails[index]]:SetMobility(MOVABLE)
                    move_part(actor[name], 0, heights[index])
                else
                    hide_part(actor[rails[index]])
                end
            end
        end)
        try("what holds the rails", function()
            for _, side in ipairs(posts) do
                for index, name in ipairs(side.holders) do
                    if heights[index] then move_part(actor[name], 0, heights[index] - 0.5) else hide_part(actor[name]) end
                end
            end
        end)
        if height > kind.height then
            try("the height of the arrow", function()
                local pivot = actor.ArrowPivot
                move_part(pivot, 0, pivot.RelativeLocation.Z + (height - kind.height) * 100)
            end)
        end
    end
    -- What the horse jumps: the game reads the size of this box, not the rails.
    try("the size of the jump", function()
        local box = actor.BoxJumpingObstacle
        box.Width = box.Width + (width - kind.width) * 100
        box.Height = height * 100
    end)
end

local function spawn_obstacle(world, obstacle, place)
    local kind = OBSTACLES[obstacle.type]
    local class = load_class(kind.asset)
    if not class then return nil end
    local actor = spawn(world, class, place)
    if not valid(actor) then
        log_once("The game didn't put " .. kind.asset .. " into the world.")
        return nil
    end
    shape_obstacle(actor, obstacle, kind)
    show_objective(actor)
    -- What makes it jumpable: the game looks for these components around the horse.
    try("the jumping component", function()
        local box = actor.BoxJumpingObstacle
        box.bEnabled = true
        box:ForceUpdateSplines()
    end)
    return actor
end

-- The game keeps a list of the obstacles that can be jumped. A component is
-- only taken off it when it ends while it is enabled (EndPlay of
-- JumpingObstacleComponent); one that ends disabled stays on the list as a
-- pointer to freed memory, and the game crashes when a horse looks around.
local function enable_box(actor)
    pcall(function()
        local box = actor.BoxJumpingObstacle
        if valid(box) then box.bEnabled = true end
    end)
end

local function destroy(actor)
    if not valid(actor) then return end
    enable_box(actor)
    pcall(function() actor:K2_DestroyActor() end)
end

local function clear_course()
    close_display()
    if not built then return end
    for _, actor in ipairs(built.actors) do destroy(actor) end
    built = nil
end

-- The height of the ground at `place`. The height of the anchor is that of
-- one point, measured at the middle of a character and so only roughly the
-- ground: what stands on it would hang over the sand or sink into it. The
-- ground is looked for from above, below any roof, past who stands there.
local function ground_at(world, place)
    local ok, z = pcall(function()
        local ignored = {}
        local controller = get_controller()
        if controller then
            for _, actor in ipairs({ controller.OwnedMountCharacter, controller.PlayerCharacter }) do
                if valid(actor) then ignored[#ignored + 1] = actor end
            end
        end
        local hit = {}
        local colour = { R = 0, G = 0, B = 0, A = 0 }
        local found = UEHelpers.GetKismetSystemLibrary():LineTraceSingle(world,
            { X = place.x, Y = place.y, Z = place.z + 120 }, { X = place.x, Y = place.y, Z = place.z - 300 },
            0, true, ignored, 0, hit, true, colour, colour, 0.0) -- what can be seen, nothing drawn
        return found and hit.ImpactPoint.Z or nil
    end)
    if ok and type(z) == "number" and math.abs(z - place.z) <= 300 then return z end
    log_once("The ground wasn't found under the course: it stands at the height of the anchor. " .. (ok and "" or tostring(z)))
    return place.z
end

-- Puts `obstacles` and the two lines into the world around `origin`.
local function build_course(origin)
    clear_course()
    local world = UEHelpers.GetWorld()
    if not valid(world) then return false, "there is no world yet" end

    local result = { world = world, actors = {}, obstacles = {} }
    local function keep(actor)
        if valid(actor) then result.actors[#result.actors + 1] = actor end
        return actor
    end

    for index, obstacle in ipairs(course.obstacles) do
        local place = to_world(origin, obstacle.x, obstacle.y, obstacle.rotation)
        place.z = ground_at(world, place)
        local actor = keep(spawn_obstacle(world, obstacle, place))
        if not valid(actor) then
            result.world = nil
            built = result
            clear_course()
            return false, "the obstacles of the game couldn't be put into the world, see UE4SS.log"
        end
        result.obstacles[index] = { actor = actor, line = make_line(place, obstacle.width), both = obstacle.both, place = place }
        -- Its number, on the side it is jumped from.
        local heading = math.rad(place.yaw)
        try("the numbers of the obstacles", function()
            keep(spawn_label(world, {
                x = place.x - math.sin(heading) * (obstacle.width * 50 + 40),
                y = place.y + math.cos(heading) * (obstacle.width * 50 + 40),
                z = place.z + obstacle.height * 100 + 90,
                yaw = place.yaw + 180,
            }, tostring(index), 70))
        end)
    end

    for key, asset in pairs({ start = START_ASSET, finish = FINISH_ASSET }) do
        local line = course[key]
        local place = to_world(origin, line.x, line.y, line.rotation)
        place.z = ground_at(world, place)
        result[key] = make_line(place, line.width)
        local class = load_class(asset)
        if class then
            local actor = keep(spawn(world, class, place))
            if valid(actor) then
                local scale = { X = 1, Y = line.width / GATE_WIDTH, Z = 1 }
                actor:SetActorScale3D(scale)
                keep_arrow(actor, scale)
                show_objective(actor)
            end
        end
        try("the signs of the lines", function()
            keep(spawn_label(world, { x = place.x, y = place.y, z = place.z + 260, yaw = place.yaw + 180 }, key == "start" and "START" or "FINISH", 50))
        end)
    end

    built = result
    return true
end

-- Puts the game's arrow of the objective that is next over `actor`, and takes
-- it off the one that had it.
local function mark(actor)
    local before = built.marked
    if before == actor then return end
    built.marked = actor
    if valid(before) then
        try("taking the arrow off an objective", function() before["Reset the Objective"](before) end)
    end
    if valid(actor) then
        try("the arrow over the next objective", function() actor:OnSetAsCurrent() end)
    end
end

---------------------------------------------------------------------------
-- The round
---------------------------------------------------------------------------

local run = nil          -- the round that is ridden: { started, next, knockdowns, refusals, ... }
local last = nil         -- where the judged actor was on the last tick: { x, y, time }
local airborne_at = -100 -- when the horse was last in a jump
local jump_outcome = 0   -- how the game rated the jump the horse is in
local feedback = {}      -- outcomes the game reported since the last tick
local own_jumping = nil  -- address of the jumping component of the own horse

local function jump_faults()
    return run.knockdowns * course.rules.knockdown + run.refusals * course.rules.refusal
end

-- A round is over without a result: given up, or left.
local function give_up(reason)
    if run then log(reason) end
    run = nil
    close_display()
end

local function end_run(now, outcome, time)
    local rules = course.rules
    local over = math.max(0, time - rules.time_allowed)
    local result = {
        outcome = outcome,
        time = time,
        knockdowns = run.knockdowns,
        refusals = run.refusals,
        jump_faults = jump_faults(),
        time_faults = outcome == "finished" and math.ceil(over / rules.time_fault_seconds - 1e-9) or 0,
    }
    result.faults = result.jump_faults + result.time_faults
    run = nil
    save_result(course, result)
    open_display(course.title)
    if outcome ~= "finished" then
        show_result(time, "Eliminated", nil, true, now)
    elseif result.faults == 0 then
        show_result(time, nil, "Clear round", false, now)
    else
        show_result(time, result.faults == 1 and "1 fault" or (result.faults .. " faults"), nil, false, now)
    end
    log(string.format("Result: %s, time %.2f s, %d knockdowns, %d refusals, %d time faults, %d faults.", outcome, time,
        result.knockdowns, result.refusals, result.time_faults, result.faults))
end

-- A penalty in the round: in the game's banner and in the log.
local function penalty(reason, faults)
    open_display(course.title)
    show_penalty(string.format("%s +%d", reason, faults))
    log(string.format("%s: %d faults.", reason, faults))
end

-- The key to leave a race, as in a race of the game: the first press asks,
-- the second one leaves. After a round, it closes the result.
local function leave()
    if not display then return end
    local widget = display.widget
    if run then
        local asking = try("the question to leave", function() return widget.IsShowingExitPopup end)
        if asking == nil then asking = display.asked end -- can't be read: the second press leaves
        if not asking and try("asking whether to leave", function()
            widget["Show Exit Popup"](widget)
            return true
        end) then
            display.asked = true
            return
        end
    end
    give_up("The round was left.")
end

-- The obstacle that is next in the round. The start and the finish have no
-- arrow.
local function next_objective()
    local obstacle = run and built.obstacles[run.next]
    return obstacle and obstacle.actor or nil
end

-- Lets the rail fall if the game didn't: it only does so when it still knows
-- which obstacle the jump was for.
local function knock_rail(obstacle, mount)
    try("the falling rail", function()
        local actor = obstacle.actor
        local rail = actor.TopRail
        if valid(rail) and not rail:IsSimulatingPhysics() then actor:ProcessJumpingFeedback(mount, BAD) end
    end)
end

local function hook_feedback()
    -- The blueprint is only there once a horse is; tried again until then.
    local ok = pcall(RegisterHook, FEEDBACK_FUNCTION, function(self, outcome)
        local component = self:get()
        if own_jumping and component:GetAddress() == own_jumping then feedback[#feedback + 1] = outcome:get() end
    end)
    return ok
end
local hooked = false
local hook_tried_at = -100

local board_tick, rebuild -- further down

-- Whether this place of the world is outside of the measured arena. The arena
-- was measured with the horse in its corners, which is not to the centimetre.
local ARENA_MARGIN = 200 -- cm
local function left_arena(x, y)
    if not arena or course.temporary then return false end -- not measured, or `esj test`, which stands anywhere
    local heading = math.rad(anchor.yaw)
    local dx, dy = x - anchor.x, y - anchor.y
    local up = dx * math.cos(heading) + dy * math.sin(heading)
    local right = dy * math.cos(heading) - dx * math.sin(heading)
    return math.abs(right) > arena.width * 50 + ARENA_MARGIN or math.abs(up) > arena.length * 50 + ARENA_MARGIN
end

local function tick()
    board_tick()
    if display and not valid(display.widget) then close_display() end -- gone with the map
    if not built then return rebuild() end
    if not valid(built.world) or not valid(built.actors[1]) then
        -- The map was left: what stood in it is gone with it.
        close_display()
        built, run, last = nil, nil, nil
        return log("The course is gone with the map. It is built again when you are back at the arena.")
    end
    local subject, riding, mount = get_subject()
    if not subject then
        last = nil
        return
    end
    local now = game_time(built.world)
    local location = subject:K2_GetActorLocation()
    local x, y = location.X, location.Y

    if not hooked and now - hook_tried_at > 5 then
        hook_tried_at = now
        hooked = hook_feedback()
    end

    -- What was asked for from inside of a function of the game is done here.
    if display_taken then
        display_taken = false
        if run then log("A race of the game began: the round is over.") end
        run = nil
    end
    if leave_pressed then
        leave_pressed = false
        leave()
    end

    -- The jump the horse is in, and how the game rated it.
    local jumping = false
    own_jumping = nil
    if riding then
        local component = mount.JumpingComponent
        if valid(component) then
            own_jumping = component:GetAddress()
            jumping = try("IsJumping", function() return mount.MountMovementComponent:IsJumping() end) or false
            if jumping then
                if now - airborne_at > 0.5 then jump_outcome = 0 end -- a new jump
                airborne_at = now
                local outcome = try("TargetJump", function() return component.TargetJump.Outcome end) or 0
                if outcome >= BAD then jump_outcome = outcome end
            end
        end
    end
    local refused = false
    for _, outcome in ipairs(feedback) do
        if outcome == SOFT_REFUSAL or outcome == HARD_REFUSAL then refused = true end
        if outcome >= BAD then jump_outcome = outcome end
    end
    feedback = {}

    if run and refused and now - run.refused_at > 3 then
        run.refused_at = now
        run.refusals = run.refusals + 1
        if run.refusals >= course.rules.refusals_to_eliminate then
            end_run(now, "eliminated", now - run.started)
        else
            penalty("Refusal", course.rules.refusal)
        end
    end
    if run and now - run.started > course.rules.time_allowed * 2 then
        end_run(now, "eliminated", now - run.started)
    end
    if run and left_arena(x, y) then give_up("You left the arena: the round is over.") end

    -- What was crossed since the last tick. A way of more than 20 m is a teleport.
    if last and (x - last.x) ^ 2 + (y - last.y) ^ 2 < 2000 ^ 2 then
        local function crossed(line, margin)
            local direction, fraction = crossing(line, last.x, last.y, x, y, margin)
            if not direction then return nil end
            return direction, last.time + (now - last.time) * fraction
        end

        local direction, at = crossed(built.start, 0)
        if direction == 1 and riding and (not run or run.next == 1) and not try("looking for a race of the game", in_race) then
            run = { started = at, next = 1, knockdowns = 0, refusals = 0, refused_at = -100 }
            close_display() -- of the round before
            open_display(course.title)
            log("The round has started.")
        end

        if run then
            for index, obstacle in ipairs(built.obstacles) do
                direction = crossed(obstacle.line, 30)
                if direction and index == run.next and (direction == 1 or obstacle.both) then
                    run.next = run.next + 1
                    if now - airborne_at > 0.3 then
                        -- Through the rails on the ground.
                        run.knockdowns = run.knockdowns + 1
                        penalty("Not jumped", course.rules.knockdown)
                    elseif jump_outcome == BAD then
                        run.knockdowns = run.knockdowns + 1
                        knock_rail(obstacle, mount)
                        penalty("Knockdown", course.rules.knockdown)
                    else
                        log(string.format("Obstacle %d is clear.", index))
                    end
                elseif direction and index > run.next then
                    log(string.format("Off course: obstacle %d is next.", run.next))
                end
            end
        end

        if run then
            direction, at = crossed(built.finish, 0)
            if direction == 1 then
                if run.next > #course.obstacles then
                    end_run(now, "finished", at - run.started)
                else
                    log(string.format("Obstacle %d is still to jump.", run.next))
                end
            end
        end
    end
    last = { x = x, y = y, time = now }

    mark(next_objective())
    if display then
        if display.close_at and now >= display.close_at then
            close_display()
        else
            show_time(display.final or (run and now - run.started) or 0)
        end
    end
end

local function safe_tick()
    local ok, problem = pcall(tick)
    if not ok then log_once("The game can't be called as expected, it was probably updated: " .. tostring(problem)) end
end

---------------------------------------------------------------------------
-- The console
---------------------------------------------------------------------------

local function show()
    if not course then return false, "no course is chosen: that is done at the race board at the arena" end
    run, last = nil, nil
    return build_course(anchor)
end

-- The courses in the courses folder of the mod, by the names they were given
-- in the designer: { name = of the file, title = of the course }.
local function list_courses()
    local names = {}
    -- UE4SS lists the folders of the game; the one of the mod is found in there.
    pcall(function()
        local directory = IterateGameDirectories().Game.Binaries
        for part in folder:match("[/\\]Binaries[/\\](.*)$"):gmatch("[^/\\]+") do directory = directory[part] end
        for _, file in pairs(directory.courses.__files) do names[#names + 1] = file.__name end
    end)
    if #names == 0 then
        -- Not listed, as when the folder is a link: asked from Windows.
        pcall(function()
            local listing = io.popen('dir /b "' .. folder:gsub("/", "\\") .. '\\courses\\*.json" 2>nul')
            for line in listing:lines() do names[#names + 1] = line end
            listing:close()
        end)
    end
    local courses = {}
    for _, file_name in ipairs(names) do
        local name = file_name:match("^([%w_%-]+)%.json$")
        local ok, result = pcall(read_course, name)
        if ok then
            courses[#courses + 1] = { name = name, title = result.title }
        elseif name then
            log_once(file_name .. " is no course: " .. tostring(result))
        end
        if #courses == 40 then break end
    end
    table.sort(courses, function(a, b) return a.title:lower() < b.title:lower() end)
    return courses
end

-- The rectangle through four corners in any order: its middle, the heading of
-- its long side that is nearest to `toward`, and its size in metres.
local function fit_arena(points, toward)
    local cx, cy, cz = 0, 0, 0
    for _, point in ipairs(points) do cx, cy, cz = cx + point.x / 4, cy + point.y / 4, cz + point.z / 4 end
    table.sort(points, function(a, b) return math.atan(a.y - cy, a.x - cx) < math.atan(b.y - cy, b.x - cx) end)
    local sides = {}
    for index = 1, 4 do
        local from, to = points[index], points[index % 4 + 1]
        sides[index] = { x = to.x - from.x, y = to.y - from.y }
        sides[index].length = math.sqrt(sides[index].x ^ 2 + sides[index].y ^ 2)
    end
    local first = (sides[1].length + sides[3].length) / 2
    local second = (sides[2].length + sides[4].length) / 2
    local a, b = sides[1], sides[3]
    if second > first then a, b = sides[2], sides[4] end
    local yaw = math.deg(math.atan(a.y - b.y, a.x - b.x)) -- opposite sides run against each other
    if math.cos(math.rad(yaw - toward)) < 0 then yaw = yaw + 180 end
    yaw = (yaw + 180) % 360 - 180
    return { x = cx, y = cy, z = cz, yaw = yaw }, { width = math.min(first, second) / 100, length = math.max(first, second) / 100 }
end

-- What of the course stands outside of the measured arena, as a sentence.
local function outside_arena()
    if not arena or not course then return nil end
    local names = {}
    local function check(name, item)
        local reach = item.width / 2
        if math.abs(item.x) + reach > arena.width / 2 or math.abs(item.y) + reach > arena.length / 2 then names[#names + 1] = name end
    end
    for index, obstacle in ipairs(course.obstacles) do check("obstacle " .. index, obstacle) end
    check("the start", course.start)
    check("the finish", course.finish)
    if #names == 0 then return nil end
    return string.format("Outside of the arena or at its edge (%.1f x %.1f m): %s.", arena.width, arena.length, table.concat(names, ", "))
end

local function load_course(name)
    local ok, result = pcall(read_course, name)
    if not ok then return false, tostring(result) end
    course = result
    course_name = name
    save_settings()
    return show()
end

-- Takes the course away, and doesn't bring it back.
local function drop_course()
    clear_course()
    course, course_name, run = nil, nil, nil
    save_settings()
end

-- The course of the last time is built when the player is at the arena: after
-- the start of the game, and when the map was left in between.
local rebuild_tried = -100
rebuild = function()
    if not course or course.temporary or os.clock() - rebuild_tried < 5 then return end
    rebuild_tried = os.clock()
    local subject = get_subject()
    if not subject then return end
    local location = subject:K2_GetActorLocation()
    if math.abs(location.X - anchor.x) > 30000 or math.abs(location.Y - anchor.y) > 30000 then return end
    local ok, problem = show()
    if not ok then log_once("The course can't be built: " .. tostring(problem)) end
end

---------------------------------------------------------------------------
-- The board: where a course is chosen
--
-- The race board next to the arena gets a second point to interact with, on
-- its right. It is an actor of the game's own board whose board isn't shown:
-- it brings the game's prompt and the functions of the game that say when it
-- was used. The list of courses is the game's own message box, with the
-- game's own buttons in the place of the message.
---------------------------------------------------------------------------

local BOARD_ASSET = "/Game/Blueprints/Races/BP_RaceStartBoard"
local BOARD_FUNCTIONS = BOARD_ASSET .. ".BP_RaceStartBoard_C:"
local POPUP_ASSET = "/Game/UserInterface/Widgets/General/WBP_Warning_Popup"
local POPUP_CLOSED = POPUP_ASSET .. ".WBP_Warning_Popup_C:BP_OnDeactivated"
local BUTTON_ASSET = "/Game/UserInterface/Widgets/General/WBP_General_Button"
local BUTTON_CLICKED = BUTTON_ASSET .. ".WBP_General_Button_C:BndEvt__WBP_General_Button_GeneralButton_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature"
local BOARD_RANGE = 30000 -- cm around the middle of the arena
-- Where the point is on the board, in its own axes: the game's own point is
-- at X = -40, on the left for who stands in front of it.
local POINT_PLACE = { X = 95.0, Y = 5.0, Z = 110.0 }
local CLOSE_COLOUR = { R = 0.896, G = 0.855, B = 0.753, A = 1.0 } -- of the game's headers

local point = nil        -- { actor, address, distance } the second point of the board
local menu = nil         -- { popup, address, size_box, message, actions = { [address of a button] = function } }
local menu_wanted = false
local chosen = nil       -- the action of the button that was clicked
local board_looked = -100

-- The race board that is nearest to the middle of the arena.
local function find_board()
    local boards = FindAllOf("BP_RaceStartBoard_C")
    local best, best_distance
    for _, board in ipairs(boards or {}) do
        if valid(board) and not (point and board:GetAddress() == point.address) then
            local location = board:K2_GetActorLocation()
            local distance = math.sqrt((location.X - anchor.x) ^ 2 + (location.Y - anchor.y) ^ 2)
            if distance < BOARD_RANGE and (not best or distance < best_distance) then best, best_distance = board, distance end
        end
    end
    return best, best_distance
end

local function spawn_point(board, distance)
    local world = UEHelpers.GetWorld()
    local class = load_class(BOARD_ASSET)
    if not valid(world) or not class then return end
    local location, rotation = board:K2_GetActorLocation(), board:K2_GetActorRotation()
    local actor = world:SpawnActor(class, { X = location.X, Y = location.Y, Z = location.Z },
        { Pitch = rotation.Pitch, Yaw = rotation.Yaw, Roll = rotation.Roll })
    if not valid(actor) then return log_once("The point at the race board can't be put into the world.") end
    point = { actor = actor, address = actor:GetAddress(), distance = distance }
    try("the size of the board", function() actor:SetActorScale3D(board:GetActorScale3D()) end)
    -- Only the point is wanted: no second board to see or to walk into.
    try("hiding the second board", function()
        actor.SM_InformationBoard_Races_A:SetVisibility(false, false)
        actor.SM_InformationBoard_Races_A:SetCollisionEnabled(0)
        actor.BlockHorse:SetCollisionEnabled(0)
    end)
    try("the place of the point", function()
        actor.Interactable:K2_SetRelativeLocation(POINT_PLACE, false, {}, true)
    end)
    try("the name of the point", function()
        actor.Interactable:SetInteractionNameText(make_text("Show jumping"))
        actor.Interactable:SetInteractionActionText(make_text("Choose course"))
    end)
    log(string.format("The point to choose a course is at the race board %.0f m from the middle of the arena.", distance / 100))
end

-- Puts the message box back as the game expects it: it uses it again.
local function restore_menu()
    local closed = menu
    menu = nil
    if not closed then return end
    try("restoring the message box", function()
        closed.size_box:SetContent(closed.message)
        closed.size_box:ClearMaxDesiredHeight()
        closed.popup.Button_OK:SetVisibility(0)
    end)
end

local function open_menu()
    if menu and valid(menu.popup) then return end
    menu = nil
    local layout = FindFirstOf("WBP_OverallUILayout_C")
    local popup_class, button_class = load_class(POPUP_ASSET), load_class(BUTTON_ASSET)
    local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
    if not valid(layout) or not popup_class or not button_class or not valid(library) then
        error("the menus of the game aren't there", 0)
    end
    listen(BUTTON_CLICKED, function(button)
        if not menu then return end
        local ok, object = pcall(function() return button:get() end)
        if ok and valid(object) then chosen = menu.actions[object:GetAddress()] or chosen end
    end)
    listen(POPUP_CLOSED, function(popup)
        if menu and is_object(popup, menu.address) then restore_menu() end
    end)

    local popup = layout["Push Modal"](layout, popup_class)
    if not valid(popup) then error("the game didn't open its message box", 0) end
    local message = popup.Text_Message
    menu = { popup = popup, address = popup:GetAddress(), message = message, size_box = message:GetParent(), actions = {} }
    popup["Set Content"](popup, make_text("Show jumping"), make_text(""))
    popup["Set Decline Button"](popup, make_text("Close"), CLOSE_COLOUR)
    popup.Button_OK:SetVisibility(1) -- collapsed

    local list = StaticConstructObject(StaticFindObject("/Script/UMG.ScrollBox"), popup.WidgetTree)
    if not valid(list) then error("no list", 0) end
    local controller = get_controller()
    local function add(title, action)
        local button = library:Create(UEHelpers.GetWorld(), button_class, controller)
        if not valid(button) then return end
        button["EXTERNAL Set Button Text"](button, make_text(title))
        try("the width of a button", function() button.WidgetTree.RootWidget:SetWidthOverride(520) end)
        local slot = list:AddChild(button)
        try("the space between buttons", function() slot:SetPadding({ Left = 0, Top = 5, Right = 0, Bottom = 5 }) end)
        menu.actions[button:GetAddress()] = action
    end
    local courses = list_courses()
    for _, entry in ipairs(courses) do
        local current = built and course and course.name == entry.name
        add(entry.title .. (current and "  (built)" or ""), function()
            local ok, problem = load_course(entry.name)
            if ok then
                local warning = outside_arena()
                if warning then log(warning) end
                return nil
            end
            log("That didn't work: " .. tostring(problem))
            return "That course can't be built: " .. tostring(problem) .. "."
        end)
    end
    if #courses == 0 then
        popup["Set Message"](popup, make_text("There are no courses yet. Draw one in the designer and save it to the courses folder of the mod."))
        return
    end
    if course then add("No course", drop_course) end
    menu.size_box:SetContent(list)
    try("the height of the list", function() menu.size_box:SetMaxDesiredHeight(420) end)
end

board_tick = function()
    -- What was asked for from inside of a function of the game is done here.
    if menu_wanted then
        menu_wanted = false
        local ok, problem = pcall(open_menu)
        if not ok then
            restore_menu()
            log("The list of courses can't be shown: " .. tostring(problem))
        end
    end
    if chosen then
        local action = chosen
        chosen = nil
        local opened = menu
        local popup = opened and opened.popup
        -- An action that didn't work returns what to say about it.
        local ok, problem = pcall(action)
        if not ok then
            log("That didn't work: " .. tostring(problem))
            problem = "That didn't work, see UE4SS.log."
        end
        -- It is said where the list was, and the message box stays open.
        local said = problem and valid(popup) and try("saying what didn't work", function()
            opened.actions = {}
            opened.size_box:SetContent(opened.message)
            opened.size_box:ClearMaxDesiredHeight()
            popup["Set Message"](popup, make_text(problem))
            return true
        end)
        if not said then
            if valid(popup) then try("closing the list", function() popup:DeactivateWidget() end) end
            restore_menu()
        end
    end

    if os.clock() - board_looked < 1 then return end
    board_looked = os.clock()
    if point and not valid(point.actor) then point = nil end -- gone with the map
    if point or not get_subject() then return end
    local board, distance = find_board()
    if not board then return end
    -- The board says whether it can be used and that it was: both are listened to.
    local can = listen(BOARD_FUNCTIONS .. "CanInteract", function(context)
        -- A board without a race says no. What is returned here replaces that;
        -- the parameters are the controller and who interacts, not the answer.
        if point and is_object(context, point.address) then return true end
    end)
    local used = listen(BOARD_FUNCTIONS .. "OnClientInteraction", function(context)
        if point and is_object(context, point.address) then menu_wanted = true end
    end)
    if can and used then spawn_point(board, distance) end
end

local function test_obstacle()
    local subject = get_subject()
    if not subject then return false, "there is no character yet" end
    local feet = feet_of(subject)
    course = {
        name = "test", title = "Test", temporary = true, -- not built again by itself
        start = { x = 0, y = 6, rotation = 0, width = GATE_WIDTH },
        finish = { x = 0, y = 26, rotation = 0, width = GATE_WIDTH },
        obstacles = { { type = "vertical", x = 0, y = 16, rotation = 0, width = 4, height = 1, both = false } },
        rules = { time_allowed = 60, knockdown = 4, refusal = 4, refusals_to_eliminate = 3, time_fault_seconds = 4 },
    }
    run, last = nil, nil
    return build_course(feet)
end

local function describe(output)
    local function line(text)
        output:Log(text)
        log(text)
    end
    line(string.format("course: %s, anchor: %s, built: %s, feedback of jumps: %s", course and course.name or "none",
        string.format("%.0f %.0f %.0f yaw %.1f", anchor.x, anchor.y, anchor.z, anchor.yaw),
        built and (#built.actors .. " actors") or "no", hooked and "hooked" or "not hooked"))
    line(string.format("board: %s, list of courses: %s, display of the round: %s", point and string.format("point at %.0f m from the arena", point.distance / 100) or "no point",
        menu and "open" or "closed", display and "open" or "closed"))
    local subject, riding, mount = get_subject()
    if subject then
        local feet = feet_of(subject)
        line(string.format("you: %.0f %.0f %.0f yaw %.1f, riding: %s", feet.x, feet.y, feet.z, feet.yaw, tostring(riding)))
    end
    if riding then
        try("describing the horse", function()
            local component = mount.JumpingComponent
            line(string.format("horse: obstacles nearby %d, jumping %s, outcome %d", component.NearbyObstacles:GetArrayNum(),
                tostring(mount.MountMovementComponent:IsJumping()), component.TargetJump.Outcome))
        end)
    end
    if built then
        for index, obstacle in ipairs(built.obstacles) do
            try("describing an obstacle", function()
                local box = obstacle.actor.BoxJumpingObstacle
                line(string.format("obstacle %d: hidden %s, enabled %s, splines %d, jump %.0f wide and %.0f high, top rail at %.0f", index,
                    tostring(obstacle.actor.bHidden), tostring(box.bEnabled), box.Splines:GetArrayNum(), box.Width, box.Height,
                    obstacle.actor.TopRailAnchorPoint.RelativeLocation.Z))
            end)
        end
    end
end

local HELP = {
    "esj corner       in each of the four corners of the arena: measures it and puts the course in its middle",
    "esj anchor       without measuring: the middle is where you stand, the drawing's top where you look",
    "esj menu         the list of courses, as at the race board",
    "esj reset        give up the round",
    "esj test         one obstacle in front of you, without a course",
    "esj debug        what the mod sees, also written to UE4SS.log",
}

RegisterConsoleCommandHandler("esj", function(_, parameters, output)
    local command = parameters[1]
    local ok, problem = true, nil
    if command == "anchor" then
        local subject = get_subject()
        if subject then
            anchor = feet_of(subject)
            arena, corners = nil, {}
            save_settings()
            output:Log("The arena is set.")
            if course then ok, problem = show() end
        else
            ok, problem = false, "there is no character yet"
        end
    elseif command == "corner" then
        local subject = get_subject()
        if not subject then
            ok, problem = false, "there is no character yet"
        elseif parameters[2] == "reset" then
            corners = {}
            output:Log("The corners are forgotten.")
        else
            corners[#corners + 1] = feet_of(subject)
            if #corners < 4 then
                output:Log(string.format("Corner %d of 4. Ride to the next one.", #corners))
            else
                anchor, arena = fit_arena(corners, corners[#corners].yaw)
                corners = {}
                save_settings()
                local size = string.format("The arena is %.1f m wide and %.1f m long", arena.width, arena.length)
                log(size .. ".")
                output:Log(size .. ". The top of a drawing is the end you look at now.")
                if course then ok, problem = show() end
            end
        end
    elseif command == "menu" then
        menu_wanted = true
    elseif command == "reset" then
        give_up("The round was given up.")
    elseif command == "test" then
        ok, problem = test_obstacle()
    elseif command == "debug" then
        describe(output)
    else
        for _, text in ipairs(HELP) do output:Log(text) end
    end
    if not ok then
        output:Log("That didn't work: " .. tostring(problem))
        log("That didn't work: " .. tostring(problem))
    elseif command == "corner" and arena then
        local warning = outside_arena()
        if warning then
            output:Log(warning)
            log(warning)
        end
    end
    return true
end)

load_settings()
if course_name then
    local ok, result = pcall(read_course, course_name)
    if ok then course = result else log("The last course can't be read: " .. tostring(result)) end
end
LoopInGameThreadWithDelay(30, safe_tick)
log(string.format("Started. Course: %s.", course and course.name or "none"))
