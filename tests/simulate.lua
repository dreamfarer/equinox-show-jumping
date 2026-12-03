-- Rides a course without the game: the functions of UE4SS and the objects of
-- the game are replaced by stand-ins, then main.lua is run as the game would.
--
--   lua tests/simulate.lua     from the root of the repository, Lua 5.4

package.path = "runtime/scripts/?.lua;tests/?.lua;" .. package.path

local real_type = type
function type(value) -- stand-ins are tables, the game's objects are userdata
    if real_type(value) == "table" and rawget(value, "__object") then return "userdata" end
    return real_type(value)
end

local function object(fields)
    fields.__object = true
    fields.IsValid = fields.IsValid or function() return true end
    fields.GetAddress = function(self) return tostring(self) end
    return fields
end

local clock = 0
local horse_position = { X = 0, Y = 0, Z = 90 }
local jumping, outcome = false, 0
local spawned, hooks = {}, {}
local printed = {}

local function array(count) return { GetArrayNum = function() return count end } end

local jumping_component = object({ TargetJump = setmetatable({}, { __index = function(_, key) if key == "Outcome" then return outcome end end }), NearbyObstacles = array(0) })
local horse = object({
    K2_GetActorLocation = function() return horse_position end,
    K2_GetActorRotation = function() return { Yaw = 0 } end,
    CapsuleComponent = object({ GetScaledCapsuleHalfHeight = function() return 90 end }),
    JumpingComponent = jumping_component,
    MountMovementComponent = object({ IsJumping = function() return jumping end }),
    GetRider = function() return object({}) end,
})
local controller = object({
    OwnedMountCharacter = horse,
})

-- The game's display of a race: every part of it takes what it is given and
-- remembers it.
local function part()
    return object({
        SetText = function(self, text) self.text = text end,
        SetVisibility = function(self, visibility) self.visibility = visibility end,
        SetRenderOpacity = function(self, opacity) self.opacity = opacity end,
        SetRenderTransform = function() end,
    })
