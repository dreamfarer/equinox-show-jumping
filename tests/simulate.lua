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
local cpu = 0 -- what os.clock gives: the mod waits by it
function os.clock() return cpu end
local horse_position = { X = 0, Y = 0, Z = 90 }
local player_position, camera_yaw, on_foot = { X = 0, Y = 0, Z = 90 }, 0, false
-- Where the camera is and looks: in first person, where the head of the player is.
local camera_back, camera_up, camera_pitch = 0, 75, -10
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
    GetRider = function() return not on_foot and object({}) or nil end,
})
local character = object({
    K2_GetActorLocation = function() return player_position end,
    K2_GetActorRotation = function() return { Yaw = 0 } end,
    CapsuleComponent = object({ GetScaledCapsuleHalfHeight = function() return 90 end }),
})
-- The game gives every controller a name that it gives to nothing else: the
-- one of another world has another one.
local controller_name = "BP_PlayerController_C_2147481483"
local controller = object({
    GetFName = function() return { ToString = function() return controller_name end } end,
    OwnedMountCharacter = horse,
    PlayerCharacter = character,
    PlayerCameraManager = object({
        GetCameraRotation = function() return { Pitch = camera_pitch, Yaw = camera_yaw, Roll = 0 } end,
        GetCameraLocation = function()
            local heading = math.rad(camera_yaw)
            return { X = player_position.X - math.cos(heading) * camera_back, Y = player_position.Y - math.sin(heading) * camera_back, Z = player_position.Z + camera_up }
        end,
    }),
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
        -- As in the game, an actor only moves once its root may move.
        RootComponent = object({ SetMobility = function(self, mobility) self.mobility = mobility end }),
        K2_SetActorLocation = function(self, place)
            if self.RootComponent.mobility == 2 then self.location = place end
        end,
        K2_SetActorLocationAndRotation = function(self, place, turn)
            if self.RootComponent.mobility == 2 then self.location, self.rotation = place, turn end
        end,
        -- Of a race board.
        SM_InformationBoard_Races_A = object({ SetVisibility = function(self, shown) self.shown = shown end, SetCollisionEnabled = function() end }),
        BlockHorse = object({ SetCollisionEnabled = function() end }),
        Interactable = object({
            K2_SetRelativeLocation = function(self, place) self.place = place end,
            SetInteractionNameText = function(self, text) self.name = text end,
            SetInteractionActionText = function(self, text) self.action = text end,
            -- The game's card of a point reads its text when the point is shown;
            -- a point that is hidden has no card.
            SetHideWidget = function(self, hide) self.shown = not hide and self.action or nil end,
        }),
        SetActorScale3D = function(self, scale) self.scale = scale end,
        ShowObjective = function() end, SetActorHiddenInGame = function(self, hidden) self.hidden = hidden end,
        SetActorEnableCollision = function(self, enabled) self.collision = enabled end,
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
        -- Of a mesh actor of the engine. As in the game, it only takes a mesh once it may move.
        StaticMeshComponent = object({
            SetMobility = function(self, mobility) self.mobility = mobility end,
            SetStaticMesh = function(self, mesh) if self.mobility == 2 then self.mesh = mesh.path end end,
            SetMaterial = function(self, _, material) self.material = material.path end,
            SetCastShadow = function(self, cast) self.shadow = cast end,
            SetReceivesDecals = function(self, receives) self.decals = receives end,
        }),
    })
    spawned[#spawned + 1] = result
    return result
end
local world = object({ SpawnActor = function(_, class, location, rotation) return actor(class, location, rotation) end })

local commands, loop = {}, nil
function RegisterConsoleCommandHandler(name, callback) commands[name] = callback end
local game = {} -- the game as the mod finds it when it starts, see below
-- `game.unknown` is a function that this game doesn't have.
function RegisterHook(path, callback)
    if path == game.unknown then error("no function with that name was found") end
    hooks[path] = callback
end
-- The function of the game whose name ends like this, as the mod listens to it.
local function hook(ending)
    for path, callback in pairs(hooks) do
        if path:sub(-#ending) == ending then return callback end
    end
    error("nothing listens to " .. ending)
end
local function feedback_hook(...) return hook("HandleJumpOutcomeFeedback")(...) end
local function parameter(value) return { get = function() return value end, set = function(self, new) self.value = new end } end
-- The game draws frames between the ticks of the mod, and UE4SS calls it on those too.
local frame = function() end
function LoopInGameThreadAfterFrames(_, callback) frame = callback end
-- The loops that UE4SS runs for the mod, by what it knows each by. `loop` is
-- the one that was begun last, while it runs.
local loops, begun = {}, 0
function LoopInGameThreadWithDelay(_, callback)
    begun = begun + 1
    local function run()
        frame()
        cpu = cpu + 0.03
        callback()
        frame()
    end
    loops[begun], loop = run, run
    return begun
end
-- A loop that was ended isn't called again.
function CancelDelayedAction(handle)
    if loops[handle] == loop then loop = nil end
    loops[handle] = nil
end
-- The game's message box and what the mod puts into it.
local popup, buttons, list, field = nil, {}, nil, nil
local function make_popup()
    local size_box = object({
        -- As a panel of the game: what it is given is taken out of where it was.
        SetContent = function(self, content)
            self.content, content.parent = content, self
            -- The game's header writes its `Label` when it gets on the screen.
            for _, child in ipairs(content.children or {}) do
                if child.header then child.label = child.Label or "LABEL" end
            end
            return object({ SetVerticalAlignment = function() end })
        end,
        SetMaxDesiredHeight = function(self, height) self.height = height end, ClearMaxDesiredHeight = function() end,
        SetMaxDesiredWidth = function(self, width) self.width = width end, ClearMaxDesiredWidth = function(self) self.width = nil end,
    })
    local message = object({ GetParent = function(self) return self.parent end })
    size_box.content, message.parent = message, size_box
    return object({
        open = true, size_box = size_box, Text_Message = message, WidgetTree = object({}),
        Button_OK = object({ SetVisibility = function(self, visibility) self.visibility = visibility end }),
        ["Set Content"] = function(self, title, text) self.title, self.text = title, text end,
        ["Set Accept Button"] = function(self, text) self.accept = text end,
        ["Set Decline Button"] = function(self, text) self.decline = text end,
        ["Set Message"] = function(self, text) self.text = text end,
        IsActivated = function(self) return self.open end,
        -- What the game's box runs when it closes: it writes its own header and
        -- buttons. UE4SS calls who listens to it afterwards.
        BP_OnDeactivated = function(self)
            self.title, self.decline = "Are you sure?", "NO"
            hook("BP_OnDeactivated")(parameter(self))
        end,
        DeactivateWidget = function(self)
            self.open = false
            self:BP_OnDeactivated()
        end,
    })
end
local layout = object({ ["Push Modal"] = function()
    popup, buttons = make_popup(), {}
    return popup
end })
local library = object({ Create = function(_, _, class)
    if class.path:find("WBP_General_InputField", 1, true) then
        -- The game's text field: what is typed is its text.
        field = object({
            text = "", Field_Input = object({ SetKeyboardFocus = function(self) self.focused = true end }),
            GetInputText = function(self) return { ToString = function() return self.text end } end,
            ["Set Text"] = function(self, text) self.text = text end,
        })
        return field
    end
    if class.path:find("WBP_Settings_Divider", 1, true) then
        -- The game's header over a part of its settings.
        return object({ header = true, SetLabel = function(self, text) self.label = text end })
    end
    local button = object({
        WidgetTree = object({ RootWidget = object({ SetWidthOverride = function() end }) }),
        GeneralButton = object({ SetBackgroundColor = function(self, colour) self.colour = colour end }),
    })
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
-- The game as the mod finds it when it starts: `version` is the game's
-- settings object of its version, and `menu` the HUD of its main menu while
-- the player is there. `missing` is an object that this game doesn't have.
-- That settings object, of a game that names this build and version.
function game.says(build, version)
    local major, minor, hotfix = version:match("^(%d+)%.(%d+)%.(%d+)$")
    return object({ Build = { ToString = function() return build end },
        Major = tonumber(major), Minor = tonumber(minor), Hotfix = tonumber(hotfix) })
end
function StaticFindObject(path)
    if path:find("Default__GameVersion", 1, true) and game.version then return game.version end
    if path == game.missing then return object({ IsValid = function() return false end }) end
    if path:find("WidgetBlueprintLibrary", 1, true) then return library end
    if path:find("Default__BFL_UserInterface_C", 1, true) then return time_library end
    return object({ path = path, ForEachFunction = function() end })
end
function LoadAsset() end
-- A file of Lua, as Lua reads it: the script of the mod is the only one.
function loadfile(path)
    game.loaded = path
    return load(game.source, "@" .. path)
end
function IterateGameDirectories() -- as UE4SS lists the folders of the game
    local files = { { __name = "straight.json" }, { __name = "first.json" }, { __name = "notes.txt" } }
    return { Game = { Binaries = { Mods = { EquinoxShowJumping = { courses = { __files = files } } } } } }
end
function StaticConstructObject(class)
    if class.path:find("ScrollBox", 1, true) then
        list, buttons = object({ children = {}, AddChild = function(self, child)
            self.children[#self.children + 1] = child
            child.parent = self
            return object({ SetPadding = function() end })
        end }), {}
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
    if name == "BP_EntryHUD_C" then return game.menu end
    if name == "WBP_OverallUILayout_C" then return layout end
    if name == "AC_ControllerRace_C" then return race_component end
    return controller
end
-- The race boards that are in the world: those of the game, and as in the
-- game, those that the mod has put there, which are boards too.
local boards = { board }
function FindAllOf(name)
    if name ~= "BP_RaceStartBoard_C" then return nil end
    local found = {}
    for _, item in ipairs(boards) do found[#found + 1] = item end
    for _, item in ipairs(spawned) do
        if item:IsValid() and item.class.path:find(name, 1, true) then found[#found + 1] = item end
    end
    return found
end
package.loaded.UEHelpers = {
    GetWorld = function() return world end,
    -- The game instance knows its players, and a player their controller.
    GetGameInstance = function()
        return object({ LocalPlayers = { GetArrayNum = function() return 1 end, object({ PlayerController = controller }) } })
    end,
    FindOrAddFName = function(name) return name end,
    GetKismetSystemLibrary = function() return { GetGameTimeInSeconds = function() return clock end } end,
    GetKismetTextLibrary = function() return { Conv_StringToText = function(_, text) return text end } end,
}
local real_print = print
function print(text) printed[#printed + 1] = text end

-- The mod reads its files from two folders above its script.
local file = assert(io.open("runtime/scripts/main.lua", "r"))
game.source = file:read("a")
local chunk = assert(load(game.source, "@tests/Binaries/Mods/EquinoxShowJumping/scripts/main.lua"))
file:close()
-- The mod only starts in the game it was tried with: the game of the test
-- names the version and the build that main.lua was made for.
game.made_for = assert(game.source:match('\n    local MADE_FOR = "(%d+%.%d+%.%d+)"'), "main.lua names the version of the game it was made for")
game.build = assert(game.source:match('\n    local BUILDS = { %["([^"]+)"%] = true'), "main.lua names the build of the game it was tried with")
game.version = game.says(game.build, game.made_for)
local MOD = "tests/Binaries/Mods/EquinoxShowJumping/"
os.remove(MOD .. "settings.txt")
os.remove(MOD .. "results.csv")
os.remove(MOD .. "notice.txt")
-- What a run that failed has left of the courses it makes.
for _, name in ipairs({ "my-course", "derby", "grand-prix", "grand-prix-2" }) do
    os.remove(MOD .. "courses/" .. name .. ".json")
    os.remove(MOD .. "courses/" .. name .. ".json.tmp")
end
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
-- What the list in the message box shows, from the top: the game's headers in
-- brackets, its buttons with the colour of those that have one, and a note,
-- which is the text of the box, in parentheses.
local function rows()
    local found = {}
    for index, child in ipairs(list.children) do
        if child.header then
            found[index] = "[" .. tostring(child.label) .. "]"
        elseif child == popup.Text_Message then
            found[index] = "(" .. tostring(popup.text) .. ")"
        elseif child == field then
            found[index] = "<" .. child.text .. ">" -- the text field and what is in it
        else
            local colour = child.GeneralButton.colour
            found[index] = child.text .. (colour and (colour.G > colour.R and " {teal}" or " {red}") or "")
        end
    end
    return table.concat(found, " | ")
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
expect(#buttons == 4 and buttons[1].text == "Straight", "there is a button for every course, by the name it was given, and none for other files")
-- The list is in parts under the game's headers; what deletes is red; the
-- menu itself explains nothing.
expect(rows() == "[Choose a course] | Straight | [More] | How it works | New course | Delete a course {red}",
    "without a chosen course, one can be chosen, made or deleted, and a page says how it works, not: " .. rows())
expect(popup.Text_Message.parent ~= list and popup.size_box.height == 560, "the list has no note, and is scrolled when it is long")
-- How a round is ridden and a course is built is said on a page of its own,
-- in the text of the box with the game's own style for what is bold, over
-- the button that goes back.
click("How it works")
expect(popup.open and popup.title == "How it works" and popup.size_box.content == list and #buttons == 1 and buttons[1].text == "Back",
    "the page is shown in the same box, with the button to go back")
expect(#list.children == 2 and list.children[1] == popup.Text_Message and popup.Text_Message.parent == list and popup.size_box.height == 560,
    "its text is in the list over that button, which is scrolled when it is long")
-- A long text would be one line on its first frame, and the box as wide.
expect(popup.Text_Message.WrapTextAt == 520 and popup.size_box.width == 582, "the text ends its lines within the box, which is as wide as the game's and no wider")
expect(popup.text:find("<Highlight>Riding a round</>\r\n", 1, true) == 1 and popup.text:find("\r\n\r\n<Highlight>Building a course</>\r\n", 1, true),
    "the page has a part on riding a round and one on building a course, not: " .. popup.text)
expect(popup.text:find("order of their numbers", 1, true) and popup.text:find("Get off your horse", 1, true) and popup.text:find("white arrow", 1, true)
    and popup.text:find("Every change is saved at once.", 1, true), "it says in which order to jump, that a course is built on foot and that there is nothing to save by hand")
click("Back")
expect(popup.open and popup.title == "Show jumping" and #buttons == 4 and rows():find("^%[Choose a course%] | Straight | "), "the button to go back shows the menu of the board again")

-- The course of tests/Binaries/Mods/EquinoxShowJumping/courses/straight.json: start at y = 5, obstacles at
-- 15, 25 and 35, finish at 45, all straight up the drawing.
local used = popup
click("Straight")
-- The game fades a box out: it shows what it showed, not the game's own header.
expect(not used.open and used.title == "Show jumping" and used.decline == "Close" and used.size_box.content ~= used.Text_Message and used.Button_OK.visibility == 1,
    "the message box is closed, and says what it said while the game takes it off the screen, not: " .. tostring(used.title))
for _ = 1, 20 do loop() end
expect(used.size_box.content == used.Text_Message and used.Text_Message.parent == used.size_box and used.Button_OK.visibility == 0,
    "once it is gone, it is as the game left it, with its text back in its place")
expect(used.title == "Are you sure?" and used.decline == "NO" and used.Text_Message.WrapTextAt == 0 and used.size_box.width == nil,
    "with the game's own header, buttons and width, not: " .. tostring(used.title))
table.remove(spawned, 1) -- the point
-- Each of them is followed by the two parts of its arrow on the ground.
expect(#spawned == (3 + 3 + 2 + 2) * 2 and spawned[3].class.path:find("StaticMeshActor", 1, true) and spawned[4].class.path:find("StaticMeshActor", 1, true),
    "nothing is said when a course is chosen: 3 obstacles with numbers and 2 lines with signs are in the world, each with its arrow, not " .. #spawned)
expect(spawned[3].hidden == true and spawned[4].hidden == true and spawned[1].hidden == false, "the arrows on the ground are hidden from a rider, the obstacles aren't")
expect(spawned[1].location.X == 1500 and spawned[1].location.Z == 0, "the first obstacle stands 15 m up the drawing, on the ground")
-- An obstacle is built from its parts, not scaled: the first one is 5 m wide
-- and drawn 1.2 m high, the second one 3 m wide and 0.5 m high, the third one
-- is the game's own of 4 m and 1 m.
local function near(value, wanted) return math.abs(value - wanted) < 0.01 end
local wide, low, plain = spawned[1], spawned[5], spawned[9]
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
local obstacles = { spawned[1], spawned[5], spawned[9] }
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
local function texts()
    local found = {}
    for index, button in ipairs(buttons) do found[index] = button.text end
    return table.concat(found, " | ")
end
expect(rows() == "[Choose a course] | Straight  (built) {teal} | [In the arena: Straight] | Rename | Rules | Clear the arena | [More] | How it works | New course | Delete a course {red}",
    "the course that is built has the colour for it and a part of the menu for what can be done with it, not: " .. rows())
click("Clear the arena")
for _, item in ipairs(spawned) do expect(not item:IsValid(), "everything is removed with the course") end
expect(point:IsValid(), "the point at the board stays")
settings = io.open("tests/Binaries/Mods/EquinoxShowJumping/settings.txt"):read("a")
expect(not settings:find("course=", 1, true), "no course is remembered")

---------------------------------------------------------------------------
-- Making and changing a course in the game
---------------------------------------------------------------------------

local function file_text(name) -- the file of a course, nil if there is none
    local found = io.open(MOD .. "courses/" .. name .. ".json", "r")
    if not found then return nil end
    local text = found:read("a")
    found:close()
    return text
end
local function saved_settings()
    local found = io.open(MOD .. "settings.txt", "r")
    local text = found:read("a")
    found:close()
    return text
end
-- The obstacles in the file of a course, as it writes them: a line each.
local function obstacle_lines(name)
    local found = {}
    for line in (file_text(name) or ""):gmatch("[^\n]+") do
        if line:find('"type"', 1, true) then found[#found + 1] = line:match("^%s*(.-),?$") end
    end
    return found
end
local function obstacle_line(x, y, rotation, width, height, direction)
    return string.format('{ "type": "vertical", "x": %s, "y": %s, "rotation": %s, "width": %s, "height": %s, "direction": "%s" }',
        x, y, rotation, width, height, direction or "forward")
end
-- What stands in the world of the class with this name.
local function standing(name)
    local found = {}
    for _, item in ipairs(spawned) do
        if item:IsValid() and item.class.path:find(name, 1, true) then found[#found + 1] = item end
    end
    return found
end
local OBSTACLE, LABEL = "BP_JumpingObstacle_Vertical_C", "TextRenderActor"
-- The one that stands at (x, y) metres of the drawing, whose middle is 30 m
-- up the world since the arena was measured.
local function standing_at(name, x, y)
    for _, item in ipairs(standing(name)) do
        if near(item.location.X, 3000 + y * 100) and near(item.location.Y, x * 100) then return item end
    end
end
-- The arrow on the ground around (x, y) metres of the drawing: a shaft and
-- the game's triangle at its end, which has its point 32.6 cm down its own Y.
-- Returns where the shaft lies and where the triangles point to, in metres
-- of the drawing, and the parts.
local MESH = "StaticMeshActor"
local function arrow_at(x, y)
    local function tenth(value)
        value = math.floor(value * 10 + 0.5) / 10
        return string.format("%.1f", value == 0 and 0 or value)
    end
    local shaft, points, parts = "no shaft", {}, {}
    for _, item in ipairs(standing(MESH)) do
        local at_x, at_y = item.location.Y / 100, (item.location.X - 3000) / 100
        if (at_x - x) ^ 2 + (at_y - y) ^ 2 < 1.6 ^ 2 then
            parts[#parts + 1] = item
            local yaw = math.rad(item.rotation.Yaw)
            if tostring(item.StaticMeshComponent.mesh):find("ChevronArrow", 1, true) then
                local reach = 0.326 * item.scale.Y
                points[#points + 1] = tenth(at_x - math.cos(yaw) * reach) .. " " .. tenth(at_y + math.sin(yaw) * reach)
            else
                local half = item.scale.X / 2
                shaft = "from " .. tenth(at_x - math.sin(yaw) * half) .. " " .. tenth(at_y - math.cos(yaw) * half)
                    .. " to " .. tenth(at_x + math.sin(yaw) * half) .. " " .. tenth(at_y + math.cos(yaw) * half)
            end
        end
    end
    return shaft .. ", points to " .. table.concat(points, " and "), parts
end
local function close_box() -- the button of the message box that closes it
    popup:DeactivateWidget()
    loop()
end
local function enter(text) -- types into the text field and presses Enter
    field.text = text
    hook("OnEditableTextCommittedEvent__DelegateSignature")(parameter(field), parameter(text), parameter(1))
    loop()
end
local function type_in(text) -- types into the text field, without the Enter key
    field.text = text
end
local function wait(seconds)
    for _ = 1, math.ceil(seconds / 0.03) do loop() end
end
-- The menu of the board, once the game is through with the last box.
local function open_menu()
    wait(0.5)
    console("menu")
    loop()
end

-- A course is made at the board. Its name is asked for in the game's text
-- field, in the message box: the Enter key takes it, and so does the button
-- under the field. The box stays open for what comes next.
open_menu()
expect(texts() == "Straight | How it works | New course | Delete a course", "without a course, one can be chosen, made or deleted, not: " .. texts())
click("New course")
expect(popup.open and popup.title == "New course" and popup.size_box.content == list and rows() == "<> | Create | Back",
    "the name of a new course is asked for in the game's text field, over the button that makes the course and the one that goes back, not: " .. rows())
expect(popup.decline == "Close" and popup.Button_OK.visibility == 1 and popup.accept == nil, "the box itself has its button to close it only")
expect(field.ButtonVariable == "Name of the course", "the empty field says what is asked for")
for _ = 1, 10 do loop() end
expect(field.Field_Input.focused, "the cursor is in the field without a click")
enter("   ")
expect(popup.open and popup.text == "A course needs a name." and popup.size_box.content == popup.Text_Message, "without a name, no course is made and the box says why")
expect(popup.Button_OK.visibility == 1, "a message has the button to close it only")
close_box()
-- The game fades a box out, and would put one that is opened in that time on
-- top of it: the next menu waits until the box is gone.
local same = popup
console("menu")
loop()
expect(popup == same and not popup.open, "a menu isn't opened while the game takes the last box off the screen")
expect(same.title == "Show jumping" and same.text == "A course needs a name." and same.decline == "Close" and same.Button_OK.visibility == 1,
    "a box that is closed by its own button says what it said until it is gone, not: " .. tostring(same.title))
wait(0.5)
expect(popup ~= same and popup.open and popup.title == "Show jumping", "it is opened when that box is gone")
click("New course")
click("Back")
expect(popup.open and popup.title == "Show jumping" and texts() == "Straight | How it works | New course | Delete a course", "the button to go back shows the menu of the board again, not: " .. texts())
click("New course")
same = popup
type_in("My Course!")
click("Create")
expect(file_text("my-course") == [[
{
  "version": 1,
  "name": "My Course!",
  "start": { "x": 0, "y": -16, "rotation": 0, "width": 4 },
  "finish": { "x": 0, "y": 16, "rotation": 0, "width": 4 },
  "obstacles": [],
  "rules": { "timeAllowed": 90, "knockdownFaults": 4, "refusalFaults": 4, "refusalsToEliminate": 3, "timeFaultSeconds": 4 }
}
]], "the button under the field makes the course: it is saved with a start and a finish near the ends of the arena, not: " .. tostring(file_text("my-course")))
expect(file_text("my-course.json") == nil and not io.open(MOD .. "courses/my-course.json.tmp", "r"), "nothing else is left in the courses folder")
expect(saved_settings():find("course=my-course\n", 1, true), "the new course is the chosen one")
expect(popup == same and not popup.open, "the box closes without a word, as after a course was chosen: how a course is built is said on the page of the board")
expect(#standing(OBSTACLE) == 0 and #standing(LABEL) == 2 and standing_at("BP_RaceGate_C", 0, -16) and standing_at("BP_RaceFinishLine_C", 0, 16),
    "its start and its finish stand in the arena")

-- A round is ridden over obstacles: without one, the start starts nothing.
local function started()
    local count = 0
    for _, line in ipairs(printed) do
        if line:find("The round has started", 1, true) then count = count + 1 end
    end
    return count
end
local rounds = started()
ride(0, 12, 0.5)
ride(0, 16, 1)
expect(started() == rounds and not shown(), "a course without obstacles has no round")

-- The course is changed on foot, in the arena: a point of the game goes with
-- the player. On foot at (x, y) metres of the drawing, the camera looking
-- along `yaw` of the world: 0 is up the drawing, 90 to its right. In first
-- person the camera is 165 cm over the ground: 30 degrees down, it looks at
-- the ground 2.9 m in front of the player.
camera_pitch = -30
local function stand(x, y, yaw)
    on_foot = true
    player_position = { X = 3000 + y * 100, Y = x * 100, Z = 90 }
    camera_yaw = yaw or 0
    loop()
end
local function can_use(item)
    return hook("CanInteract")(parameter(item), parameter(controller), parameter(character)) == true
end
stand(0, 0)
local tool = standing("BP_RaceStartBoard_C")[1]
expect(#standing("BP_RaceStartBoard_C") == 1 and tool.SM_InformationBoard_Races_A.shown == false, "on foot in the arena, there is a second point without a board to see")
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "who looks at the ground in front of them is offered to place an obstacle, on the card of the game")
local function hidden_arrows()
    local count = 0
    for _, item in ipairs(standing(MESH)) do
        if item.hidden then count = count + 1 end
    end
    return count
end
expect(#standing(MESH) == 4 and hidden_arrows() == 0, "on foot, the arrows on the ground are shown")
-- The ground counts within 10 m of the player, and a metre further once it
-- is offered: 9 degrees down is 10.4 m away, 8 are 11.7 m, 10 are 9.4 m.
local function look(pitch, x, y, yaw)
    camera_pitch = pitch
    stand(x or 0, y or 0, yaw)
end
look(-9)
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "what is offered is kept a little past the 10 m")
look(-8)
expect(tool.Interactable.shown == nil and not can_use(tool), "who looks at the ground further away is offered nothing: the point can't be used and has no card")
look(-9)
expect(tool.Interactable.shown == nil and not can_use(tool), "it isn't offered again before the 10 m")
look(-10)
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "within 10 m, it is offered again")
-- Only the ground of the arena is offered, which is 20 m wide: nothing is
-- set down outside of it.
look(-10, 5, 0, 90)
expect(tool.Interactable.shown == nil and not can_use(tool), "the ground that is looked at 4 m outside of the arena isn't offered")
look(-30, 5, 0, 90)
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "the ground inside of it is")
look(-30, 9, 0, 90)
expect(tool.Interactable.shown == nil and not can_use(tool), "at the edge of the arena, the ground past it isn't offered")
look(-30, 11, 0, 90)
expect(tool.Interactable.shown == nil and not can_use(tool), "nor to who stands a step outside of the arena and looks away from it")
look(-30, 11, 0, -90)
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "who looks back into the arena from there is offered its ground")
look(-10)
-- As the game measures a point: how far it is from where the camera looks,
-- in degrees and from the camera, and how far from the player over the ground.
local function aim_of(item)
    local camera = controller.PlayerCameraManager:GetCameraLocation()
    local dx, dy, dz = item.location.X - camera.X, item.location.Y - camera.Y, item.location.Z - camera.Z
    local pitch, yaw = math.rad(camera_pitch), math.rad(camera_yaw)
    local along = dx * math.cos(pitch) * math.cos(yaw) + dy * math.cos(pitch) * math.sin(yaw) + dz * math.sin(pitch)
    return math.deg(math.acos(along / math.sqrt(dx ^ 2 + dy ^ 2 + dz ^ 2))),
        math.sqrt((item.location.X - player_position.X) ^ 2 + (item.location.Y - player_position.Y) ^ 2)
end
local angle, distance = aim_of(tool)
expect(near(angle, 12) and near(distance, 250) and near(tool.location.Y, 0) and near(tool.Interactable.place.Z, 0),
    "the point, with its actor, is 2.5 m from the player where the camera looks, a little under the middle of the screen")
expect(tool.Interactable.bIgnoreLineOfSightChecks == true and tool.Interactable.MountedOptions == 1, "it is seen through what is in between, and is for who is on foot")
expect(tool.Interactable.InteractionRange == 1200 and tool.Interactable.InteractionHintRange == 1200, "it is used, and shown at its full size, from as far as the game finds a point")
stand(0, 0, 90)
expect(near(tool.location.X, 3000) and near(tool.location.Y, 250), "it goes where the camera looks")
console("debug")
expect(said("editor: Place obstacle at 3000 250 64, carried: nothing"), "`esj debug` says what the editor does")
-- In third person, the camera is behind and over the player and looks down.
camera_back, camera_up, camera_pitch = 400, 200, -5
stand(0, 0, 30)
angle, distance = aim_of(tool)
expect(near(angle, 12) and near(distance, 250), "in third person, it is where that camera looks, as far from the player")
expect(tool.Interactable.shown == nil and not can_use(tool), "that camera looks at the ground 29 m ahead: nothing is offered")
camera_pitch = -35
stand(0, 0, 30)
angle, distance = aim_of(tool)
expect(near(angle, 12) and distance < 250 and near(tool.location.Z, 10), "it stays over the ground where the camera looks down")
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "in third person, who looks down at the ground around them is offered to place an obstacle")
camera_back, camera_up, camera_pitch = 0, 75, -30
on_foot = false
loop()
expect(not can_use(tool) and tool.Interactable.shown == nil, "on a horse, the course isn't changed")
expect(hidden_arrows() == 4, "and the arrows on the ground are hidden")
local function press() -- the key to interact, at the point of the editor
    expect(can_use(tool), "the point of the editor can be used")
    hook("OnClientInteraction")(parameter(tool))
    loop()
end
local function use() -- the same, once the game is through with the last box
    wait(0.5)
    press()
end

-- A new obstacle: its height and its width are asked for, then it is carried.
local function place(height, width)
    use()
    click(height)
    click(width)
end
stand(0, -11)
use()
expect(popup.open and popup.title == "New obstacle: height" and texts() == "0.50 m, very low | 0.75 m, low | 1.00 m, medium | 1.25 m, high | 1.50 m, very high",
    "a new obstacle asks for one of the game's heights first, not: " .. texts())
expect(not can_use(tool), "the point rests while a menu is open")
click("1.25 m, high")
expect(popup.open and popup.title == "New obstacle: width" and texts() == "3 m | 4 m | 5 m", "then for the length of its rails, not: " .. texts())
click("5 m")
local new = standing(OBSTACLE)[1]
expect(not popup.open and #standing(OBSTACLE) == 1 and standing_at(OBSTACLE, 0, -8) == new, "then it stands 3 m in front of the player")
expect(new.BoxJumpingObstacle.Height == 125 and near(new.BoxJumpingObstacle.Width, 454.5) and new.collision == false, "as high and as wide as asked for, and not in the way")
expect(#obstacle_lines("my-course") == 0, "it isn't part of the course before it is set down")
expect(arrow_at(0, -8) == "from 0.0 -9.0 to 0.0 -7.5, points to 0.0 -7.0", "an arrow on the ground under it says which way it will be jumped, not: " .. arrow_at(0, -8))
expect(tool.Interactable.shown == "Set down obstacle" and can_use(tool), "the point offers to set it down")
-- Where the point of the editor is, in metres of the drawing and cm over the ground.
local function tool_at(x, y, up)
    return near(tool.location.X, 3000 + y * 100) and near(tool.location.Y, x * 100) and near(tool.location.Z, up)
end
expect(tool_at(0, -8, 125), "the point is on what is carried, in the middle of its top rail")
look(-60, 0, -11, 4)
expect(tool_at(0, -8, 125) and tool.Interactable.shown == "Set down obstacle", "and stays there when the camera looks down and a little aside")
camera_pitch = -30
-- It goes with the player and looks where the camera looks: on a grid of
-- half a metre, in steps of 15 degrees, inside of the arena.
stand(2.2, -3.1, 97)
expect(near(new.location.X, 2650) and near(new.location.Y, 500) and near(new.rotation.Yaw, 90) and near(new.location.Z, 0), "what is carried follows the player, on the grid")
-- The player stands at 2.2 and looks to the right: it is jumped to the right.
expect(arrow_at(5, -3.5) == "from 4.0 -3.5 to 5.5 -3.5, points to 6.0 -3.5",
    "its arrow goes with it, and points from where the player stands to where the camera looks, not: " .. arrow_at(5, -3.5))
stand(9, 0, 90)
expect(near(new.location.X, 3000) and near(new.location.Y, 950), "it stays inside of the arena")
stand(13, 0, 90)
expect(not new:IsValid() and #standing(OBSTACLE) == 0 and #obstacle_lines("my-course") == 0, "who leaves the arena with a new obstacle leaves it behind")
expect(#standing(MESH) == 4, "and its arrow with it: those of the start and the finish are left")
stand(0, -11)
expect(tool.Interactable.shown == "Place obstacle", "back in the arena, the point offers to place one again")
place("1.00 m, medium", "4 m")
use()
expect(obstacle_lines("my-course")[1] == obstacle_line(0, -8, 0, 4, 1) and #obstacle_lines("my-course") == 1,
    "an obstacle that is set down is saved at once, not: " .. tostring(obstacle_lines("my-course")[1]))
new = standing_at(OBSTACLE, 0, -8)
expect(new and new.collision == true and #standing(OBSTACLE) == 1 and #standing(LABEL) == 3, "it stands in the course, with its number")
-- The player stood at -11 and looked up the drawing: it is jumped that way.
local way, parts = arrow_at(0, -8)
expect(#standing(MESH) == 6 and way == "from 0.0 -9.0 to 0.0 -7.5, points to 0.0 -7.0", "its arrow lies under it, from the side the player stood on to where they looked, not: " .. way)
local WHITE = "M_Widget3DPassThrough_EyeAdaptiation"
expect(#parts == 2 and parts[1].StaticMeshComponent.mesh:find("BasicShapes/Plane", 1, true) and near(parts[1].scale.Y, 0.24)
    and parts[1].StaticMeshComponent.material:find(WHITE, 1, true) and parts[2].StaticMeshComponent.material:find(WHITE, 1, true),
    "the shaft is a flat piece, and it and the game's triangle are white")
expect(hidden_arrows() == 0, "the arrows of a course that is built on foot are shown")
expect(parts[1].collision == false and parts[2].collision == false and parts[1].StaticMeshComponent.shadow == false
    and near(parts[1].location.Z, new.location.Z + 5) and near(parts[2].location.Z, new.location.Z + 5), "the arrow lies just over the ground, and nothing walks into it")
expect(arrow_at(0, -16) == "from 0.0 -17.0 to 0.0 -15.5, points to 0.0 -15.0" and arrow_at(0, 16) == "from 0.0 15.0 to 0.0 16.5, points to 0.0 17.0",
    "the start and the finish have an arrow too, not: " .. arrow_at(0, -16) .. "; " .. arrow_at(0, 16))
expect(tool.Interactable.shown == "Edit obstacle 1", "what was just set down is what the player looks at: the point offers to change it")

-- The round over a course that is changed is over.
on_foot = false
rounds = started()
ride(0, 12, 0.5)
ride(0, 16, 1)
expect(started() == rounds + 1 and shown(), "with an obstacle, the course has a round")
stand(0, -3)
place("1.00 m, medium", "4 m")
expect(said("The course is being changed: the round is over") and not shown(), "changing the course ends the round")
use()
stand(0, 5)
place("0.50 m, very low", "3 m")
use()
stand(3, -7)
place("1.00 m, medium", "4 m")
use()
local lines = obstacle_lines("my-course")
expect(#lines == 4 and lines[2] == obstacle_line(0, 0, 0, 4, 1) and lines[3] == obstacle_line(0, 8, 0, 3, 0.5) and lines[4] == obstacle_line(3, -4, 0, 4, 1),
    "a new obstacle is the last one of the course: " .. table.concat(lines, " "))

-- Who looks at an obstacle near them gets its menu. Its number is its place
-- in the order: the fourth one is put between the first and the second one.
local function label(text)
    for _, item in ipairs(standing(LABEL)) do
        if item.TextRender.text == text then return item end
    end
end
stand(3, -5.5)
expect(tool.Interactable.shown == "Edit obstacle 4" and can_use(tool), "who looks at an obstacle is offered to change it")
-- Which one is meant has the game's arrow over it.
local function arrow()
    local found, count = nil, 0
    for _, item in ipairs(spawned) do
        if item:IsValid() and item.arrow then found, count = item, count + 1 end
    end
    return count < 2 and found
end
expect(arrow() == standing_at(OBSTACLE, 3, -4), "the obstacle that is meant has the game's arrow over it")
-- The point, and the game's card with it, is on that obstacle: it doesn't go
-- with the camera as the one for a new obstacle does.
expect(tool_at(3, -4, 100), "the point is on the obstacle that is looked at, in the middle of its top rail")
look(-20, 4.6, -5.5, -10)
expect(tool.Interactable.shown == "Edit obstacle 4" and tool_at(3, -4, 100), "it stays there wherever on the obstacle the player looks, and from where")
look(-30, 4.6, -8.5)
expect(tool.Interactable.shown == "Place obstacle" and not tool_at(3, -4, 100), "the point for a new obstacle is where the camera looks again")
-- It is its rails and its posts that are looked at: the fourth obstacle is
-- 1 m high and 4 m wide, at (3, -4).
look(10, 3, -5.5)
expect(tool.Interactable.shown == nil and not can_use(tool) and not arrow(), "who looks over an obstacle is offered nothing, and it has no arrow")
look(0, 5.2, -5.5)
expect(tool.Interactable.shown == "Edit obstacle 4", "a post with its flag is higher than the rails, and is the obstacle too")
look(0, 5.5, -5.5)
expect(tool.Interactable.shown == nil, "who looks past the post is offered nothing")
-- Within 10 m of the player, and a metre further once it is offered.
look(-5, 3, -14.5)
expect(tool.Interactable.shown == nil and not can_use(tool), "an obstacle that is looked at from 10.2 m isn't offered")
look(-5, 3, -14)
expect(tool.Interactable.shown == "Edit obstacle 4" and can_use(tool), "from 9.7 m it is")
look(-5, 3, -14.7)
expect(tool.Interactable.shown == "Edit obstacle 4", "and it is kept a little past the 10 m")
look(-5, 3, -15.5)
expect(tool.Interactable.shown == nil, "from 11.2 m it isn't")
-- The game finds a point up to 12 m from the player, and one that has moved a
-- little only later: the point is kept within 9.5 m. Along its rails, the
-- post of the obstacle is 8.2 m away and its middle 10.5 m.
look(-5, -7.5, -4, 90)
expect(tool.Interactable.shown == "Edit obstacle 4" and tool_at(2, -4, 100), "on an obstacle whose middle is too far away, the point is as near to the middle as the game finds it")
-- In third person the camera is 4 m behind the player and higher. What it
-- looks at counts from the player on: not the obstacle behind them.
camera_back, camera_up = 400, 200
look(-22, 3, -5.5)
expect(tool.Interactable.shown == "Edit obstacle 4" and can_use(tool), "in third person, the obstacle in front of the player that the camera looks at is offered")
look(-35, 3, -3)
expect(tool.Interactable.shown == "Place obstacle" and can_use(tool), "an obstacle between that camera and the player isn't looked at: the ground in front of the player is")
camera_back, camera_up = 0, 75
look(-30, 3, -5.5)
expect(tool.Interactable.shown == "Edit obstacle 4" and arrow() == standing_at(OBSTACLE, 3, -4), "back in first person in front of it")
use()
loop()
expect(arrow() == standing_at(OBSTACLE, 3, -4), "it keeps the arrow while its menu is open")
expect(popup.open and popup.title == "Obstacle 4" and texts() == "Move | Height: 1.00 m, medium | Width: 4 m | Number: 4 of 4 | Jump from both sides | Turn around | Remove",
    "the menu of an obstacle, not: " .. texts())
expect(rows():find("| Turn around | Remove {red}$") and popup.Text_Message.parent ~= list, "removing is red, and the menu has no note, not: " .. rows())
click("Number: 4 of 4")
expect(popup.open and popup.title == "Obstacle 4: jump it as number" and texts() == "1 | 2 | 3 | 4  (now)", "its number is one of the course, not: " .. texts())
expect(rows() == "1 | 2 | 3 | 4  (now) {teal}", "the one it has now has the colour for it, not: " .. rows())
click("2")
lines = obstacle_lines("my-course")
expect(not popup.open and lines[1] == obstacle_line(0, -8, 0, 4, 1) and lines[2] == obstacle_line(3, -4, 0, 4, 1) and lines[3] == obstacle_line(0, 0, 0, 4, 1)
    and lines[4] == obstacle_line(0, 8, 0, 3, 0.5), "it is jumped second, and those after it one later: " .. table.concat(lines, " "))
expect(near(label("2").location.X, 2600) and near(label("3").location.X, 3000) and near(label("4").location.X, 3800), "the numbers in the arena are the new ones")
expect(tool.Interactable.shown == "Edit obstacle 2", "the point says the new number")

-- An obstacle that stands is carried to another place as a new one is. On a
-- horse or out of the arena, it goes back to where it was. Its menu waits
-- until the game has taken the last box off the screen.
local last = popup
press()
expect(popup == last and not popup.open, "a menu isn't opened while the game takes the last box off the screen")
wait(0.5)
expect(popup ~= last and popup.open and popup.title == "Obstacle 2", "it is opened when that box is gone")
click("Move")
local moved = standing_at(OBSTACLE, 3, -2.5)
expect(not popup.open and moved and moved.collision == false and tool.Interactable.shown == "Set down obstacle", "an obstacle that is moved is carried")
expect(near(label("2").location.X, 2750), "its number goes with it")
expect(arrow_at(3, -2.5) == "from 3.0 -3.5 to 3.0 -2.0, points to 3.0 -1.5", "and its arrow, not: " .. arrow_at(3, -2.5))
on_foot = false
loop()
expect(not moved:IsValid() and standing_at(OBSTACLE, 3, -4) and obstacle_lines("my-course")[2] == obstacle_line(3, -4, 0, 4, 1), "on a horse, what was carried is back where it was")
stand(3, -5.5)
use()
click("Move")
stand(-4, -7)
press()
expect(obstacle_lines("my-course")[2] == obstacle_line(-4, -4, 0, 4, 1) and standing_at(OBSTACLE, -4, -4) and #standing(OBSTACLE) == 4,
    "set down, it is saved at its new place, without a wait for the box: " .. obstacle_lines("my-course")[2])

-- Its height, its width, the sides it is jumped from and the side it is
-- jumped from first.
stand(-4, -5.5)
use()
click("Height: 1.00 m, medium")
expect(texts() == "0.50 m, very low | 0.75 m, low | 1.00 m, medium  (now) | 1.25 m, high | 1.50 m, very high", "the list of heights says which one it has, not: " .. texts())
click("1.50 m, very high")
use()
click("Width: 4 m")
expect(texts() == "3 m | 4 m  (now) | 5 m", "the list of widths says which one it has, not: " .. texts())
click("3 m")
use()
click("Jump from both sides")
use()
expect(texts():find("| Jump from one side only |", 1, true), "an obstacle for both sides offers to be one for one side, not: " .. texts())
click("Turn around")
expect(obstacle_lines("my-course")[2] == obstacle_line(-4, -4, -180, 3, 1.5, "both"), "every change is saved: " .. obstacle_lines("my-course")[2])
moved = standing_at(OBSTACLE, -4, -4)
expect(moved.BoxJumpingObstacle.Height == 150 and near(moved.BoxJumpingObstacle.Width, 254.5) and near(moved.rotation.Yaw, -180), "and built")
expect(arrow_at(-4, -4) == "from -4.0 -3.5 to -4.0 -4.5, points to -4.0 -5.0 and -4.0 -3.0" and #standing(MESH) == 13,
    "the arrow of an obstacle for both sides points both ways, not: " .. arrow_at(-4, -4) .. " with " .. #standing(MESH) .. " parts in the arena")
stand(0, 6.5)
expect(tool.Interactable.shown == "Edit obstacle 4", "a very low obstacle is looked at from above")
use()
click("Remove")
lines = obstacle_lines("my-course")
expect(#lines == 3 and lines[3] == obstacle_line(0, 0, 0, 4, 1) and #standing(OBSTACLE) == 3 and #standing(LABEL) == 5 and not label("4"),
    "an obstacle that is removed is gone from the course and from the arena")
expect(#standing(MESH) == 11, "and its arrow, with " .. #standing(MESH) .. " parts left")

-- The start and the finish are moved and made wider the same way.
stand(0, -17.5)
expect(tool.Interactable.shown == "Edit start" and arrow() == standing_at("BP_RaceGate_C", 0, -16), "who looks at the start is offered to change it")
expect(tool_at(0, -16, 100), "the point is between the flags of the start, a metre over the ground")
use()
expect(popup.title == "Start" and rows() == "Move | Width: 4 m | Turn around", "the menu of the start, not: " .. rows())
click("Width: 4 m")
expect(texts() == "2 m | 3 m | 4 m  (now) | 5 m | 6 m | 8 m | 10 m | 12 m", "the widths of a line, not: " .. texts())
click("6 m")
expect(near(standing_at("BP_RaceGate_C", 0, -16).scale.Y, 1.5), "the start is as wide as asked for")
stand(0, 14.5)
expect(tool.Interactable.shown == "Edit finish", "who looks at the finish is offered to change it")
use()
click("Move")
expect(tool.Interactable.shown == "Set down finish", "the finish is carried")
stand(5, 5)
expect(arrow() == standing("BP_RaceFinishLine_C")[1] and tool.Interactable.shown == "Set down finish", "what is carried has the arrow and can be set down, whatever the player looks at")
stand(5, 14)
use()
local saved = file_text("my-course")
expect(saved:find('"start": { "x": 0, "y": -16, "rotation": 0, "width": 6 }', 1, true) and saved:find('"finish": { "x": 5, "y": 17, "rotation": 0, "width": 4 }', 1, true),
    "the start and the finish are saved: " .. saved)
expect(standing_at("BP_RaceFinishLine_C", 5, 17) and #standing("BP_RaceFinishLine_C") == 1, "the finish stands at its new place")

-- A course is renamed at the board: its file gets a name that goes with it.
open_menu()
expect(texts() == "My Course!  (built) | Straight | Rename | Rules | Clear the arena | How it works | New course | Delete a course",
    "a course that was made is in the list, not: " .. texts())
expect(rows():find("| [In the arena: My Course!] | Rename | Rules | Clear the arena | [More] |", 1, true), "what can be done with it is under its name, not: " .. rows())
expect(not can_use(tool), "the course isn't changed while the menu of the board is open")
click("Rename")
expect(popup.title == "Rename My Course!" and rows() == "<My Course!> | Rename | Back", "the text field has the name of the course in it, over the button that renames it, not: " .. rows())
-- With the Enter key: the box shows the menu of the board again, with the
-- new name.
same = popup
enter("Derby")
saved = file_text("derby")
expect(not file_text("my-course") and saved and saved:find('"name": "Derby"', 1, true) and #obstacle_lines("derby") == 3,
    "the course is in a file with its new name, and the old one is gone")
expect(saved_settings():find("course=derby\n", 1, true) and #standing(OBSTACLE) == 3, "it stays chosen and built")
expect(popup == same and popup.open and popup.title == "Show jumping" and popup.size_box.content == list
    and texts() == "Derby  (built) | Straight | Rename | Rules | Clear the arena | How it works | New course | Delete a course" and rows():find("[In the arena: Derby]", 1, true),
    "the menu of the board is shown again and has the new name only, not: " .. rows())
-- With the button under the field: the same.
click("Rename")
expect(rows() == "<Derby> | Rename | Back", "the text field has the new name in it, not: " .. rows())
type_in("Grand Prix")
click("Rename")
saved = file_text("grand-prix")
expect(not file_text("derby") and saved and saved:find('"name": "Grand Prix"', 1, true) and #obstacle_lines("grand-prix") == 3,
    "the button under the field renames the course as the Enter key does")
expect(saved_settings():find("course=grand-prix\n", 1, true) and #standing(OBSTACLE) == 3, "it stays chosen and built")
expect(popup == same and popup.open and popup.title == "Show jumping" and rows():find("^%[Choose a course%] | Grand Prix  %(built%) {teal} | Straight | %[In the arena: Grand Prix%] | ")
    and not rows():find("Derby", 1, true), "the box shows the menu of the board with the new name, not: " .. rows())
click("Rename")
click("Back")
expect(popup == same and popup.open and popup.title == "Show jumping" and file_text("grand-prix"), "who goes back renames nothing")

-- The rules have a menu of their own, and a way back.
click("Rules")
expect(popup.title == "Rules of Grand Prix" and texts() == "Time allowed: 90 s | Faults for a knockdown: 4 | Faults for a refusal: 4 | Refusals that eliminate: 3 | One time fault per started: 4 s | Back",
    "the rules of the course, not: " .. texts())
click("Time allowed: 90 s")
expect(popup.title == "Time allowed" and rows():find("| 90 s  (now) {teal} |", 1, true) and rows():find("| 300 s | Back$"), "a rule is chosen from a list, not: " .. rows())
click("Back")
expect(popup.open and popup.title == "Rules of Grand Prix" and texts():find("^Time allowed: 90 s | "), "the list of a rule goes back to the rules without a change")
click("Time allowed: 90 s")
click("120 s")
expect(popup.open and texts():find("^Time allowed: 120 s | ") and file_text("grand-prix"):find('"timeAllowed": 120,', 1, true), "it is saved, and the rules are shown again")
click("One time fault per started: 4 s")
click("0.5 s")
expect(file_text("grand-prix"):find('"timeFaultSeconds": 0.5 }', 1, true), "a rule that isn't a whole number is saved as it is")
click("Back")
expect(popup == same and popup.open and popup.title == "Show jumping" and texts():find("^Grand Prix  %(built%) | Straight | Rename | "), "the rules go back to the menu of the board")

-- A second course of the same name gets another file.
click("New course")
enter("grand prix")
close_box()
expect(file_text("grand-prix-2") and file_text("grand-prix-2"):find('"name": "grand prix"', 1, true) and #obstacle_lines("grand-prix") == 3,
    "a course of the same name doesn't replace the one that is there")
expect(saved_settings():find("course=grand-prix-2\n", 1, true) and #standing(OBSTACLE) == 0, "the new one is chosen and built")

-- Deleting has a menu of its own, with every course in it, and asks first.
open_menu()
click("Delete a course")
expect(popup.open and popup.title == "Delete a course" and rows():find("^%[Delete which course%?%] | ") and rows():find("| Back$")
    and rows():find("| Grand Prix {red} |", 1, true) and rows():find("| grand prix {red} |", 1, true) and rows():find("| Straight {red} |", 1, true),
    "the menu to delete has every course, in red, and a way back, not: " .. rows())
click("Back")
expect(popup.open and popup.title == "Show jumping" and file_text("grand-prix-2"), "back in the menu of the board, nothing is deleted")
click("Delete a course")
click("grand prix")
expect(popup.open and popup.title == "Delete grand prix" and rows() == "(The course and its file are deleted. That can't be undone.) | Delete {red} | Back"
    and popup.decline == "Close" and popup.Button_OK.visibility == 1, "deleting a course asks first, over the button that deletes it, not: " .. rows())
click("Back")
expect(popup.open and popup.title == "Delete a course" and file_text("grand-prix-2") and #standing("BP_RaceGate_C") == 1, "who goes back keeps the course")
click("grand prix")
close_box()
expect(file_text("grand-prix-2") and #standing("BP_RaceGate_C") == 1, "who closes the box keeps the course")
open_menu()
click("Delete a course")
click("grand prix")
same = popup
click("Delete")
expect(not file_text("grand-prix-2") and #standing("BP_RaceGate_C") == 0 and #standing(LABEL) == 0 and not saved_settings():find("course=", 1, true),
    "a deleted course is gone: its file, what stood in the arena and that it was chosen")
expect(tool:IsValid() and not can_use(tool), "without a course, there is nothing to change")
expect(popup == same and popup.open and popup.title == "Show jumping" and texts() == "Grand Prix | Straight | How it works | New course | Delete a course",
    "the box shows the menu of the board again with the courses that are left, not: " .. texts())
click("Grand Prix")
expect(#standing(OBSTACLE) == 3 and standing_at(OBSTACLE, -4, -4).BoxJumpingObstacle.Height == 150, "a course that was made in the game is read as any other")

-- A course that doesn't stand in the arena is deleted without the one that
-- does.
open_menu()
click("Straight")
expect(#standing(OBSTACLE) == 3 and saved_settings():find("course=straight\n", 1, true), "another course is chosen and built")
open_menu()
click("Delete a course")
click("Grand Prix")
click("Delete")
expect(not file_text("grand-prix"), "nothing of the test is left in the courses folder")
expect(#standing(OBSTACLE) == 3 and saved_settings():find("course=straight\n", 1, true) and texts():find("^Straight  %(built%) | Rename | "),
    "the course in the arena stays when another one is deleted, not: " .. texts())
close_box()

---------------------------------------------------------------------------
-- Changing servers
---------------------------------------------------------------------------

-- Changing servers ends the world and loads it again, with another
-- controller. UE4SS goes on calling what the mod holds of the world that
-- ended valid, and the game would end if any of it were used. The race boards
-- of the new world come with the land around them, one after the other.
do
    stand(0, 0)
    look(-30)
    expect(tool:IsValid() and can_use(tool) and point:IsValid() and can_use(point) and #standing(OBSTACLE) == 3,
        "before the change, the points and the course are in the world")

    -- What a function of an object of the old world is replaced with.
    local called = nil
    local function end_object(item, seen)
        if seen[item] then return end
        seen[item] = true
        for key, value in pairs(item) do
            if real_type(value) == "function" and key ~= "IsValid" and key ~= "GetAddress" then
                item[key] = function() called = called or key end
            elseif real_type(value) == "table" and rawget(value, "__object") then
                end_object(value, seen)
            end
        end
    end
    local seen = {}
    for _, item in ipairs(spawned) do end_object(item, seen) end
    spawned = {}
    controller_name = "BP_PlayerController_C_2147461284"
    local far = object({
        K2_GetActorLocation = function() return { X = 12000, Y = 0, Z = 0 } end,
        K2_GetActorRotation = function() return { Pitch = 0, Yaw = 180, Roll = 0 } end,
        GetActorScale3D = function() return { X = 1, Y = 1, Z = 1 } end,
    })
    boards = { far }
    stand(1, -1) -- the point of the editor goes with the player
    wait(6)
    expect(called == nil, "nothing of the world that ended is used, not: " .. tostring(called))
    expect(said("The world is another one"), "the log says that the world is another one")
    expect(not can_use(point) and not can_use(tool), "the points of the world that ended aren't known anymore")

    -- What the mod had in the world is there again.
    local function point_at(x)
        for _, item in ipairs(standing("BP_RaceStartBoard_C")) do
            if item.location.X == x then return item end
        end
    end
    local new_point = point_at(12000)
    expect(#standing("BP_RaceStartBoard_C") == 2 and new_point and new_point.Interactable.name == "Show jumping" and can_use(new_point),
        "the new world has a point at the board that is there, and the point of the editor")
    expect(#standing(OBSTACLE) == 3 and #standing("BP_RaceGate_C") == 1, "the course is built again")
    local new_tool
    for _, item in ipairs(standing("BP_RaceStartBoard_C")) do
        if item ~= new_point then new_tool = item end
    end
    expect(new_tool and new_tool.Interactable.shown == "Place obstacle" and can_use(new_tool), "the course can be changed again")

    -- The board at the arena comes into the world later: the point moves to it,
    -- and stays when the land around the other board is all there is again.
    boards = { far, board }
    wait(1.1)
    expect(point_at(500) == new_point and new_point.rotation.Yaw == 90 and can_use(new_point), "the point moves to a board that is nearer to the arena")
    expect(#standing("BP_RaceStartBoard_C") == 2 and new_tool.Interactable.shown == "Place obstacle" and can_use(new_tool),
        "and never to the point of the editor, which is a board too and in the arena")
    boards = { far }
    wait(1.1)
    expect(point_at(500) == new_point, "it doesn't move to a board that is further away")
    boards = { board }

    -- The point opens the menu of the board in the new world.
    hook("OnClientInteraction")(parameter(new_point))
    loop()
    expect(popup.open and popup.title == "Show jumping" and rows():find("^%[Choose a course%] | Straight  %(built%) {teal} | "),
        "the point opens the menu, with the course that is built again, not: " .. rows())
    close_box()
    expect(called == nil, "nothing of the world that ended is used afterwards either, not: " .. tostring(called))
    point, tool = new_point, new_tool
end

-- The mod only starts by itself in a build of the game it was tried with. In
-- another one, UE4SS gets nothing from it but the loop that asks in the main
-- menu, with the game's box for a question, whether it is to start all the
-- same. It starts when the player says so, and otherwise does nothing.
do
    local NOTICE = MOD .. "notice.txt"
    local OTHER = "99999-20270101T0000000000Z"
    local BOX = "/Game/UserInterface/Widgets/General/WBP_Warning_Popup.WBP_Warning_Popup_C"
    local ACCEPTED = BOX .. ":BndEvt__WBP_Warning_Popup_Button_OK_K2Node_ComponentBoundEvent_3_CommonButtonBaseClicked__DelegateSignature"
    -- The boxes that the main menu has shown: a question has two buttons, a
    -- message has none that the mod writes on. `held` are the ones that the
    -- main menu holds, in the order it opened them in: it shows the last of
    -- them, and holds a box until that one is closed.
    local shown, held, beyond = {}, {}, false
    -- The game takes a box off the screen, to close it or because it opens
    -- another one over it: a question has the game's own words on its title
    -- and its buttons after that, and still its text.
    local function off(box)
        box.open = false
        if box.class then box.header, box.accept, box.decline = "Are you sure?", "Yes", "No" end
    end
    local function hold(box)
        if held[#held] then off(held[#held]) end
        held[#held + 1], box.open = box, true
        return box
    end
    -- A box is closed: the game shows the one under it again.
    local function close(box)
        local top = held[#held] == box
        off(box)
        for index = #held, 1, -1 do
            if held[index] == box then table.remove(held, index) end
        end
        if top and held[#held] then held[#held].open = true end
    end
    local function question(class)
        shown[#shown + 1] = hold(object({
            class = class,
            ["Set Content"] = function(self, header, body) self.header, self.body = header, body end,
            ["Set Accept Button"] = function(self, text, colour) self.accept, self.accept_colour = text, colour end,
            ["Set Decline Button"] = function(self, text, colour) self.decline, self.decline_colour = text, colour end,
            IsActivated = function(self) return self.open end,
            DeactivateWidget = close,
        }))
        return shown[#shown]
    end
    -- What the main menu holds its boxes in, as UE4SS gives a list of the
    -- game to a mod: one that is read beyond its end is made longer.
    local layer = object({ WidgetList = setmetatable(object({ GetArrayNum = function() return #held end }), {
        __index = function(_, index)
            if real_type(index) ~= "number" then return nil end
            if index < 1 or index > #held then beyond = true end
            return held[index]
        end,
    }) })
    local function main_menu(push)
        return object({ RootLayout = object({
            ModalLayer = layer,
            ShowMessageBox = function(_, header, body) shown[#shown + 1] = hold({ header = header, body = body }) end,
            ["Push Modal"] = push,
        }) })
    end
    local menu = main_menu(function(_, class) return question(class) end)
    -- A button of a question is pressed: the game closes the box, and for
    -- its first button, UE4SS calls who listens to it after that.
    local function press(box, first)
        close(box)
        if first and hooks[ACCEPTED] then hooks[ACCEPTED](parameter(box)) end
    end
    -- Starts the game again with the mod in it. The game names this build and
    -- version, or nothing; the script of the mod is at `path`.
    local function start(build, version, path)
        commands, hooks, loop, loops, frame, shown, printed = {}, {}, nil, {}, function() end, {}, {}
        game.menu, game.loaded, held = nil, nil, {}
        game.version = build and game.says(build, version)
        assert(load(game.source, "@" .. (path or MOD .. "scripts/main.lua")))()
    end
    local function started() return commands.esj ~= nil end
    local function said(text)
        for _, line in ipairs(printed) do
            if line:find(text, 1, true) then return true end
        end
        return false
    end
    -- UE4SS calls the loop of a mod that didn't start twice a second.
    local function wait(seconds)
        for _ = 1, seconds * 2 do
            cpu = cpu + 0.47
            if loop then loop() end
        end
    end
    local function exists(path)
        local found = io.open(path, "r")
        if found then found:close() end
        return found ~= nil
    end
    -- The game is another one, and the mod has asked in the main menu.
    local function asked(version)
        start(OTHER, version or "1.11.0")
        game.menu = menu
        wait(2)
        return shown[1]
    end
    local standing_before = #spawned

    console("debug")
    expect(started() and not said("Not started") and said("> game: build " .. game.build) and not said("wasn't made for"),
        "in the game it was made for, the mod has started and names the build")

    start(OTHER, "1.11.0")
    expect(not started() and next(hooks) == nil and loop ~= nil, "in another build of the game, the mod gives UE4SS no command and listens to nothing")
    expect(said("Not started") and said(game.made_for) and said(OTHER) and said("version 1.11.0") and not said("Started."), "the log says which game the mod was made for and which one this is")
    wait(3)
    expect(loop ~= nil, "the mod waits for the main menu")
    cpu = cpu + 400
    wait(1)
    expect(loop == nil and #shown == 0, "and not for ever")
    start(OTHER, "1.11.0")
    game.menu = object({}) -- the main menu before it has its layout
    wait(3)
    expect(#shown == 0 and not exists(NOTICE), "nothing is asked before the main menu is there")
    game.menu = menu
    loop()
    expect(#shown == 0, "the main menu is given a moment first")
    wait(2)
    local box = shown[1]
    expect(#shown == 1 and box.class.path == BOX and box.open and box.header == "Show jumping", "then the main menu asks, with the game's box for a question")
    expect(box.body:find("The game is version 1.11.0 now, and this version of the mod was made for version " .. game.made_for .. ".", 1, true)
        and box.body:find("<Highlight>may also crash the game</>", 1, true) and box.body:find("github.com/dreamfarer/equinox-show-jumping/releases", 1, true),
        "it names both versions, says what may happen and where a new version is, not: " .. box.body)
    expect(not box.body:gsub("<Highlight>may also crash the game</>", "", 1):find("[<>]"), "nothing else in it is read as a style by the game's text")
    expect(box.accept == "Load mod" and box.decline == "Keep mod off", "the first button loads the mod, and the one with the focus keeps it off")
    expect(box.accept_colour.R > 0.9 and box.accept_colour.G < 0.2 and box.decline_colour.G > 0.9 and box.decline_colour.R < 0.2, "in the game's red and green")
    expect(exists(NOTICE), "while the question is new, a file says that it is being asked")
    wait(6)
    expect(not exists(NOTICE), "the file goes when the game is still running a moment later")
    wait(60)
    expect(loop ~= nil and #shown == 1 and not started(), "the mod waits for the answer, and nothing of it has started")
    -- The game opens a box of its own over the question, or another mod
    -- does: the game takes the question off the screen for as long.
    local over = question(box.class)
    wait(1)
    expect(loop ~= nil and not box.open and box.header == "Are you sure?" and not said("The player keeps the mod off"), "a box that is opened over the question isn't an answer")
    press(over, true)
    expect(box.open and box.accept == "Yes", "the game shows the question again, with its own words on the buttons")
    wait(1)
    expect(loop ~= nil and not started(), "and the first button of another box isn't an answer either")
    expect(box.header == "Show jumping" and box.accept == "Load mod" and box.decline == "Keep mod off" and said("Another box was open over the question"),
        "the question says what it asks again")

    -- The player keeps the mod off.
    press(box, false)
    wait(1)
    expect(loop == nil and not started() and said("The player keeps the mod off"), "the other button ends the loop")
    hold(box) -- the game uses the box again, for a question of its own
    press(box, true)
    game.menu = nil
    wait(5)
    game.menu = menu
    wait(5)
    expect(#shown == 2 and #spawned == standing_before and not started() and game.loaded == nil, "it is asked once, and the mod does nothing else")
    box = asked()
    box.IsValid = function() return false end
    wait(1)
    expect(loop == nil and not started(), "a box that is gone without an answer keeps the mod off too")

    -- The player lets the mod start.
    box = asked()
    expect(exists(NOTICE), "the question is new")
    local asking = loop
    press(box, true)
    expect(not started(), "the mod doesn't start in the call of the game that says so")
    wait(1)
    expect(started() and said("Started.") and game.loaded == MOD .. "scripts/main.lua", "the first button starts the mod: its file is run again")
    expect(not exists(NOTICE) and loop ~= nil and loop ~= asking and loops[1] == nil, "the loop that asked has ended, and UE4SS has the loop of the mod")
    local command = commands.esj
    asking()
    expect(commands.esj == command and #shown == 1, "what asked does nothing after that")
    console("debug")
    expect(said("> game: build " .. OTHER .. ", which the mod wasn't made for"), "the mod says that it runs in a game it wasn't made for")
    game.menu = nil -- the player is in the world
    wait(2)
    console("menu")
    loop()
    expect(popup and popup.open and popup.title == "Show jumping", "and it works as in the game it was made for")
    popup:DeactivateWidget()
    wait(2)
    box = asked()
    hooks[ACCEPTED](parameter(box))
    wait(1)
    expect(started() and box.open, "the first button is the answer, whatever the box says about itself then")

    -- A new build with the number of the version before.
    box = asked(game.made_for)
    expect(#shown == 1 and box.body:find("The game was updated since this version of the mod was made.", 1, true) and not box.body:find("now", 1, true),
        "a build that is new under the same number is an update too, not: " .. box.body)

    -- The game ended while the question was new: the start after that leaves
    -- it out, and the one after that asks again.
    expect(exists(NOTICE), "the game ends with the question on the screen")
    start(OTHER, "1.11.0")
    expect(loop == nil and not started() and not exists(NOTICE) and said("it isn't asked this time"), "the next start doesn't ask and doesn't start the mod either")
    box = asked()
    expect(#shown == 1 and box.accept, "the start after that asks again")
    press(box, false)
    wait(1)
    expect(not exists(NOTICE), "an answer says that the game is still running, too")

    -- A game that can't ask the question: the mod stays off and says so, with
    -- the message box of the main menu.
    local function told(why)
        local message = shown[#shown]
        expect(message and not message.accept and message.header == "Show jumping", why)
        expect(message.body:find("The game is version 1.11.0 now", 1, true) and message.body:find("stays switched off", 1, true)
            and message.body:find("github.com/dreamfarer/equinox-show-jumping/releases", 1, true) and not message.body:find("[<>]"),
            "it names both versions, says that the mod is off and where a new version is, in plain text, not: " .. message.body)
        wait(6)
        expect(loop == nil and not exists(NOTICE) and not started(), "and that is all the mod does")
    end
    start(OTHER, "1.11.0")
    game.menu = main_menu(nil) -- a layout that opens no box of a class
    wait(2)
    expect(#shown == 0 and said("It can't be asked in the main menu"), "the question can't be asked")
    wait(1)
    expect(#shown == 1, "a moment later")
    told("the main menu says it instead")
    game.missing = BOX -- the game has no such box
    start(OTHER, "1.11.0")
    game.menu = menu
    wait(3)
    expect(#shown == 1 and next(hooks) == nil, "no box is opened that isn't the game's box for a question")
    told("it is said instead")
    game.missing = nil
    game.unknown = ACCEPTED -- the first button can't be listened to
    start(OTHER, "1.11.0")
    game.menu = menu
    wait(3)
    expect(#shown == 1, "no question is asked whose answer wouldn't be heard")
    told("it is said instead")
    game.unknown = nil
    start(OTHER, "1.11.0")
    game.menu = main_menu(function(_, class)
        local opened = question(class)
        opened["Set Decline Button"] = function() error("the game has no such button") end
        return opened
    end)
    wait(2)
    box = shown[1]
    expect(#shown == 1 and box.open == false, "a box that can't be written on is closed again")
    wait(1)
    expect(#shown == 2, "and a moment later")
    press(box, true)
    told("it is said instead")
    expect(game.loaded == nil, "the button of the box that was closed starts nothing")

    -- A main menu that has changed too.
    local tried = 0
    start(OTHER, "1.11.0")
    game.menu = object({ RootLayout = object({ ShowMessageBox = function()
        tried = tried + 1
        error("the game has no such message box")
    end }) })
    wait(10)
    expect(tried == 1 and loop == nil and said("It can't be said in the main menu") and not exists(NOTICE), "a main menu that can't say it is asked once and only costs two lines in the log")

    -- The main menu shows a box already, its own or the question of another
    -- mod: the game shows one box at a time, so the question waits.
    start(OTHER, "1.11.0")
    game.menu = menu
    loop() -- the main menu shows no box yet
    local first = question(object({}))
    wait(5)
    local times = 0
    for _, line in ipairs(printed) do
        if line:find("The main menu shows another box", 1, true) then times = times + 1 end
    end
    expect(#shown == 1 and first.open and not first.header and not exists(NOTICE) and times == 1, "nothing is opened over a box that the main menu shows, which costs one line in the log")
    press(first, false)
    loop()
    expect(#shown == 1, "when that box is closed, the main menu is given its moment first")
    wait(2)
    box = shown[2]
    expect(#shown == 2 and box.open and box.header == "Show jumping" and first.header == "Are you sure?" and exists(NOTICE), "then it is asked")
    press(box, true)
    wait(1)
    expect(started(), "and the answer counts")
    game.missing = BOX
    start(OTHER, "1.11.0")
    game.menu = menu
    first = question(object({}))
    wait(5)
    expect(#shown == 1, "what is said where the question can't be asked isn't opened over a box either")
    press(first, false)
    wait(4)
    expect(#shown == 2, "it is said when that box is closed")
    told("with the message box of the main menu")
    game.missing = nil

    -- A game that doesn't tell which boxes its main menu holds: the mod
    -- couldn't tell whether its question is open, so it doesn't ask it.
    for _, of in ipairs({ false, object({}) }) do
        start(OTHER, "1.11.0")
        game.menu = main_menu(function(_, class) return question(class) end)
        game.menu.RootLayout.ModalLayer = of or nil
        wait(4)
        expect(#shown == 1 and not shown[1].class and said("the game doesn't tell which boxes its main menu holds"), "no question is asked of which the mod couldn't tell whether it is open")
        told("it is said instead")
    end
    start(OTHER, "1.11.0")
    game.menu = main_menu(function(_, class)
        local opened = question(class)
        table.remove(held) -- the game opens it somewhere else than where it holds its boxes
        return opened
    end)
    wait(2)
    box = shown[1]
    expect(#shown == 1 and box.open == false, "a question that the main menu doesn't hold is closed again")
    wait(2)
    expect(#shown == 2, "and a moment later")
    told("it is said instead")

    -- The game shows the question again after another box, and the question
    -- can't be written on any more.
    box = asked()
    over = question(box.class)
    wait(1)
    box["Set Content"] = function() error("the game has no such text") end
    press(over, false)
    wait(2)
    expect(not box.open and loop == nil and not started() and said("The player keeps the mod off"), "a question that can't say what it asks again is closed, and the mod stays off")
    -- The question is closed, and the game opens a box of its own at once.
    box = asked()
    press(box, false)
    question(object({}))
    wait(1)
    expect(loop == nil and said("The player keeps the mod off"), "a question that was closed is over, whatever the main menu shows then")
    expect(not beyond, "the mod never reads the list of boxes beyond its end")

    -- What the game says and what build_id.txt in its folder says both count.
    -- The folder of the game is the one above the folder that Binaries is in:
    -- with the script at this path, that is tests.
    local ELSEWHERE = "tests/game/Binaries/Mods/EquinoxShowJumping/scripts/main.lua"
    local function build_file(text)
        local written = assert(io.open("tests/build_id.txt", "wb"))
        written:write(text)
        written:close()
    end
    build_file("\239\187\191" .. game.build .. "\r\n")
    start(nil, nil, ELSEWHERE)
    expect(started() and not said("Not started"), "the file of the game is enough when the game says nothing")
    start(game.build, game.made_for, ELSEWHERE)
    expect(started(), "the mod starts when both name the build it was tried with")
    start(OTHER, "1.11.0", ELSEWHERE)
    expect(not started() and said("Not started"), "the mod doesn't start when the game names another build than its file")
    build_file(OTHER .. "\n")
    start(game.build, game.made_for, ELSEWHERE)
    expect(not started() and said("Not started"), "and not when the file names another build than the game")
    start(nil, nil, ELSEWHERE)
    game.menu = menu
    wait(2)
    expect(not started() and #shown == 1 and shown[1].body:find("The game was updated since", 1, true),
        "the file alone says that the game is another one, and it is asked without a folder to remember it in")
    press(shown[1], true)
    wait(1)
    expect(started() and game.loaded == ELSEWHERE, "the mod starts from where its file is")
    console("debug")
    expect(said("> game: build " .. OTHER .. ", which the mod wasn't made for"), "and names the build of the file")
    build_file("<b>\n")
    start(nil, nil, ELSEWHERE)
    expect(not started() and said("build_id.txt: ?b?") and not said("<b>"), "a file with anything else in it is another build, and isn't logged as it is")
    os.remove("tests/build_id.txt")
    start(nil, nil, ELSEWHERE)
    game.menu = menu
    wait(2)
    expect(not started() and #shown == 1 and shown[1].body:find("can't find out which version of the game this is", 1, true),
        "a game that names no build anywhere isn't one the mod was tried with")
    press(shown[1], true)
    wait(1)
    console("debug")
    expect(started() and said("> game: build not known, which the mod wasn't made for"), "it starts there too when the player says so")
end
real_print("simulate.lua: all passed")
