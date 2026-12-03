-- Rides a course without the game: the functions of UE4SS and the objects of
-- the game are replaced by stand-ins, then main.lua is run as the game would.
--
--   lua tests/simulate.lua                        from the root of the repository, Lua 5.4
--   lua -e "SCREEN = true" tests/simulate.lua     with the text on the screen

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
    PlayerCameraManager = object({ GetCameraLocation = function() return { X = -500, Y = 0, Z = 300 } end }),
})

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
        K2_AttachToActor = function(self, parent) self.parent = parent end,
        K2_SetActorRelativeLocation = function() end, K2_SetActorRotation = function() end,
        ProcessJumpingFeedback = function(self) self.knocked = true end,
        BoxJumpingObstacle = object({ ForceUpdateSplines = function() end, Splines = array(4) }),
        TopRail = object({ IsSimulatingPhysics = function() return false end }),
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
function StaticFindObject(path)
    if path:find("WidgetBlueprintLibrary", 1, true) then return library end
    return object({ path = path })
end
function LoadAsset() end
function IterateGameDirectories() -- as UE4SS lists the folders of the game
    local files = { { __name = "straight.json" }, { __name = "first.json" }, { __name = "notes.txt" } }
    return { Game = { Binaries = { Mods = { EquinoxShowJumping = { courses = { __files = files } } } } } }
end
-- With SCREEN set before this file runs, the engine's widgets are there:
-- stand-ins that take every call and remember the text they were given.
local screen_text = nil
function StaticConstructObject(class)
    if class.path:find("ScrollBox", 1, true) then
        list = object({ AddChild = function() return object({ SetPadding = function() end }) end })
        return list
    end
    return nil -- no widgets: the text is shown over the horse
end
if SCREEN then
    local without_widgets = StaticConstructObject
    function StaticConstructObject(class)
        if class.path:find("ScrollBox", 1, true) then return without_widgets(class) end
        local widget
        widget = object(setmetatable({ SetText = function(_, text) screen_text = text end }, { __index = function(_, key)
            if key == "Font" then return {} end
            return function() return widget end
        end }))
        return widget
    end
end
local board = object({
    K2_GetActorLocation = function() return { X = 500, Y = 300, Z = 0 } end,
    K2_GetActorRotation = function() return { Pitch = 0, Yaw = 90, Roll = 0 } end,
    GetActorScale3D = function() return { X = 1, Y = 1, Z = 1 } end,
})
function FindFirstOf(name) return name == "WBP_OverallUILayout_C" and layout or controller end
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
expect(math.abs(spawned[1].scale.Z - 1.2) < 1e-9, "an obstacle of 1.2 m is scaled")

-- A clear round in 8 seconds.
ride(0, 0, 0.1)
ride(0, 14, 2.8)
jumping, outcome = true, 4
ride(0, 16, 0.4)
jumping = false
ride(0, 24, 1.6)
jumping, outcome = true, 5
ride(0, 26, 0.4)
jumping = false
ride(0, 34, 1.6)
jumping, outcome = true, 4
ride(0, 36, 0.4)
jumping = false
ride(0, 46, 2.0)
local text_over_horse
for _, item in ipairs(spawned) do if item.parent == horse then text_over_horse = item end end
if SCREEN then
    expect(not text_over_horse and screen_text:find("CLEAR ROUND", 1, true), "the result is shown on the screen")
else
    expect(text_over_horse and text_over_horse.TextRender.text:find("CLEAR ROUND", 1, true), "without widgets, the result is shown over the horse")
end
local result = last_result()
expect(result:find(",straight,finished,8.00,0,0,0,0,0", 1, true), "a clear round in 8.00 s, not: " .. result)

-- A knockdown, a refusal, an obstacle on the ground, and over the time allowed.
ride(0, 0, 1)
ride(0, 14, 3)
jumping, outcome = true, 3
ride(0, 16, 0.4)
jumping, outcome = false, 0
expect(spawned[1].knocked, "the rail of the first obstacle falls")
ride(0, 24, 2)
feedback_hook({ get = function() return jumping_component end }, { get = function() return 2 end })
ride(0, 20, 2)
ride(0, 24, 2)
jumping, outcome = true, 4
ride(0, 26, 0.4)
jumping = false
ride(0, 36, 3)
ride(0, 46, 10)
result = last_result()
expect(result:find(",finished,", 1, true) and result:find(",12,1,13,2,1", 1, true), "a knockdown, a refusal, an obstacle on the ground, and 1 fault for the time, not: " .. result)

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