end
local function race_display()
    local widget = object({
        IsShowingExitPopup = false, results = {}, played = 0,
        ["Show Exit Popup"] = function(self) self.IsShowingExitPopup = true end,
        ["On Race Results"] = function(self, failed) self.results[#self.results + 1] = failed end,
        PlayAnimation = function(self, animation) self.played = self.played + 1 end,
        StopAnimation = function() end,
    })
    return setmetatable(widget, { __index = function(self, key)
        rawset(self, key, part())
        return rawget(self, key)
    end })
end
-- The race component of the controller, which opens and closes the display.
local race_component = object({
    opened = 0, closed = 0,
    ["Open Race HUD"] = function(self, race)
        self.opened = self.opened + 1
        if not self["Race HUD Widget Ref"] then self["Race HUD Widget Ref"] = race_display() end
    end,
    ["Close Race HUD"] = function(self)
        self.closed = self.closed + 1
        self["Race HUD Widget Ref"] = nil
    end,
})

-- A part of an obstacle of the game, where the blueprint puts it. As in the
-- game, it only moves and only takes another mesh once it may move.
local function obstacle_part(y, z)
    return object({
        RelativeLocation = { X = 0, Y = y, Z = z }, shown = true,
        SetMobility = function(self, mobility) self.mobility = mobility end,
        K2_SetRelativeLocation = function(self, place) if self.mobility == 2 then self.RelativeLocation = place end end,
        SetStaticMesh = function(self, mesh) if self.mobility == 2 then self.mesh = mesh.path end end,
        SetVisibility = function(self, shown) self.shown = shown end,
        SetCollisionEnabled = function() end,
        SetRelativeScale3D = function(self, scale) self.scale = scale end,
        IsSimulatingPhysics = function() return false end,
    })
end

local function actor(class, location, rotation)
    local result = object({
        class = class, location = location, rotation = rotation,
        K2_GetActorLocation = function(self) return self.location end,
        K2_GetActorRotation = function(self) return self.rotation end,
        GetActorScale3D = function() return { X = 1, Y = 1, Z = 1 } end,
        -- Of a race board.
        SM_InformationBoard_Races_A = object({ SetVisibility = function(self, shown) self.shown = shown end, SetCollisionEnabled = function() end }),
        BlockHorse = object({ SetCollisionEnabled = function() end }),
        Interactable = object({
            K2_SetRelativeLocation = function(self, place) self.place = place end,
            SetInteractionNameText = function(self, text) self.name = text end,
            SetInteractionActionText = function() end,
        }),
        SetActorScale3D = function(self, scale) self.scale = scale end,
        ShowObjective = function() end, SetActorHiddenInGame = function() end, SetActorEnableCollision = function() end,
        K2_DestroyActor = function(self) self.IsValid = function() return false end end,
        -- Of an objective of a race: the arrow over it.
        ArrowPivot = obstacle_part(0, 30),
        OnSetAsCurrent = function(self) self.arrow = true end,
        ["Reset the Objective"] = function(self) self.arrow = false end,
        ProcessJumpingFeedback = function(self) self.knocked = true end,
        BoxJumpingObstacle = object({ ForceUpdateSplines = function(self) self.updated = self.Height end, Splines = array(4), Width = 354.5, Height = 100 }),
        -- Of the game's vertical: two posts, three rails and what holds them.
        SM_JumpPosts_Flag_L_A_0 = obstacle_part(-206.7, 0), SM_JumpPosts_Flag_R_A_0 = obstacle_part(206.2, 0),
        TopRailAnchorPoint = obstacle_part(0, 98.8), TopRail = obstacle_part(0, 0),
        MidRail = obstacle_part(0, 67.5), BottomRail = obstacle_part(0, 35.9),
        StaticMesh = obstacle_part(0, 98.5), SM_JumpPosts_HorisontalBarrier_Holder_A1 = obstacle_part(0, 67), SM_JumpPosts_HorisontalBarrier_Holder_A = obstacle_part(0, 35.1),
        StaticMesh2 = obstacle_part(0, 98.5), StaticMesh1 = obstacle_part(0, 67), SM_JumpPosts_HorisontalBarrier_Holder_A2 = obstacle_part(0, 35.1),
        TextRender = object({ SetHorizontalAlignment = function() end, SetWorldSize = function() end, K2_SetText = function(self, text) self.text = text end }),
    })
    spawned[#spawned + 1] = result
    return result
end
local world = object({ SpawnActor = function(_, class, location, rotation) return actor(class, location, rotation) end })

local commands, loop = {}, nil
function RegisterConsoleCommandHandler(name, callback) commands[name] = callback end
function RegisterHook(path, callback) hooks[path] = callback end
-- The function of the game whose name ends like this, as the mod listens to it.
local function hook(ending)
    for path, callback in pairs(hooks) do
        if path:sub(-#ending) == ending then return callback end
    end
    error("nothing listens to " .. ending)
end
local function feedback_hook(...) return hook("HandleJumpOutcomeFeedback")(...) end
local function parameter(value) return { get = function() return value end, set = function(self, new) self.value = new end } end
function LoopInGameThreadWithDelay(_, callback) loop = callback end
-- The game's message box and what the mod puts into it.
local popup, buttons, list = nil, {}, nil
local function make_popup()
    local size_box = object({ SetContent = function(self, content) self.content = content end, SetMaxDesiredHeight = function() end, ClearMaxDesiredHeight = function() end })
    local message = object({ GetParent = function() return size_box end })
    size_box.content = message
    return object({
        open = true, size_box = size_box, Text_Message = message, WidgetTree = object({}),
        Button_OK = object({ SetVisibility = function(self, visibility) self.visibility = visibility end }),
        ["Set Content"] = function(self, title) self.title = title end,
        ["Set Decline Button"] = function() end,
        ["Set Message"] = function(self, text) self.text = text end,
        DeactivateWidget = function(self)
            self.open = false
            hook("BP_OnDeactivated")(parameter(self))
        end,
    })
end
local layout = object({ ["Push Modal"] = function()
    popup, buttons = make_popup(), {}
    return popup
end })
local library = object({ Create = function()
    local button = object({ WidgetTree = object({ RootWidget = object({ SetWidthOverride = function() end }) }) })
    button["EXTERNAL Set Button Text"] = function(self, text) self.text = text end
    buttons[#buttons + 1] = button
    return button
end })
-- The game's way to write a time, with the text in a table as UE4SS gives it.
local time_library = object({ ["Format Time Long"] = function(_, seconds, _, out)
    local whole = math.floor(seconds + 1e-6)
    local text = string.format("%02d:%02d:%03d", whole // 60, whole % 60, math.floor((seconds - whole) * 1000 + 0.5))
    out.Text = { ToString = function() return text end }
end })
function StaticFindObject(path)
    if path:find("WidgetBlueprintLibrary", 1, true) then return library end
    if path:find("Default__BFL_UserInterface_C", 1, true) then return time_library end
    return object({ path = path, ForEachFunction = function() end })
end
function LoadAsset() end
function IterateGameDirectories() -- as UE4SS lists the folders of the game
    local files = { { __name = "straight.json" }, { __name = "first.json" }, { __name = "notes.txt" } }
    return { Game = { Binaries = { Mods = { EquinoxShowJumping = { courses = { __files = files } } } } } }
end
function StaticConstructObject(class)
    if class.path:find("ScrollBox", 1, true) then
        list = object({ AddChild = function() return object({ SetPadding = function() end }) end })
        return list
    end
    return nil
end
local board = object({
    K2_GetActorLocation = function() return { X = 500, Y = 300, Z = 0 } end,
    K2_GetActorRotation = function() return { Pitch = 0, Yaw = 90, Roll = 0 } end,
    GetActorScale3D = function() return { X = 1, Y = 1, Z = 1 } end,
})
function FindFirstOf(name)
    if name == "WBP_OverallUILayout_C" then return layout end
    if name == "AC_ControllerRace_C" then return race_component end
    return controller
end
function FindAllOf(name) return name == "BP_RaceStartBoard_C" and { board } or nil end
package.loaded.UEHelpers = {
    GetWorld = function() return world end,
    GetGameInstance = function() return object({}) end,
    FindOrAddFName = function(name) return name end,
    GetKismetSystemLibrary = function() return { GetGameTimeInSeconds = function() return clock end } end,
    GetKismetTextLibrary = function() return { Conv_StringToText = function(_, text) return text end } end,
}
local real_print = print
function print(text) printed[#printed + 1] = text end

-- The mod reads its files from two folders above its script.
local file = assert(io.open("runtime/scripts/main.lua", "r"))
local chunk = assert(load(file:read("a"), "@tests/Binaries/Mods/EquinoxShowJumping/scripts/main.lua"))
file:close()
os.remove("tests/Binaries/Mods/EquinoxShowJumping/settings.txt")
os.remove("tests/Binaries/Mods/EquinoxShowJumping/results.csv")
chunk()

local output = { Log = function(_, text) printed[#printed + 1] = "> " .. text end }
local function console(...) commands.esj("", { ... }, output) end

-- Moves the horse to (x, y) metres of the drawing; the anchor is the origin
-- looking along +X of the world, so "up" on the drawing is +X and "right" +Y.
local function ride(x, y, seconds)
    local steps = math.max(1, math.floor(seconds / 0.03))
    local from_x, from_y = horse_position.X, horse_position.Y
    for step = 1, steps do
        clock = clock + seconds / steps
        horse_position = { X = from_x + (y * 100 - from_x) * step / steps, Y = from_y + (x * 100 - from_y) * step / steps, Z = 90 }
        loop()
    end
end

local function expect(condition, what)
    if not condition then
        for _, text in ipairs(printed) do real_print(text) end
        error("FAILED: " .. what, 2)
    end
end

local function last_result()
    local lines = {}
    for line in io.lines("tests/Binaries/Mods/EquinoxShowJumping/results.csv") do lines[#lines + 1] = line end
    return lines[#lines]
end

-- Clicks the button of the list with this text.
local function click(text)
    for _, button in ipairs(buttons) do
        if button.text == text then
            hook("OnButtonClickedEvent__DelegateSignature")(parameter(button))
            return loop()
        end
    end
    local texts = {}
    for _, button in ipairs(buttons) do texts[#texts + 1] = button.text end
    error("FAILED: no button " .. text .. " among: " .. table.concat(texts, ", "), 2)
end

-- The race board next to the arena gets a second point, which opens the list
-- of courses: the game's message box with a button for every course.
console("anchor")
loop()
local point = spawned[1]
expect(#spawned == 1 and point.class.path:find("BP_RaceStartBoard_C", 1, true), "a second point is put at the race board")
expect(point.location.X == 500 and point.rotation.Yaw == 90 and point.SM_InformationBoard_Races_A.shown == false, "it stands where the board stands, without a board to see")
expect(point.Interactable.place.X > 0 and point.Interactable.name == "Show jumping", "the point is on the right of the board and has a name")
expect(hook("CanInteract")(parameter(point), parameter(controller), parameter(horse)) == true, "the point can be used though it has no race")
expect(hook("CanInteract")(parameter(board), parameter(controller), parameter(horse)) == nil, "the board of the game is left alone")
hook("OnClientInteraction")(parameter(board))
loop()
expect(popup == nil, "the board of the game doesn't open the list")
hook("OnClientInteraction")(parameter(point))
loop()
expect(popup and popup.open and popup.title == "Show jumping" and popup.size_box.content == list, "the point opens the list of courses in the game's message box")
expect(#buttons == 1 and buttons[1].text == "Straight", "there is a button for every course, by the name it was given, and none for other files")

-- The course of tests/Binaries/Mods/EquinoxShowJumping/courses/straight.json: start at y = 5, obstacles at
-- 15, 25 and 35, finish at 45, all straight up the drawing.
local used = popup
click("Straight")
expect(not used.open and used.size_box.content == used.Text_Message and used.Button_OK.visibility == 0, "the message box is closed and as the game left it")
table.remove(spawned, 1) -- the point
expect(#spawned == 3 + 3 + 2 + 2, "nothing is said when a course is chosen: 3 obstacles with numbers and 2 lines with signs are in the world, not " .. #spawned)
expect(spawned[1].location.X == 1500 and spawned[1].location.Z == 0, "the first obstacle stands 15 m up the drawing, on the ground")
-- An obstacle is built from its parts, not scaled: the first one is 5 m wide
-- and drawn 1.2 m high, the second one 3 m wide and 0.5 m high, the third one
-- is the game's own of 4 m and 1 m.
local function near(value, wanted) return math.abs(value - wanted) < 0.01 end
local wide, low, plain = spawned[1], spawned[3], spawned[5]
expect(wide.scale == nil and low.scale == nil, "an obstacle isn't scaled")
expect(wide.BoxJumpingObstacle.Height == 125 and wide.BoxJumpingObstacle.updated == 125, "a height is the nearest one of the game's five, and the jump is that high")
expect(near(wide.BoxJumpingObstacle.Width, 454.5) and near(low.BoxJumpingObstacle.Width, 254.5), "the jump is as wide as the obstacle")
expect(near(wide.SM_JumpPosts_Flag_L_A_0.RelativeLocation.Y, -256.7) and near(wide.SM_JumpPosts_Flag_R_A_0.RelativeLocation.Y, 256.2), "the posts of a wide obstacle stand further apart")
expect(wide.TopRail.mesh:find("HorisontalBarrier_5m_A", 1, true) and low.BottomRail.mesh:find("HorisontalBarrier_3m_A", 1, true), "the rails are the game's of that length")
expect(near(wide.TopRailAnchorPoint.RelativeLocation.Z, 123.8) and near(wide.StaticMesh.RelativeLocation.Z, 123.3), "the top rail and what holds it are at the height of the obstacle")
expect(wide.MidRail.shown and wide.BottomRail.shown and near(wide.BottomRail.RelativeLocation.Z, 49.52), "a high obstacle keeps its three rails, further apart")
expect(near(wide.ArrowPivot.RelativeLocation.Z, 55), "the arrow is over a high obstacle")
expect(near(low.TopRailAnchorPoint.RelativeLocation.Z, 48.8) and not low.MidRail.shown and not low.BottomRail.shown and not low.SM_JumpPosts_HorisontalBarrier_Holder_A2.shown, "a very low obstacle has one rail")
expect(plain.TopRail.mesh == nil and plain.TopRailAnchorPoint.mobility == nil and plain.BoxJumpingObstacle.Height == 100 and near(plain.BoxJumpingObstacle.Width, 354.5), "the game's own obstacle is left as it is")

-- What is next has the game's arrow over it; a round is shown in the game's
-- display of a race, which the race component of the controller opens.
local COLLAPSED, HIDDEN, NO_HIT, SELF_NO_HIT = 1, 2, 3, 4 -- ESlateVisibility; 0 is visible
local obstacles = { spawned[1], spawned[3], spawned[5] }
local start_gate, finish_line
for _, item in ipairs(spawned) do
    if item.class.path:find("BP_RaceGate_C", 1, true) then start_gate = item end
    if item.class.path:find("BP_RaceFinishLine_C", 1, true) then finish_line = item end
end
local function marked() -- the one objective with the arrow over it, false for several
    local found, count = nil, 0
    for _, item in ipairs(spawned) do
        if item.arrow then found, count = item, count + 1 end
    end
    if count > 1 then return false end
    return found
end
local function shown() return race_component["Race HUD Widget Ref"] end
local function press_leave()
    hook("InpActEvt_IA_UI_RaceExit_K2Node_EnhancedInputActionEvent_1")(parameter(race_component))
    loop()
end

-- A clear round in 8 seconds.
ride(0, 0, 0.1)
expect(marked() == nil and not shown(), "before a round, there is no arrow and no display")
ride(0, 10, 2.0)
expect(marked() == obstacles[1], "after the start, the game's arrow is over the first obstacle")
local hud = shown()
expect(hud and race_component.opened == 1, "at the start, the game's display of a race is opened")
ride(0, 14, 0.8)
jumping, outcome = true, 4
ride(0, 16, 0.4)
jumping = false
expect(shown() == hud, "it stays over the obstacles")
expect(hud.Text_RaceName.text == "Straight" and hud.Panel_RaceTimer.visibility == NO_HIT, "it shows the name of the course and the timer")
expect(hud.Box_Exit.visibility == SELF_NO_HIT and hud.Box_Reset.visibility == HIDDEN, "it offers the key to leave, not the one to start again")
expect(hud.Text_RaceTime.text:match("^00:02:%d%d%d$"), "the time of the round runs on it as the game writes it, not: " .. tostring(hud.Text_RaceTime.text))
expect(hud.played == 0 and hud.Panel_GateTime.visibility == nil, "a clear obstacle shows no banner and no time")
expect(marked() == obstacles[2], "the arrow moves on to the second obstacle")
ride(0, 24, 1.6)
jumping, outcome = true, 5
ride(0, 26, 0.4)
jumping = false
ride(0, 34, 1.6)
jumping, outcome = true, 4
ride(0, 36, 0.4)
jumping = false
expect(marked() == nil and not start_gate.arrow and not finish_line.arrow, "after the last obstacle, there is no arrow: the finish has none")
ride(0, 46, 2.0)
local result = last_result()
expect(result:find(",straight,finished,8.00,0,0,0,0,0", 1, true), "a clear round in 8.00 s, not: " .. result)
expect(shown() == hud and hud.Panel_RaceTimer.visibility == HIDDEN and hud.Text_RaceName.visibility == HIDDEN and #hud.results == 0, "at the finish, the display goes but for the result")
expect(hud.Text_GateTime.text == "00:08:000" and hud.Text_GateTime.visibility == SELF_NO_HIT, "the result is the time of the round, not: " .. tostring(hud.Text_GateTime.text))
expect(hud.Panel_Penalty.visibility == COLLAPSED and hud.Text_GateTimeDelta.text == "Clear round", "a clear round has no banner of a penalty")

-- A knockdown, a refusal, an obstacle on the ground, and over the time allowed.
ride(0, 0, 1)
ride(0, 14, 3)
expect(shown() ~= hud and race_component.closed == 1, "a new round has a new display")
jumping, outcome = true, 3
ride(0, 16, 0.4)
jumping, outcome = false, 0
expect(spawned[1].knocked, "the rail of the first obstacle falls")
hud = shown()
expect(hud and hud.Text_PenaltyTime.text == "Knockdown +4" and hud.Panel_Penalty.visibility == 0 and hud.played == 1, "a knockdown is shown in the game's banner of a penalty, which fades")
expect(hud.Text_GateTime.visibility == COLLAPSED and hud.Text_GateTimeDelta.visibility == COLLAPSED, "the banner comes without the time at the obstacle")
ride(0, 24, 2)
feedback_hook({ get = function() return jumping_component end }, { get = function() return 2 end })
ride(0, 20, 2)
expect(hud.Text_PenaltyTime.text == "Refusal +4" and hud.played == 2, "a refusal is shown in the banner")
ride(0, 24, 2)
jumping, outcome = true, 4
ride(0, 26, 0.4)
jumping = false
ride(0, 36, 3)
expect(hud.Text_PenaltyTime.text == "Not jumped +4" and hud.played == 3, "an obstacle passed on the ground is shown in the banner")
ride(0, 46, 10)
result = last_result()
expect(result:find(",finished,", 1, true) and result:find(",12,1,13,2,1", 1, true), "a knockdown, a refusal, an obstacle on the ground, and 1 fault for the time, not: " .. result)
expect(hud.Text_PenaltyTime.text == "13 faults" and hud.Panel_Penalty.visibility == 0, "the faults of the round are in the banner under its time")

-- The finish doesn't count before the last obstacle; three refusals eliminate.
ride(0, 0, 1)
ride(0, 10, 2)
ride(5, 10, 1)
ride(5, 50, 4)
ride(0, 50, 1)
expect(last_result() == result, "riding around the obstacles is no round")
for _ = 1, 3 do
    feedback_hook({ get = function() return jumping_component end }, { get = function() return 1 end })
    ride(0, 50, 3.5)
end
expect(last_result():find(",eliminated,", 1, true), "three refusals eliminate")
hud = shown()
expect(hud and hud.Text_PenaltyTime.text == "Eliminated" and hud.Text_GateTime.visibility == COLLAPSED, "an elimination is in the banner, without a time")
ride(0, 50, 11)
expect(not shown(), "the result closes by itself")

-- The key to leave a race: the first press asks, the second one leaves.
result = last_result()
press_leave()
expect(not shown(), "without a display, the key does nothing")
ride(0, 0, 2)
ride(0, 14, 2.8)
jumping, outcome = true, 4
ride(0, 16, 0.4)
jumping = false
hud = shown()
press_leave()
expect(shown() == hud and hud.IsShowingExitPopup and marked() == obstacles[2], "the first press asks, and the round goes on")
press_leave()
expect(not shown() and marked() == nil, "the second press ends the round and closes the display")
ride(0, 46, 6)
expect(last_result() == result, "a round that was left has no result")

-- The arena from its corners: 20 m wide (y of the world), 40 m long (x), its
-- middle at 30 m, entered in no order, the last one looking down the long side.
for _, corner in ipairs({ { 1000, -1000 }, { 5000, 1000 }, { 5000, -1000 }, { 1000, 1000 } }) do
    horse_position = { X = corner[1], Y = corner[2], Z = 90 }
    console("corner")
end
local sized
for _, line in ipairs(printed) do sized = sized or line:find("20.0 m wide and 40.0 m long", 1, true) end
expect(sized, "four corners give the size of the arena")
expect(printed[#printed]:find("Outside of the arena", 1, true) and printed[#printed]:find("the finish", 1, true), "what stands outside of the arena is named, not: " .. printed[#printed])
local settings = io.open("tests/Binaries/Mods/EquinoxShowJumping/settings.txt"):read("a")
expect(settings:find("anchor_x=3000.0", 1, true) and settings:find("anchor_yaw=0.00", 1, true) and settings:find("arena_length=40.0", 1, true), "the middle and the heading of the arena are remembered: " .. settings)

-- Leaving the measured arena ends the round, without a result. The course now
-- stands around the middle at 30 m: its start is 35 m up the world.
result = last_result()
ride(0, 30, 2)
ride(0, 36, 1)
ride(11, 36, 1)
local function said(text)
    for _, line in ipairs(printed) do if line:find(text, 1, true) then return true end end
end
expect(not said("left the arena"), "the round goes on up to 2 m past the edge of the arena")
ride(13, 36, 1)
expect(said("You left the arena: the round is over"), "leaving the arena ends the round with a message")
expect(last_result() == result, "a round that was left has no result")

console("menu")
loop()
expect(#buttons == 2 and buttons[1].text == "Straight  (built)" and buttons[2].text == "No course", "the list says which course is built and offers to take it away")
click("No course")
for _, item in ipairs(spawned) do expect(not item:IsValid(), "everything is removed with the course") end
expect(point:IsValid(), "the point at the board stays")
settings = io.open("tests/Binaries/Mods/EquinoxShowJumping/settings.txt"):read("a")
expect(not settings:find("course=", 1, true), "no course is remembered")
real_print("simulate.lua: all passed")
