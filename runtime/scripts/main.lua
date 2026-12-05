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
-- point to interact with; courses are made, renamed and deleted there too. A
-- course is changed in the arena, on foot: a point to interact with goes with
-- the player, to place an obstacle on the ground they look at, and is on the
-- obstacle or the line they look at, to move, change or remove it. What is
-- next has the game's arrow over it, and a round is shown in the game's own
-- display of a race. `esj` in the console of the game measures the arena and
-- says what the mod sees, see HELP below.
--
-- All of that is for the version of the game the mod was tried with. In
-- another one, the mod asks before it starts, see "The version of the game"
-- below.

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
local HEIGHT_NAMES = { "very low", "low", "medium", "high", "very high" }
-- The game has rails of these lengths.
local WIDTHS = { 3, 4, 5 }
local MAX_OBSTACLES = 30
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

-- The controller of the player, as `check_world` found it when UE4SS called
-- the mod this time, see "The world" below. It isn't kept for the next time.
local controller_cache = nil
local function get_controller()
    return controller_cache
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
-- The version of the game
--
-- The mod uses the game by the names that its parts have in one version of
-- it. After an update of the game, such a name may stand for something else,
-- and what was made for the version before can crash the game. Often it
-- still works. So the mod only starts by itself in a build of the game it
-- was tried with. In any other one, it asks in the main menu whether it is
-- to start all the same, and nothing of this file below here is run unless
-- the player says so.
---------------------------------------------------------------------------

local folder = debug.getinfo(1, "S").source:match("^@(.*)[/\\][^/\\]+[/\\][^/\\]+$")
local game_build = nil -- the build of the game the mod runs in, for `esj debug`

do
    -- What the mod was tried with: the version as the game shows it, and how
    -- the game names its builds of it. The game writes both to its log when
    -- it starts ("ThunderHorse Version 1.10.2 Build ..."), and the name of the
    -- build is in build_id.txt in the folder of the game.
    --
    -- After an update of the game: try the mod in it, then set both. A build
    -- is added to the others if the mod is to run in all of them.
    local MADE_FOR = "1.10.2"
    local BUILDS = { ["22472-20261130T2154478399Z"] = true }

    -- The question is asked as the main menu asks its own: its layout opens
    -- the game's box for a question, which is given its texts then. The main
    -- menu has that box loaded. The game calls ACCEPTED when the first of the
    -- two buttons was pressed, and has closed the box by then. The second
    -- button and the key to go back only close it. The second button is the
    -- one that the game puts the focus on.
    --
    -- The game shows one box at a time. The layout opens its boxes in its
    -- `ModalLayer`, which keeps them in its `WidgetList`: the box that is
    -- shown, those that it was opened over, and one that was closed until it
    -- has faded out. A box that another one is opened over is taken off the
    -- screen as one that is closed is, which puts the game's own words on its
    -- title and its buttons, and it is shown again when the other one is
    -- closed. So the question waits until the main menu holds no box, it is
    -- open for as long as the main menu holds its box, and it is given its
    -- texts again when it is shown again.
    local TITLE = "Show jumping"
    local MENU = "BP_EntryHUD_C" -- the game's HUD of the main menu; `RootLayout` is its layout
    local BOX = "/Game/UserInterface/Widgets/General/WBP_Warning_Popup.WBP_Warning_Popup_C"
    local ACCEPTED = BOX .. ":BndEvt__WBP_Warning_Popup_Button_OK_K2Node_ComponentBoundEvent_3_CommonButtonBaseClicked__DelegateSignature"
    -- A button of that box is as wide as half of the box, which is enough for
    -- about 15 of the capital letters the game writes on it. The colours are
    -- the ones the game gives the two buttons itself.
    local LOAD, KEEP_OFF = "Load mod", "Keep mod off"
    local RED, GREEN = { R = 1.0, G = 0.125, B = 0.135, A = 1.0 }, { R = 0.116, G = 1.0, B = 0.323, A = 1.0 }
    local AFTER = 1    -- seconds from when the main menu is there, and holds no box, to the question
    local SETTLED = 5  -- seconds after which a box that was shown has done no harm
    local GIVE_UP = 300 -- seconds without a main menu

    -- This file is run a second time when the player says that the mod is to
    -- start, with this word: nothing is asked then.
    local AT_OWN_RISK = "at the player's own risk"
    local script = debug.getinfo(1, "S").source:match("^@(.+)$")
    local allowed = (...) == AT_OWN_RISK

    -- A build as it is logged: it is read from a file and from the game.
    local function plain(build)
        return (build:sub(1, 60):gsub("[^%w%.%-_+:]", "?"))
    end

    -- The build that build_id.txt names. It is in the folder of the game, the
    -- one above the folder that Binaries is in.
    local function build_in_file()
        local root = folder and folder:match("^(.*)[/\\][^/\\]+[/\\]Binaries[/\\]")
        local file = root and io.open(root .. "/build_id.txt", "r")
        if not file then return nil end
        local text = file:read(200) or ""
        file:close()
        text = text:gsub("^\239\187\191", ""):match("^%s*(.-)%s*$")
        return text ~= "" and text or nil
    end

    -- The build and the version that the game itself names: it reads them
    -- into its settings object of the version when it starts.
    local function build_in_game()
        local build, version
        pcall(function()
            local settings = StaticFindObject("/Script/ThunderHorse.Default__GameVersion")
            if not valid(settings) then return end
            local value = settings.Build
            if type(value) ~= "string" then value = value:ToString() end
            if type(value) == "string" and value ~= "" then build = value end
            version = string.format("%d.%d.%d", settings.Major, settings.Minor, settings.Hotfix)
        end)
        return build, build and version or nil
    end

    local in_file, in_game, version = build_in_file(), build_in_game()
    game_build = in_game or in_file
    if game_build then game_build = plain(game_build) end
    -- Both have to name a build that is known. One of them may be missing.
    local known = game_build ~= nil and (not in_file or BUILDS[in_file] == true) and (not in_game or BUILDS[in_game] == true)

    if not known and allowed then
        game_build = (game_build or "not known") .. ", which the mod wasn't made for"
    elseif not known then
        log(string.format("Not started: the mod was made for version %s of the game, and this is another one (build_id.txt: %s, the game: %s%s).",
            MADE_FOR, in_file and plain(in_file) or "not read", in_game and plain(in_game) or "not read", version and ", version " .. version or ""))

        local reason
        if not game_build then
            reason = "The mod can't find out which version of the game this is. It was made for version " .. MADE_FOR .. "."
        elseif version and version ~= MADE_FOR then
            reason = "The game is version " .. version .. " now, and this version of the mod was made for version " .. MADE_FOR .. "."
        else
            reason = "The game was updated since this version of the mod was made."
        end
        local NEW = "\r\n\r\nLook for a new version of the mod at github.com/dreamfarer/equinox-show-jumping/releases."
        local question = reason .. " The mod may work as before, but it <Highlight>may also crash the game</>." .. NEW
        -- What is said where the question can't be asked.
        local refusal = reason .. " The mod stays switched off, so that it can't crash the game." .. NEW

        -- The question is a call into a game the mod doesn't know. Should the
        -- game end by it, the file below is still there at the next start,
        -- and the question isn't tried then: the game doesn't end by it at
        -- every start.
        local mark = folder and folder .. "/notice.txt"
        local left = mark and io.open(mark, "r")
        if left then
            left:close()
            os.remove(mark)
            log("The game ended while this was asked in the main menu the last time: it isn't asked this time.")
            return
        end
        local function unmark()
            if mark then os.remove(mark) end
            mark = nil
        end

        local began, seen_at, shown_at, done = os.clock(), nil, nil, false
        local box, address, accepted = nil, nil, false -- the question while it is open, and whether its first button was pressed
        local stack, aside = nil, false -- what the main menu holds the question in, and whether it was seen off the screen
        local plainly = false -- the question can't be asked: it is only said that the mod is off
        local waits = false -- the main menu was seen with another box

        -- How many boxes the main menu holds in `layer`, and whether the one at
        -- `place` is among them. Fails where the game doesn't tell.
        local function held(layer, place)
            local list = valid(layer) and layer.WidgetList
            local number, found = valid(list) and list:GetArrayNum(), false
            if type(number) ~= "number" then error("the game doesn't tell which boxes its main menu holds", 0) end
            -- Not read beyond its end: UE4SS makes a list longer there.
            for index = 1, place and number or 0 do
                local one = list[index]
                if valid(one) and one:GetAddress() == place then found = true end
            end
            return number, found
        end

        local function write(popup)
            popup["Set Content"](popup, make_text(TITLE), make_text(question))
            popup["Set Accept Button"](popup, make_text(LOAD), RED)
            popup["Set Decline Button"](popup, make_text(KEEP_OFF), GREEN)
        end

        -- Opens the box with the question. Where the game can't ask it, this
        -- fails and leaves no box open.
        local function ask(layout)
            local class = StaticFindObject(BOX)
            if not valid(class) then error("the game doesn't have its box for a question", 0) end
            local layer = layout.ModalLayer
            held(layer)
            RegisterHook(ACCEPTED, function(context)
                if not address then return end
                local ok, pressed = pcall(function() return context:get() end)
                if ok and valid(pressed) and pressed:GetAddress() == address then accepted = true end
            end)
            local popup = layout["Push Modal"](layout, class)
            if not valid(popup) then error("the game didn't open its box for a question", 0) end
            local ok, problem = pcall(function()
                write(popup)
                local _, there = held(layer, popup:GetAddress())
                if not there then error("the game didn't open its box for a question where it holds its boxes", 0) end
                box, address, stack, aside = popup, popup:GetAddress(), layer, false
            end)
            if ok then return end
            -- A box that doesn't say what it asks, or of which the mod can't
            -- tell whether it is open, isn't left open.
            box, address, stack = nil, nil, nil
            pcall(function() popup:DeactivateWidget() end)
            error(problem, 0)
        end

        -- Runs this file again, from its top, as the player said: this time it
        -- is run to its end, which starts the mod.
        local function start()
            local again, problem = loadfile(assert(script, "the mod doesn't know where its file is"))
            if not again then error(problem, 0) end
            again(AT_OWN_RISK)
        end

        local function step()
            local now = os.clock()
            -- The game still runs a moment after it has shown the box.
            if shown_at and now - shown_at >= SETTLED then unmark() end
            if box then
                if not accepted then
                    local told, _, there = pcall(held, stack, address)
                    if told and there and valid(box) then
                        if not box:IsActivated() then
                            aside = true -- it is being closed, or another box was opened over it
                        elseif aside then
                            aside = false
                            if pcall(write, box) then
                                log("Another box was open over the question: it is shown again.")
                            else
                                pcall(function() box:DeactivateWidget() end)
                            end
                        end
                        return
                    end
                end
                box, address, stack, done = nil, nil, nil, true
                unmark()
                if not accepted then return log("The player keeps the mod off.") end
                log("The player lets the mod start in this version of the game.")
                local ok, problem = pcall(start)
                if not ok then log("The mod can't start: " .. tostring(problem)) end
                return
            end
            if shown_at then -- it was said without a question: no answer is waited for
                if now - shown_at >= SETTLED then done = true end
                return
            end
            local hud = FindFirstOf(MENU)
            local layout = valid(hud) and hud.RootLayout
            if not valid(layout) then
                seen_at = nil
                if now - began > GIVE_UP then done = true end
                return
            end
            -- Where the game doesn't tell what its main menu holds, the question
            -- isn't asked, see `ask`, and what is said instead doesn't wait.
            local told, open = pcall(function() return held(layout.ModalLayer) end)
            if told and open > 0 then
                if not waits then log("The main menu shows another box: the mod waits until it is closed.") end
                waits, seen_at = true, nil
                return
            end
            seen_at = seen_at or now
            if now - seen_at < AFTER then return end
            local file = mark and io.open(mark, "w")
            if file then file:close() end
            if not plainly then
                local ok, problem = pcall(ask, layout)
                if ok then
                    shown_at = now
                    return log("Asked in the main menu.")
                end
                -- Should a box have been opened for it, the game takes it off
                -- the screen first: the main menu is given its moment again.
                plainly, seen_at = true, now
                return log("It can't be asked in the main menu: " .. tostring(problem))
            end
            shown_at = now
            layout:ShowMessageBox(make_text(TITLE), make_text(refusal))
            log("Said in the main menu.")
        end
        local loop
        loop = LoopInGameThreadWithDelay(500, function()
            if not done then
                local ok, problem = pcall(step)
                if not ok then
                    -- The game didn't end by it: nothing has to be remembered.
                    unmark()
                    box, address, stack, done = nil, nil, nil, true
                    log("It can't be said in the main menu: " .. tostring(problem))
                end
            end
            -- UE4SS calls this until it is told not to.
            if done and loop and type(CancelDelayedAction) == "function" then pcall(CancelDelayedAction, loop) end
        end)
        return
    end
end

---------------------------------------------------------------------------
-- Files of the mod: settings.txt, courses/, results.csv
---------------------------------------------------------------------------

-- Where the middle of a course is in the world and where its y axis points
-- to, in centimetres and degrees of the game: the riding arena of the game
-- (Green Island), as measured with `esj corner` on 2026-12-03, with its size
-- below. `esj corner` and `esj anchor` replace both.
local anchor = { x = 25871.9, y = -13359.5, z = -3506.0, yaw = 120.0 }
local course_name = nil
local arena = { width = 35.4, length = 64.4 } -- in metres; nil after `esj anchor`, which doesn't measure
local corners = {}   -- the corners entered so far
-- The name of the file of a course, without ".json": nothing that leads out
-- of the courses folder.
local NAME = "^[A-Za-z0-9_%-]+$"
local TITLE_LENGTH = 60 -- of the name a course is shown with, in bytes
-- The rules of a course that says nothing else.
local RULES = { time_allowed = 90, knockdown = 4, refusal = 4, refusals_to_eliminate = 3, time_fault_seconds = 4 }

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
    local width, length = tonumber(values.arena_width), tonumber(values.arena_length)
    if x and y and z and yaw then
        -- The size goes with the middle: an arena that was set with `esj anchor` has none.
        anchor, arena = { x = x, y = y, z = z, yaw = yaw }, nil
        if width and length and width > 0 and length > 0 then arena = { width = width, length = length } end
    end
    if values.course and values.course:match(NAME) then course_name = values.course end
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

local function course_path(name)
    return folder .. "/courses/" .. name .. ".json"
end

-- The name a course is shown with: on one line, not longer than one, and
-- without what a file of someone else or a text field may bring along.
local function clean_title(text)
    if type(text) ~= "string" then return nil end
    -- By their bytes, not by the classes of Lua: those depend on the language
    -- of Windows and would take letters of several bytes apart.
    text = text:gsub("[\0-\31\127]", " "):gsub(" +", " "):match("^ ?(.-) ?$"):sub(1, TITLE_LENGTH)
    -- Not cut in the middle of a letter of several bytes.
    while #text > 0 and not utf8.len(text) do text = text:sub(1, -2) end
    text = text:match("^(.-) ?$")
    return text ~= "" and text or nil
end

-- A name for the file of a course with this title: its letters and digits in
-- lower case with - in between, and a number behind it if another course has
-- that name. `own` is the name the course has now, which it may keep.
local function free_name(title, own)
    local base = title:gsub("[A-Z]", function(letter) return string.char(letter:byte() + 32) end)
        :gsub("[^a-z0-9]+", "-"):gsub("^%-", ""):sub(1, 40):gsub("%-$", "")
    if base == "" then base = "course" end
    local name, number = base, 1
    while name ~= own do
        local file = io.open(course_path(name), "r")
        if not file then break end
        file:close()
        number = number + 1
        name = base .. "-" .. number
    end
    return name
end

-- The order of the names in the file of a course.
local COURSE_ORDER = { "version", "name", "start", "finish", "obstacles", "rules", "type", "x", "y", "rotation", "width", "height",
    "direction", "timeAllowed", "knockdownFaults", "refusalFaults", "refusalsToEliminate", "timeFaultSeconds" }

-- Writes a course to courses/<its name>.json. It is written next to its file
-- and takes its place once it is complete: the course that was there isn't
-- lost if the game ends in between.
local function write_course(saved)
    local function line(value)
        return { x = value.x, y = value.y, rotation = value.rotation, width = value.width }
    end
    local rules = saved.rules
    local data = {
        version = 1, name = saved.title, start = line(saved.start), finish = line(saved.finish), obstacles = {},
        rules = { timeAllowed = rules.time_allowed, knockdownFaults = rules.knockdown, refusalFaults = rules.refusal,
            refusalsToEliminate = rules.refusals_to_eliminate, timeFaultSeconds = rules.time_fault_seconds },
    }
    for index, obstacle in ipairs(saved.obstacles) do
        data.obstacles[index] = { type = obstacle.type, x = obstacle.x, y = obstacle.y, rotation = obstacle.rotation,
            width = obstacle.width, height = obstacle.height, direction = obstacle.both and "both" or "forward" }
    end
    local ok, text = pcall(json.encode, data, COURSE_ORDER)
    if not ok then return false, tostring(text) end

    local path = course_path(saved.name)
    local file = io.open(path .. ".tmp", "wb")
    if not file then return false, "the courses folder of the mod is missing or can't be written to" end
    local written = file:write(text)
    file:close()
    if not written then
        os.remove(path .. ".tmp")
        return false, "the file can't be written"
    end
    os.remove(path)
    if os.rename(path .. ".tmp", path) then return true end
    -- Not put in its place: written there instead.
    file = io.open(path, "wb")
    written = file and file:write(text)
    if file then file:close() end
    if not written then return false, "the file can't be written, the course is in " .. saved.name .. ".json.tmp" end
    os.remove(path .. ".tmp")
    return true
end

-- A course without obstacles: the start and the finish, straight up the
-- arena, to be moved.
local function new_course(name, title)
    local reach = arena and math.max(2, math.min(20, math.floor(arena.length / 2 - 4))) or 20
    local rules = {}
    for key, value in pairs(RULES) do rules[key] = value end
    return {
        name = name, title = title,
        start = { x = 0, y = -reach, rotation = 0, width = GATE_WIDTH },
        finish = { x = 0, y = reach, rotation = 0, width = GATE_WIDTH },
        obstacles = {},
        rules = rules,
    }
end

-- Reads and checks courses/<name>.json. Everything is checked and limited
-- here: a course may come from someone else.
local function read_course(name)
    if type(name) ~= "string" or not name:match(NAME) then
        error("the name of a course has letters, digits, - and _ only", 0)
    end
    local file = io.open(course_path(name), "r")
    if not file then error("there is no " .. name .. ".json in the courses folder of the mod", 0) end
    local text = file:read("a")
    file:close()
    local data = json.decode(text)
    if type(data) ~= "table" or data.version ~= 1 then error("not a course of version 1", 0) end
    if type(data.obstacles) ~= "table" or #data.obstacles > MAX_OBSTACLES then
        error("a course has up to " .. MAX_OBSTACLES .. " obstacles", 0)
    end

    local rules = type(data.rules) == "table" and data.rules or {}
    local course = {
        name = name,
        title = clean_title(data.name) or name,
        start = read_line(data.start, "start"),
        finish = read_line(data.finish, "finish"),
        obstacles = {},
        rules = {
            time_allowed = number_in(rules.timeAllowed, 5, 3600, RULES.time_allowed),
            knockdown = number_in(rules.knockdownFaults, 0, 100, RULES.knockdown),
            refusal = number_in(rules.refusalFaults, 0, 100, RULES.refusal),
            refusals_to_eliminate = math.floor(number_in(rules.refusalsToEliminate, 1, 100, RULES.refusals_to_eliminate)),
            time_fault_seconds = number_in(rules.timeFaultSeconds, 0.1, 60, RULES.time_fault_seconds),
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
-- The file of a course is a drawing of it, in metres around the middle of the
-- arena: x to the right, y up, a rotation clockwise from up, as a compass.
-- The anchor says where that middle is in the world and which heading "up"
-- has there.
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

-- From the world back to the drawing: x, y and the rotation there.
local function to_drawing(origin, x, y, yaw)
    local heading = math.rad(origin.yaw)
    local dx, dy = (x - origin.x) / 100, (y - origin.y) / 100
    return dy * math.cos(heading) - dx * math.sin(heading), dx * math.cos(heading) + dy * math.sin(heading), yaw - origin.yaw
end

-- The point of a line that is nearest to (x, y), and how far away it is.
local function nearest_on(line, x, y)
    local aside = -(x - line.x) * line.forward_y + (y - line.y) * line.forward_x
    aside = math.max(-line.half, math.min(line.half, aside))
    local near_x, near_y = line.x - line.forward_y * aside, line.y + line.forward_x * aside
    return near_x, near_y, math.sqrt((x - near_x) ^ 2 + (y - near_y) ^ 2)
end

local function snap(value, step)
    return math.floor(value / step + 0.5) * step
end

-- A rotation from -180 up to 180 degrees.
local function turned(rotation)
    return (rotation + 180) % 360 - 180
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

local course = nil  -- the course that was read
local built = nil   -- what stands in the world: { world, actors, obstacles, lines, start, finish, arrows, arrows_shown, marked }
-- What of the course the player carries to another place, see the editor:
-- { kind, item, actor, label, arrow, from = where it was, fresh = a new obstacle }
local carried = nil
local aimed = nil   -- the actor the editor is about: it has the game's arrow over it

-- What is carried goes back to where it was; a new obstacle was never part of
-- the course. Returns whether something was carried.
local function put_back()
    local held = carried
    carried = nil
    if held and held.from then held.item.x, held.item.y, held.item.rotation = held.from.x, held.from.y, held.from.rotation end
    return held ~= nil
end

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

-- Moves an actor that stands in the world. The game only moves what may
-- move; when the root of an actor may, its parts may too and go with it.
local function move_actor(actor, place)
    if not valid(actor) then return end
    actor.RootComponent:SetMobility(MOVABLE)
    actor:K2_SetActorLocationAndRotation({ X = place.x, Y = place.y, Z = place.z }, { Pitch = 0, Yaw = place.yaw, Roll = 0 }, false, {}, true)
end

-- Where the number of an obstacle stands: beside it, on the side it is jumped from.
local function number_place(place, obstacle)
    local heading = math.rad(place.yaw)
    return {
        x = place.x - math.sin(heading) * (obstacle.width * 50 + 40),
        y = place.y + math.cos(heading) * (obstacle.width * 50 + 40),
        z = place.z + obstacle.height * 100 + 90,
        yaw = place.yaw + 180,
    }
end

-- Where the sign of the start and of the finish stands: over the line.
local function sign_place(place)
    return { x = place.x, y = place.y, z = place.z + 260, yaw = place.yaw + 180 }
end

-- The way an obstacle is jumped and a line is crossed lies on the ground
-- under it as a white arrow: a shaft, and at its end the triangle the game
-- shows over the next objective of a race. What is jumped from both sides has
-- a triangle at both ends. The arrows are for who builds the course: they
-- are shown to who is on foot and hidden from a rider, see `show_arrows`.
local spawn_arrow, move_arrow, show_arrow
do
    -- The game's triangle is flat, has its point at -Y and is seen from both
    -- sides. `point` and `back` are how far it reaches from its middle, in cm.
    local HEAD = { asset = "/Game/Blueprints/Races/Objectives/ChevronArrow", point = 32.6, back = 26.0 }
    local HEAD_SCALE = 0.9
    local SHAFT_ASSET = "/Engine/BasicShapes/Plane" -- 1 m by 1 m, flat, seen from above
    local SHAFT_WIDTH = 24 -- cm
    -- The material that the green of the game's triangle is made of
    -- (MI_RaceArrow, through MI_EmissiveMaterial, which tints it green): by
    -- itself it is white, and not lit as the green isn't.
    local COLOUR_ASSET = "/Game/Art/Materials/M_Widget3DPassThrough_EyeAdaptiation"
    local REACH = 100     -- cm from the middle of the arrow to its point
    local OVER_GROUND = 5 -- cm, so that the sand doesn't cover it

    -- The parts of the arrow at `place`, each with where it lies:
    -- { mesh, x, y, z, yaw, scale }.
    local function parts_at(place, both)
        local heading = math.rad(place.yaw)
        local forward_x, forward_y = math.cos(heading), math.sin(heading)
        local parts = {}
        local function part(mesh, along, yaw, scale)
            parts[#parts + 1] = {
                mesh = mesh, scale = scale,
                x = place.x + forward_x * along, y = place.y + forward_y * along,
                z = place.z + OVER_GROUND, yaw = place.yaw + yaw,
            }
        end
        -- The shaft ends a little under the triangle.
        local inner = REACH - (HEAD.point + HEAD.back) * HEAD_SCALE + 2
        local from = both and -inner or -REACH
        local head = { X = HEAD_SCALE, Y = HEAD_SCALE, Z = 1 }
        part("shaft", (from + inner) / 2, 0, { X = (inner - from) / 100, Y = SHAFT_WIDTH / 100, Z = 1 })
        part("head", REACH - HEAD.point * HEAD_SCALE, 90, head)
        if both then part("head", HEAD.point * HEAD_SCALE - REACH, -90, head) end
        return parts
    end

    local function spawn_part(world, part, meshes, keep, hidden)
        local class = StaticFindObject("/Script/Engine.StaticMeshActor")
        local mesh = meshes[part.mesh]
        if not valid(class) or not mesh then return nil end
        local actor = spawn(world, class, part)
        if not valid(actor) then return nil end
        keep(actor)
        if hidden then actor:SetActorHiddenInGame(true) end
        -- Nothing walks into it, and who looks for the ground doesn't find it.
        actor:SetActorEnableCollision(false)
        local component = actor.StaticMeshComponent
        component:SetMobility(MOVABLE)
        component:SetStaticMesh(mesh)
        if meshes.colour then component:SetMaterial(0, meshes.colour) end
        actor:SetActorScale3D(part.scale)
        -- It is a marking: without a shadow, and hoofprints don't lie on it.
        try("the shadow of an arrow", function() component:SetCastShadow(false) end)
        try("an arrow without marks on it", function() component:SetReceivesDecals(false) end)
        return actor
    end

    -- Puts the arrow of what stands at `place` on the ground, `hidden` or to
    -- be seen. `keep` is given every actor of it, to take it away with the
    -- course.
    function spawn_arrow(world, place, both, keep, hidden)
        local colour = load_object(COLOUR_ASSET)
        -- Without the white, the shaft would be grey: the triangle alone says
        -- it then, in the game's green.
        local meshes = { head = load_object(HEAD.asset), shaft = colour and load_object(SHAFT_ASSET), colour = colour }
        local arrow = { both = both, actors = {} }
        for index, part in ipairs(parts_at(place, both)) do
            arrow.actors[index] = try("an arrow on the ground", function() return spawn_part(world, part, meshes, keep, hidden) end) or false
        end
        return arrow
    end

    -- Moves an arrow to where what it belongs to stands now.
    function move_arrow(arrow, place)
        if not arrow then return end
        for index, part in ipairs(parts_at(place, arrow.both)) do move_actor(arrow.actors[index], part) end
    end

    -- Shows an arrow or hides it.
    function show_arrow(arrow, shown)
        for _, actor in ipairs(arrow.actors) do
            if valid(actor) then actor:SetActorHiddenInGame(not shown) end
        end
    end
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

    -- The arrows on the ground are shown to who is on foot now, see `show_arrows`.
    local _, riding = get_subject()
    local result = { world = world, actors = {}, obstacles = {}, arrows = {}, arrows_shown = riding == false }
    local function keep(actor)
        if valid(actor) then result.actors[#result.actors + 1] = actor end
        return actor
    end
    local function arrow(place, both)
        local made = spawn_arrow(world, place, both, keep, not result.arrows_shown)
        result.arrows[#result.arrows + 1] = made
        return made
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
        local entry = { actor = actor, line = make_line(place, obstacle.width), both = obstacle.both, place = place, height = obstacle.height }
        result.obstacles[index] = entry
        try("the numbers of the obstacles", function()
            entry.label = keep(spawn_label(world, number_place(place, obstacle), tostring(index), 70))
        end)
        entry.arrow = arrow(place, obstacle.both)
    end

    result.lines = {}
    for key, asset in pairs({ start = START_ASSET, finish = FINISH_ASSET }) do
        local line = course[key]
        local place = to_world(origin, line.x, line.y, line.rotation)
        place.z = ground_at(world, place)
        result[key] = make_line(place, line.width)
        local entry = { place = place }
        result.lines[key] = entry
        local class = load_class(asset)
        if class then
            local actor = keep(spawn(world, class, place))
            if valid(actor) then
                entry.actor = actor
                local scale = { X = 1, Y = line.width / GATE_WIDTH, Z = 1 }
                actor:SetActorScale3D(scale)
                keep_arrow(actor, scale)
                show_objective(actor)
            end
        end
        try("the signs of the lines", function()
            entry.label = keep(spawn_label(world, sign_place(place), key == "start" and "START" or "FINISH", 50))
        end)
        entry.arrow = arrow(place, false)
    end

    built = result
    return true
end

-- Shows the arrows on the ground, or hides them: they say how the course is
-- built, to who is on foot, and a rider has the game's arrow over what is
-- next instead.
local function show_arrows(shown)
    if built.arrows_shown == shown then return end
    built.arrows_shown = shown
    for _, arrow in ipairs(built.arrows) do show_arrow(arrow, shown) end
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

-- What has the game's arrow over it: the obstacle that is next in the round,
-- where the start and the finish have none, and without a round what the
-- editor is about.
local function next_objective()
    if not run then return aimed end
    local obstacle = built.obstacles[run.next]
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

local board_tick, editor_tick, rebuild, check_world -- further down

-- Whether this place of the world is outside of the measured arena. The arena
-- was measured with the horse in its corners, which is not to the centimetre.
local ARENA_MARGIN = 200 -- cm
local function left_arena(x, y, margin)
    margin = margin or ARENA_MARGIN
    if not arena or course.temporary then return false end -- not measured, or `esj test`, which stands anywhere
    local heading = math.rad(anchor.yaw)
    local dx, dy = x - anchor.x, y - anchor.y
    local up = dx * math.cos(heading) + dy * math.sin(heading)
    local right = dy * math.cos(heading) - dx * math.sin(heading)
    return math.abs(right) > arena.width * 50 + margin or math.abs(up) > arena.length * 50 + margin
end

local function tick()
    check_world()
    board_tick()
    if display and not valid(display.widget) then close_display() end -- gone with the map
    if built and (not valid(built.world) or not valid(built.actors[1])) then
        -- The map was left: what stood in it is gone with it.
        close_display()
        put_back()
        built, run, last = nil, nil, nil
        log("The course is gone with the map. It is built again when you are back at the arena.")
    end
    editor_tick()
    if not built then return rebuild() end
    local subject, riding, mount = get_subject()
    if not subject then
        last = nil
        return
    end
    local now = game_time(built.world)
    local location = subject:K2_GetActorLocation()
    local x, y = location.X, location.Y
    show_arrows(not riding)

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

        -- A round is ridden over obstacles: a course without one has none.
        local direction, at = crossed(built.start, 0)
        if direction == 1 and riding and #built.obstacles > 0 and (not run or run.next == 1) and not try("looking for a race of the game", in_race) then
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
    put_back()
    run, last = nil, nil
    return build_course(anchor)
end

-- UE4SS may list the folders of the game as they were when the game started:
-- the courses that were made and deleted since then are remembered here.
local made, deleted = {}, {}

-- The courses in the courses folder of the mod, by the names they were
-- given: { name = of the file, title = of the course }.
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
    local listed = {}
    for _, file_name in ipairs(names) do listed[file_name:lower()] = true end
    for name in pairs(made) do
        if not listed[name .. ".json"] then names[#names + 1] = name .. ".json" end
    end
    local courses = {}
    for _, file_name in ipairs(names) do
        local name = file_name:match("^([A-Za-z0-9_%-]+)%.json$")
        if name and not deleted[name:lower()] then
            local ok, result = pcall(read_course, name)
            if ok then
                courses[#courses + 1] = { name = name, title = result.title }
            else
                log_once(file_name .. " is no course: " .. tostring(result))
            end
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
    put_back()
    clear_course()
    course, course_name, run = nil, nil, nil
    save_settings()
end

-- After a change of the course: a round over what it was is over, its file is
-- written and it is built again. Returns what to say if that didn't work.
local function course_changed()
    if run then give_up("The course was changed: the round is over.") end
    last = nil
    local written, problem = write_course(course)
    if not written then log("The course can't be saved: " .. tostring(problem)) end
    local ok, build_problem = build_course(anchor)
    if not ok then return "The course can't be built: " .. tostring(build_problem) .. "." end
    if not written then return "The course can't be saved: " .. tostring(problem) .. "." end
    return nil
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
-- The menus
--
-- Every menu of the mod is the game's own message box, with parts of the
-- game in the place of its message: its buttons, the headers of its
-- settings, its text field for a name, and the text of the box itself. What
-- is clicked is done on the next tick, not from inside of the function of
-- the game that says so.
--
-- What a menu leads to is shown in the same box, which closes by its own
-- button or when there is nothing more to show. A box isn't closed to open
-- the next one: the game fades a box out, and one that is opened in that
-- time is put on top of it and brings it back when it closes itself
-- (HandleActiveIndexChanged of the game's CommonActivatableWidgetContainerBase
-- only takes away what is above the box that is shown). For the same
-- reason, the box's own second button isn't used: the game closes the box
-- after it, before UE4SS says that it was pressed.
---------------------------------------------------------------------------

local TITLE = "Show jumping"
local menu = nil -- the message box while it is open: { popup, address, size_box, message, actions, field, accept, changed }
local show_message, show_list, choose, show_question, show_field, open, menu_tick, menu_leaving, menu_gone

-- In a block, as the board and the editor below: Lua allows a file 200 local
-- variables at a time, and what is only used in here doesn't count outside.
do
    local POPUP_ASSET = "/Game/UserInterface/Widgets/General/WBP_Warning_Popup"
    local POPUP_FUNCTIONS = POPUP_ASSET .. ".WBP_Warning_Popup_C:"
    local BUTTON_ASSET = "/Game/UserInterface/Widgets/General/WBP_General_Button"
    local BUTTON_CLICKED = BUTTON_ASSET .. ".WBP_General_Button_C:BndEvt__WBP_General_Button_GeneralButton_K2Node_ComponentBoundEvent_0_OnButtonClickedEvent__DelegateSignature"
    local FIELD_ASSET = "/Game/UserInterface/Widgets/General/WBP_General_InputField"
    local FIELD_ENTERED = FIELD_ASSET .. ".WBP_General_InputField_C:BndEvt__WBP_General_InputField_Field_Input_K2Node_ComponentBoundEvent_0_OnEditableTextCommittedEvent__DelegateSignature"
    -- The header over a part of the game's settings: its gold text over a line.
    local HEADER_ASSET = "/Game/UserInterface/Widgets/Menus/SettingsWidgets/WBP_Settings_Divider"
    local ENTER = 1 -- ETextCommit: the text was entered with the Enter key
    local PLAIN = { R = 0.896, G = 0.855, B = 0.753, A = 1.0 } -- the colour of the game's headers
    -- What the background of a button of a list is multiplied with. The game's
    -- own is its picture times (0.79, 0.79, 1.0, 0.62), a grey: these make it
    -- the teal of the game's START RACE, for what is set now, and the red of
    -- the game's buttons for what can't be undone.
    local BUTTON_COLOURS = {
        current = { R = 0.0, G = 1.05, B = 1.0, A = 1.38 },
        warning = { R = 1.27, G = 0.16, B = 0.135, A = 1.38 },
    }
    local LIST_HEIGHT = 560 -- of the 1080 of the screen: a longer list is scrolled
    -- The game's box asks for a width of at least 581.77 for what it shows,
    -- and more for a long text, and gives it 60 less than it asks for, the
    -- space left and right of its place in the box: 521.77, which is why a
    -- button of a list is 520 wide. The box of the mod asks for no more than
    -- that least width, and its text ends its lines within what it is given
    -- then, see `show_message`.
    local BOX_WIDTH, WRAP_AT = 582.0, 520.0
    -- The game takes a box that closes off the screen in 0.4 s, the
    -- TransitionDuration of its layer of message boxes, and a little more.
    local GONE_AFTER = 0.5

    local chosen = nil     -- what was clicked or entered: a function that is run on the next tick
    local closed_at = -100 -- when the last box of the mod closed, by os.clock
    local leaving = nil    -- that box, until it is given back to the game

    -- Puts the box that closed back as the game expects it: it uses it again.
    -- Not before the game has taken it off the screen, where it would be seen.
    local function give_back()
        local box = leaving
        leaving = nil
        if not box or not valid(box.popup) then return end
        try("restoring the message box", function()
            box.size_box:SetContent(box.message)
            box.size_box:ClearMaxDesiredHeight()
            box.popup.Button_OK:SetVisibility(VISIBLE)
        end)
        try("the width of the message box", function()
            box.message.WrapTextAt = 0.0
            box.size_box:ClearMaxDesiredWidth()
        end)
        -- Its own header and buttons are written by what the game runs when the
        -- box closes, see `box_closed`. Not in a box that the game has opened
        -- again by now: that also forgets who waits for its answer.
        try("the texts of the message box", function()
            if box.popup:IsActivated() == false then box.popup:BP_OnDeactivated() end
        end)
    end

    -- The box closed. The game takes about 0.2 s to fade it out, and it keeps
    -- what it showed for that time. When a box closes, the game writes its own
    -- header, "Are you sure?", and its own buttons into it (BP_OnDeactivated
    -- of WBP_Warning_Popup), and UE4SS says so afterwards: what the box said
    -- is written again. The rest is put back when the box is gone.
    local function box_closed()
        local closed = menu
        menu = nil
        if not closed then return end
        closed_at = os.clock()
        leaving = closed
        if not valid(closed.popup) then return end
        try("the message box while it closes", function()
            closed.popup["Set Content"](closed.popup, make_text(closed.title), make_text(closed.text))
            closed.popup["Set Decline Button"](closed.popup, make_text("Close"), PLAIN)
        end)
    end

    local function close_menu()
        local popup = menu and menu.popup
        -- The game says that it closed, see above.
        if valid(popup) then try("closing the message box", function() popup:DeactivateWidget() end) end
        box_closed()
    end

    -- Whether the game is still taking the last box of the mod off the screen:
    -- no menu is opened in that time, see above.
    function menu_leaving()
        return menu == nil and os.clock() - closed_at < GONE_AFTER
    end

    -- The world of the box has ended, see "The world" below: the box is gone
    -- with it, and nothing of it is put back.
    function menu_gone()
        menu, chosen, leaving = nil, nil, nil
    end

    -- What the text field of the message box says: asked from the game's
    -- widget, and from the field in it if that one doesn't say.
    local function entered()
        local field = menu and menu.field
        if not valid(field) then return nil end
        return try("reading the text field", function() return field:GetInputText():ToString() end)
            or try("reading the text in the field", function() return field.Field_Input:GetText():ToString() end)
    end

    -- Shows a message in the game's message box, with the button to close it
    -- only. The box is opened if it isn't open; what it showed is replaced.
    function show_message(title, text)
        if not (menu and valid(menu.popup)) then
            menu = nil
            give_back() -- the game may open the box that closed last
            local layout = FindFirstOf("WBP_OverallUILayout_C")
            local popup_class = load_class(POPUP_ASSET)
            if not valid(layout) or not popup_class then error("the menus of the game aren't there", 0) end
            listen(POPUP_FUNCTIONS .. "BP_OnDeactivated", function(popup)
                if menu and is_object(popup, menu.address) then box_closed() end
            end)
            local popup = layout["Push Modal"](layout, popup_class)
            if not valid(popup) then error("the game didn't open its message box", 0) end
            local message = popup.Text_Message
            menu = { popup = popup, address = popup:GetAddress(), message = message, size_box = message:GetParent() }
        end
        local popup = menu.popup
        menu.actions, menu.field, menu.field_address, menu.accept, menu.focus_at, menu.changed = {}, nil, nil, nil, nil, true
        menu.title, menu.text = title, text or ""
        popup["Set Content"](popup, make_text(title), make_text(menu.text))
        popup["Set Decline Button"](popup, make_text("Close"), PLAIN)
        popup.Button_OK:SetVisibility(COLLAPSED)
        -- The text of the box ends its lines at the width it had on the frame
        -- before, and has none on its first frame: a long text is one line
        -- then and the box as wide as that. From there, the box gets narrower
        -- frame by frame, by the 60 that the text is given less each time. So
        -- the text is told where to end its lines, which it reads when it is
        -- put into a panel, and the box doesn't ask for more than the game's.
        try("the width of the message box", function()
            menu.message.WrapTextAt = WRAP_AT
            menu.size_box:SetMaxDesiredWidth(BOX_WIDTH)
        end)
        menu.size_box:SetContent(menu.message)
        try("the height of the message box", function() menu.size_box:ClearMaxDesiredHeight() end)
        return popup
    end

    -- A list in the message box, of parts of the game. An entry is one of:
    --   { what a button says, what it does, colour = one of BUTTON_COLOURS or nil };
    --     a button that would do nothing isn't shown
    --   { header = what the game's header over a part of the list says }
    --   { note = what the text of the message box says, at this place of the list }
    --   { widget = another part of the game, as its text field }
    function show_list(title, entries)
        local note
        for _, entry in ipairs(entries) do note = note or entry.note end
        local popup = show_message(title, note)
        local button_class = load_class(BUTTON_ASSET)
        local header_class = load_class(HEADER_ASSET) -- without it, the list has no headers
        local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local list = StaticConstructObject(StaticFindObject("/Script/UMG.ScrollBox"), popup.WidgetTree)
        if not button_class or not valid(library) or not valid(list) then error("the buttons of the game aren't there", 0) end
        listen(BUTTON_CLICKED, function(button)
            if not menu then return end
            local ok, object = pcall(function() return button:get() end)
            if ok and valid(object) then chosen = menu.actions[object:GetAddress()] or chosen end
        end)
        local world, controller = UEHelpers.GetWorld(), get_controller()
        local headers = {}
        for index, entry in ipairs(entries) do
            local over = index == 1 and 0 or 14 -- the space over what isn't a button
            if entry.header then
                local header = header_class and library:Create(world, header_class, controller)
                if valid(header) then
                    local text = make_text(entry.header)
                    -- The game's header writes its `Label` when it gets on the screen.
                    try("the text of a header", function() header.Label = text end)
                    local slot = list:AddChild(header)
                    try("the space over a header", function() slot:SetPadding({ Left = 0, Top = over, Right = 0, Bottom = 4 }) end)
                    headers[#headers + 1] = { widget = header, text = text }
                end
            elseif entry.note then
                -- A panel takes what it is given out of where it was: the box gets
                -- its text back when it closes.
                try("the text in the list", function()
                    list:AddChild(menu.message):SetPadding({ Left = 0, Top = over, Right = 0, Bottom = 14 - over })
                end)
            elseif entry.widget then
                local slot = list:AddChild(entry.widget)
                try("the space around a part of the list", function() slot:SetPadding({ Left = 0, Top = 5, Right = 0, Bottom = 5 }) end)
            elseif entry[2] then
                local button = library:Create(world, button_class, controller)
                if valid(button) then
                    button["EXTERNAL Set Button Text"](button, make_text(entry[1]))
                    try("the width of a button", function() button.WidgetTree.RootWidget:SetWidthOverride(520) end)
                    local colour = BUTTON_COLOURS[entry.colour]
                    if colour then try("the colour of a button", function() button.GeneralButton:SetBackgroundColor(colour) end) end
                    local slot = list:AddChild(button)
                    try("the space between buttons", function() slot:SetPadding({ Left = 0, Top = 5, Right = 0, Bottom = 5 }) end)
                    menu.actions[button:GetAddress()] = entry[2]
                end
            end
        end
        menu.size_box:SetContent(list)
        -- Said again now that they are on the screen, should one not have kept it.
        for _, header in ipairs(headers) do
            try("the text of a header", function() header.widget:SetLabel(header.text) end)
        end
        try("the height of the list", function() menu.size_box:SetMaxDesiredHeight(LIST_HEIGHT) end)
    end

    -- A list to choose one of `values` from, written by `name`. The one that is
    -- set now says so and has the colour for it. `back` shows the menu this
    -- came from, for a list that has a button for that.
    function choose(title, values, current, name, apply, back)
        local entries = {}
        for index, value in ipairs(values) do
            local now = value == current
            entries[index] = { name(value) .. (now and "  (now)" or ""), function() return apply(value) end, colour = now and "current" or nil }
        end
        if back then entries[#entries + 1] = { "Back", back } end
        show_list(title, entries)
    end

    -- A question in the message box. Under it, the button that does `action`,
    -- with `label` on it and in `colour` of BUTTON_COLOURS, and the one that
    -- shows the menu this came from.
    function show_question(title, text, label, colour, action, back)
        show_list(title, { { note = text }, { label, action, colour = colour }, { "Back", back } })
    end

    -- The game's text field in the message box, with `value` in it. The Enter
    -- key and the button with `label` give what it says to `action`; another
    -- button shows the menu this came from.
    function show_field(title, value, label, action, back)
        local class = load_class(FIELD_ASSET)
        local library = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        if not class or not valid(library) then error("the text field of the game isn't there", 0) end
        local field = library:Create(UEHelpers.GetWorld(), class, get_controller())
        if not valid(field) then error("the text field of the game can't be made", 0) end
        listen(FIELD_ENTERED, function(context, _, method)
            if not menu or not menu.accept or not is_object(context, menu.field_address) then return end
            local ok, how = pcall(function() return method:get() end)
            if ok and how == ENTER then chosen = menu.accept end
        end)
        -- What the empty field says; the game's is "Header".
        try("the hint of the text field", function() field.ButtonVariable = make_text("Name of the course") end)
        -- What the field says is read when this is done, on the next tick.
        local function accept() return action(entered()) end
        show_list(title, { { widget = field }, { label, accept }, { "Back", back } })
        if value then try("the text of the field", function() field["Set Text"](field, make_text(value)) end) end
        menu.field, menu.field_address, menu.accept = field, field:GetAddress(), accept
        menu.focus_at = os.clock() + 0.2 -- once the game has put the box on the screen
    end

    -- Shows a menu with one of the functions above. One that can't be shown
    -- isn't left half open.
    function open(show_menu, ...)
        local ok, problem = pcall(show_menu, ...)
        if ok then return true end
        close_menu()
        log("The menu can't be shown: " .. tostring(problem))
        return false
    end

    function menu_tick()
        if leaving and not menu_leaving() then give_back() end
        if menu and menu.focus_at and os.clock() >= menu.focus_at then
            menu.focus_at = nil
            -- So that a name is typed without a click into the field first. With
            -- a gamepad, the game makes the field one that can't be typed in.
            if valid(menu.field) then
                try("the cursor in the text field", function() menu.field.Field_Input:SetKeyboardFocus() end)
            end
        end
        if not chosen then return end
        local action = chosen
        chosen = nil
        if menu then menu.changed = false end
        -- What an action returns is said. One that says something or shows the
        -- next menu leaves the box open; after any other one it is closed.
        local ok, said = pcall(action)
        if not ok then
            log("That didn't work: " .. tostring(said))
            said = "That didn't work, see UE4SS.log."
        end
        if type(said) == "string" then
            open(show_message, TITLE, said)
        elseif not (menu and menu.changed) then
            close_menu()
        end
    end
end

---------------------------------------------------------------------------
-- The board: where a course is chosen, made, renamed and deleted
--
-- The race board next to the arena gets a second point to interact with, on
-- its right. It is an actor of the game's own board whose board isn't shown:
-- it brings the game's prompt and the functions of the game that say when it
-- was used.
---------------------------------------------------------------------------

local point = nil        -- { actor, address, distance } the second point of the board
local tool = nil         -- the point that goes with the player in the arena, see the editor
local menu_wanted = false
local spawn_board

do
    local BOARD_ASSET = "/Game/Blueprints/Races/BP_RaceStartBoard"
    local BOARD_FUNCTIONS = BOARD_ASSET .. ".BP_RaceStartBoard_C:"
    local BOARD_RANGE = 30000 -- cm around the middle of the arena
    -- Where the point is on the board, in its own axes: the game's own point is
    -- at X = -40, on the left for who stands in front of it.
    local POINT_PLACE = { X = 95.0, Y = 5.0, Z = 110.0 }
    -- The rules of a course: what the menu calls them and the values it offers.
    local RULE_MENU = {
        { key = "time_allowed", name = "Time allowed", unit = " s", values = { 30, 45, 60, 75, 90, 105, 120, 150, 180, 240, 300 } },
        { key = "knockdown", name = "Faults for a knockdown", unit = "", values = { 0, 1, 2, 3, 4, 5, 6, 8, 10 } },
        { key = "refusal", name = "Faults for a refusal", unit = "", values = { 0, 1, 2, 3, 4, 5, 6, 8, 10 } },
        { key = "refusals_to_eliminate", name = "Refusals that eliminate", unit = "", values = { 1, 2, 3, 4, 5 } },
        { key = "time_fault_seconds", name = "One time fault per started", unit = " s", values = { 0.5, 1, 2, 3, 4, 5, 10 } },
    }
    -- The page of the board that says how the mod is used: the one place for
    -- that, the menus themselves say nothing of it. The text of the game's
    -- message box is rich text with the styles of the game's TutorialText:
    -- `Highlight` is the bold white it uses in its own messages, and a line
    -- ends as it does there.
    local HOW_TITLE = "How it works"
    local HOW_IT_WORKS = table.concat({
        "<Highlight>Riding a round</>",
        "Choose a course at this board. Ride through the start, jump the obstacles in the order of their numbers and ride through the finish. "
            .. "The arrow of the game is over the obstacle that is next.",
        "A knockdown, a refusal and every started stretch of time over the time allowed give faults. Too many refusals eliminate you. "
            .. "Rules at this board sets all of that for the course in the arena. If you leave the arena, the round is over.",
        "",
        "<Highlight>Building a course</>",
        "New course at this board puts a start and a finish into the arena. Get off your horse, walk into the arena and look at the ground near you: "
            .. "the key to interact places an obstacle. You carry it until the same key sets it down.",
        "Look at an obstacle, the start or the finish to move or change it. Number in the menu of an obstacle is its place in the order.",
        "An obstacle is jumped the way you look when you set it down: the white arrow on the ground shows it.",
        "Every change is saved at once.",
    }, "\r\n")

    local board_looked = -100
    local show_courses

    -- A board says whether it can be used and that it was. The points of the mod
    -- are boards of the game: both are listened to.
    local function listen_to_boards()
        if not load_class(BOARD_ASSET) then return false end
        local function address_of(context)
            local ok, object = pcall(function() return context:get() end)
            return ok and valid(object) and object:GetAddress() or nil
        end
        local can = listen(BOARD_FUNCTIONS .. "CanInteract", function(context)
            -- A board without a race says no. What is returned here replaces that;
            -- the parameters are the controller and who interacts, not the answer.
            local address = address_of(context)
            if not address then return end
            if point and address == point.address then return true end
            if tool and tool.usable and address == tool.address then return true end
        end)
        local used = listen(BOARD_FUNCTIONS .. "OnClientInteraction", function(context)
            local address = address_of(context)
            if not address then return end
            if point and address == point.address then menu_wanted = true end
            if tool and tool.usable and address == tool.address then tool.used = true end
        end)
        return can and used
    end

    -- A board of the game that is only a point to interact with: no second
    -- board to see or to walk into.
    function spawn_board(location, rotation)
        local world = UEHelpers.GetWorld()
        local class = load_class(BOARD_ASSET)
        if not valid(world) or not class or not listen_to_boards() then return nil end
        local actor = world:SpawnActor(class, location, rotation)
        if not valid(actor) then return nil end
        try("hiding the board of a point", function()
            actor.SM_InformationBoard_Races_A:SetVisibility(false, false)
            actor.SM_InformationBoard_Races_A:SetCollisionEnabled(NO_COLLISION)
            actor.BlockHorse:SetCollisionEnabled(NO_COLLISION)
        end)
        return actor
    end

    -- How far a place of the world is from the middle of the arena, over the ground.
    local function from_arena(place)
        return math.sqrt((place.X - anchor.x) ^ 2 + (place.Y - anchor.y) ^ 2)
    end

    -- The race board that is nearest to the middle of the arena, of those that
    -- are in the world now.
    local function find_board()
        local boards = FindAllOf("BP_RaceStartBoard_C")
        local best, best_distance
        for _, board in ipairs(boards or {}) do
            local address = valid(board) and board:GetAddress()
            if address and not (point and address == point.address) and not (tool and address == tool.address) then
                local distance = from_arena(board:K2_GetActorLocation())
                if distance < BOARD_RANGE and (not best or distance < best_distance) then best, best_distance = board, distance end
            end
        end
        return best, best_distance
    end

    -- Puts the point at this board: a new one, or the one that is at another
    -- board, which is moved as the point of the editor is.
    local function place_point(board, distance)
        local location, rotation = board:K2_GetActorLocation(), board:K2_GetActorRotation()
        location = { X = location.X, Y = location.Y, Z = location.Z }
        rotation = { Pitch = rotation.Pitch, Yaw = rotation.Yaw, Roll = rotation.Roll }
        local actor = point and point.actor
        if actor then
            -- The game only moves what may move.
            if not try("moving the point to another race board", function()
                actor.RootComponent:SetMobility(MOVABLE)
                actor:K2_SetActorLocationAndRotation(location, rotation, false, {}, true)
                return true
            end) then return end
        else
            actor = spawn_board(location, rotation)
            if not actor then return log_once("The point at the race board can't be put into the world.") end
            try("the place of the point", function()
                actor.Interactable:K2_SetRelativeLocation(POINT_PLACE, false, {}, true)
            end)
            try("the name of the point", function()
                actor.Interactable:SetInteractionNameText(make_text(TITLE))
                actor.Interactable:SetInteractionActionText(make_text("Choose course"))
            end)
        end
        point = { actor = actor, address = actor:GetAddress(), distance = distance, at = location }
        try("the size of the board", function() actor:SetActorScale3D(board:GetActorScale3D()) end)
        log(string.format("The point to choose a course is at the race board %.0f m from the middle of the arena.", distance / 100))
    end

    local function choose_course(name)
        local ok, problem = load_course(name)
        if ok then
            local warning = outside_arena()
            if warning then log(warning) end
            return nil
        end
        log("That didn't work: " .. tostring(problem))
        return "That course can't be built: " .. tostring(problem) .. "."
    end

    -- A new course with the name that was entered: it is saved, chosen and
    -- built, with a start and a finish and nothing in between yet.
    local function create_course(text)
        local title = clean_title(text)
        if not title then return "A course needs a name." end
        local fresh = new_course(free_name(title), title)
        local written, problem = write_course(fresh)
        if not written then return "The course can't be saved: " .. tostring(problem) .. "." end
        made[fresh.name], deleted[fresh.name] = true, nil
        course, course_name = fresh, fresh.name
        save_settings()
        local ok, build_problem = show()
        if not ok then return "The course is saved, but it can't be built: " .. tostring(build_problem) .. "." end
        return nil -- the box closes, as after a course was chosen
    end

    -- The course gets the name that was entered, and its file one that goes with it.
    local function rename_course(text)
        local title = clean_title(text)
        if not title then return "A course needs a name." end
        if not course or course.temporary then return nil end
        local old_name, old_title = course.name, course.title
        course.name, course.title = free_name(title, old_name), title
        local written, problem = write_course(course)
        if not written then
            course.name, course.title = old_name, old_title
            return "The course can't be renamed: " .. tostring(problem) .. "."
        end
        if course.name ~= old_name then
            os.remove(course_path(old_name))
            made[old_name:lower()], deleted[old_name:lower()] = nil, true
            made[course.name], deleted[course.name] = true, nil
            course_name = course.name
            save_settings()
        end
        show_courses() -- with the new name in it
    end

    -- Deletes the course in the file of this name. The one that stands in the
    -- arena is taken away with its file.
    local function delete_course(name)
        os.remove(course_path(name))
        local file = io.open(course_path(name), "r")
        if file then
            file:close()
            return "The file of the course can't be deleted."
        end
        made[name:lower()], deleted[name:lower()] = nil, true
        if course and not course.temporary and course.name == name then drop_course() end
        log("The course " .. name .. " was deleted.")
        show_courses() -- without it
    end

    -- The rules of the course, each with the list of what it can be. A rule
    -- that was changed is saved, and the rules are shown again.
    local function show_rules()
        if not course or course.temporary then return end
        local entries = {}
        for index, rule in ipairs(RULE_MENU) do
            local function text(value) return string.format("%g%s", value, rule.unit) end
            local current = course.rules[rule.key]
            entries[index] = { rule.name .. ": " .. text(current), function()
                -- A course of someone else may have another value: it is in the list too.
                local values, listed = {}, false
                for _, value in ipairs(rule.values) do
                    values[#values + 1] = value
                    listed = listed or value == current
                end
                if not listed then
                    values[#values + 1] = current
                    table.sort(values)
                end
                choose(rule.name, values, current, text, function(value)
                    course.rules[rule.key] = value
                    local written, problem = write_course(course)
                    if not written then return "The course can't be saved: " .. tostring(problem) .. "." end
                    show_rules()
                end, show_rules)
            end }
        end
        entries[#entries + 1] = { "Back", show_courses }
        show_list("Rules of " .. course.title, entries)
    end

    -- Deleting has a menu of its own: every course, and each one asks before
    -- it is gone.
    local function show_delete()
        local entries = { { header = "Delete which course?" } }
        for _, entry in ipairs(list_courses()) do
            entries[#entries + 1] = { entry.title, function()
                show_question("Delete " .. entry.title, "The course and its file are deleted. That can't be undone.", "Delete", "warning",
                    function() return delete_course(entry.name) end, show_delete)
            end, colour = "warning" }
        end
        entries[#entries + 1] = { "Back", show_courses }
        show_list("Delete a course", entries)
    end

    -- The menu of the board, in three parts under the game's headers: the
    -- courses to choose from, what can be done with the one that is chosen,
    -- and making and deleting courses.
    show_courses = function()
        local courses = list_courses()
        local entries = {}
        if #courses > 0 then entries[1] = { header = "Choose a course" } end
        for _, entry in ipairs(courses) do
            local current = built and course and course.name == entry.name
            entries[#entries + 1] = { entry.title .. (current and "  (built)" or ""), function() return choose_course(entry.name) end,
                colour = current and "current" or nil }
        end
        if course then
            local title = course.title
            entries[#entries + 1] = { header = (built and "In the arena: " or "Chosen: ") .. title }
            if not course.temporary then
                entries[#entries + 1] = { "Rename", function() show_field("Rename " .. title, title, "Rename", rename_course, show_courses) end }
                entries[#entries + 1] = { "Rules", show_rules }
            end
            entries[#entries + 1] = { "Clear the arena", drop_course }
        end
        if #entries > 0 then entries[#entries + 1] = { header = "More" } end
        entries[#entries + 1] = { HOW_TITLE, function() show_list(HOW_TITLE, { { note = HOW_IT_WORKS }, { "Back", show_courses } }) end }
        entries[#entries + 1] = { "New course", function() show_field("New course", nil, "Create", create_course, show_courses) end }
        if #courses > 0 then entries[#entries + 1] = { "Delete a course", show_delete, colour = "warning" } end
        show_list(TITLE, entries)
    end

    board_tick = function()
        -- What was asked for from inside of a function of the game is done here,
        -- once the game is through with the last box.
        if menu_wanted and not menu_leaving() then
            menu_wanted = false
            open(show_courses)
        end
        menu_tick()

        if os.clock() - board_looked < 1 then return end
        board_looked = os.clock()
        if point and not valid(point.actor) then point = nil end -- taken away by the game
        if not get_subject() then return end
        -- The boards of the game come into the world with the land around
        -- them, one after the other: the first one that is there needn't be
        -- the one at the arena. So the mod keeps looking, and the point moves
        -- to a board that is nearer to the arena than its own, by more than a
        -- metre. The arena may be another one by now, too.
        local board, distance = find_board()
        if not board then return end
        if point then
            point.distance = from_arena(point.at)
            if distance > point.distance - 100 then return end
        end
        place_point(board, distance)
    end
end

---------------------------------------------------------------------------
-- The editor: changing the course in the arena, on foot
--
-- A point to interact with goes with the player: one more board of the game
-- that isn't shown, as at the race board. What it offers depends on what the
-- player looks at, within 10 m of where they stand: to move, change or remove
-- the obstacle or the line there, which has the game's arrow over it, and on
-- the ground of the arena to place a new obstacle. Who looks at neither is
-- offered nothing. What is moved is carried: it stays in front of the player and
-- looks where they look until it is set down. Every change is written to
-- the file of the course at once.
--
-- What is looked at is what the middle of the screen shows: the line from
-- the camera along its view is followed to an obstacle or to the ground.
-- That is the same in first and in third person, where the camera is behind
-- the player and looks past their head: how far down someone looks says how
-- far from them the ground is that they look at, wherever the camera is.
--
-- Where the point is, and the game's card with it: on what it offers to
-- change, in the middle of the top rail of an obstacle or between the flags
-- of a line, and it stays there wherever on it the player looks. What is
-- carried has it too and takes it along. Only to place a new obstacle, which
-- has nothing to be on yet, it goes with the camera: 2.5 m from the player
-- where the camera looks, in first and in third person, but 12 degrees under
-- it.
--
-- How the game picks the point that is meant (UpdateNearbyTargetsValues and
-- UpdateFocusTarget of its InteractorComponent): a point counts within its
-- range around the character, over the ground, and of those that count, the
-- one nearest to where the camera looks wins, as seen from the camera. (The
-- game has limits of 10 and 25 degrees for that angle, but holds them
-- against an angle in radians, which is never that large.) So what the game
-- itself offers, as a horse to mount, wins when it is looked at more closely
-- than the point: than those 12 degrees for a new obstacle, and than the
-- middle of what stands otherwise.
--
-- How far from the player the point can be. The range of a board is 3 m
-- (InteractionRange, which IsInRangeAndArea reads each time): this point is
-- given 12 m, which is as far as the game finds it at all. A point is in the
-- game's index of points (UBroadphaseSubsystem) as a circle of its range or
-- of its range for a hint, the larger one, as they are when it comes into
-- the world: 10 m (AddToBroadphase, in BeginPlay only). The game looks 2 m
-- around the player there (FindNearbyTargets), and the index only hears of
-- a point that has moved by more than 2 m (OnUpdateTransform). So the point
-- is kept within 9.5 m of the player: on something whose middle is further
-- away, it is as near to the middle as that allows. The range for a hint is
-- set to the same 12 m: between the two ranges, the game makes the card
-- smaller (UpdateNearbyTargets).
--
-- A point that offers nothing says that it can't be used (CanInteract of its
-- board): the game doesn't pick such a point (UpdateFocusTarget), and leaves
-- it out when it looks for the points around the player, which it does four
-- times a second (ShouldBeConsidered, FindNearbyTargets). Its card is hidden
-- as well (SetHideWidget), which the game does at once.
---------------------------------------------------------------------------

do
    local EDIT_RANGE = 30000   -- cm around the middle of the arena, for an arena that isn't measured
    local CARRY_AHEAD = 300    -- cm in front of the player: where what is carried is
    local GRID, TURN = 0.5, 15 -- metres and degrees of the drawing that what is carried keeps to
    local EDGE = 0.5           -- metres from the edge of the arena that the middle of what is carried keeps
    local NOT_MOUNTED = 1      -- EInteractionMountedOptions
    local LINE_WIDTHS = { 2, 3, 4, 5, 6, 8, 10, 12 }
    local LINES = { "start", "finish" }

    local every_frame = false -- whether UE4SS calls `follow` on every frame
    local tool_tried = -100

    -- Where the player stands, on foot, where the camera looks and where it is.
    local function view()
        local controller = get_controller()
        local character = controller and controller.PlayerCharacter
        if not valid(character) then return nil end
        local feet = feet_of(character)
        try("the heading of the camera", function()
            local rotation = controller.PlayerCameraManager:GetCameraRotation()
            if type(rotation.Yaw) == "number" and type(rotation.Pitch) == "number" then feet.yaw, feet.pitch = rotation.Yaw, rotation.Pitch end
        end)
        try("the place of the camera", function()
            local location = controller.PlayerCameraManager:GetCameraLocation()
            if feet.pitch and type(location.X) == "number" then feet.camera = { x = location.X, y = location.Y, z = location.Z } end
        end)
        return feet
    end

    -- Where the point is, see above: `point_place` to place a new obstacle,
    -- `pin_place` on what stands or is carried. In a block of their own, as
    -- `looked_at` below.
    local point_place, pin_place
    do
        local POINT_AHEAD = 250    -- cm from the player, over the ground: where the point for a new obstacle is
        local POINT_UNDER = 12     -- degrees under where the camera looks
        local POINT_HEIGHT = 80    -- cm over the ground: where that point is if the camera can't be asked
        local POINT_REACH = 950    -- cm from the player, over the ground: no point is further away
        local LINE_PIN = 100       -- cm over the ground: where the point is between the flags of a line

        -- POINT_AHEAD from the player, where the camera looks but for POINT_UNDER.
        function point_place(feet)
            local heading = math.rad(feet.yaw)
            local forward_x, forward_y = math.cos(heading), math.sin(heading)
            local camera = feet.camera
            if not camera then return feet.x + forward_x * POINT_AHEAD, feet.y + forward_y * POINT_AHEAD, feet.z + POINT_HEIGHT end
            -- How far along the view that is: in third person, the camera is behind the player.
            local back_x, back_y = camera.x - feet.x, camera.y - feet.y
            local along = back_x * forward_x + back_y * forward_y
            local reach = math.sqrt(math.max(0, along ^ 2 - back_x ^ 2 - back_y ^ 2 + POINT_AHEAD ^ 2)) - along
            local slope = math.tan(math.rad(math.max(-80, math.min(80, feet.pitch - POINT_UNDER))))
            -- Not under the ground: nearer along the view instead.
            if slope < 0 then reach = math.min(reach, (camera.z - feet.z - 10) / -slope) end
            reach = math.max(reach, 1)
            return camera.x + forward_x * reach, camera.y + forward_y * reach, camera.z + slope * reach
        end

        -- On what stands on `line`, over the ground at `ground`: in its middle,
        -- on the top rail of an obstacle that is `height` metres high, or
        -- LINE_PIN up between the flags of a line, which has no height. If
        -- the middle is further than POINT_REACH from the player, it is the
        -- place between its ends that is nearest to the middle and within
        -- that, or else the one nearest to the player.
        function pin_place(feet, line, ground, height)
            local x, y = feet.x - line.x, feet.y - line.y
            -- Where the player stands, along the rails from the middle and away from them.
            local along, away = y * line.forward_x - x * line.forward_y, x * line.forward_x + y * line.forward_y
            local reach = math.sqrt(math.max(0, POINT_REACH ^ 2 - away ^ 2))
            local aside = math.max(along - reach, math.min(along + reach, 0))
            aside = math.max(-line.half, math.min(line.half, aside))
            return line.x - line.forward_y * aside, line.y + line.forward_x * aside, ground + (height and height * 100 or LINE_PIN)
        end
    end

    -- What the player looks at, see `looked_at` at the end of this block. In
    -- a block of its own, as the editor itself: what is only used in here
    -- doesn't count against the 200 local variables of the file.
    local looked_at
    do
        local LOOK_RADIUS = 1000   -- cm around the player: what is looked at within it is offered
        local LOOK_KEPT = 100      -- cm further for what is offered already: it doesn't flicker at the edge
        local EYES = 160           -- cm over the ground: where the player looks from if the camera can't be asked,
        local EYES_DOWN = -25      -- and how many degrees down
        -- The box around what stands on a line, for whether it is looked at: the
        -- game's posts with their flags are 33 cm wide, 12 cm deep and 205 cm
        -- high, and the rails lie between them. BOX_DEPTH and BOX_OVER leave
        -- room to aim at something that thin.
        local BOX_DEPTH = 30       -- cm to both sides of the line
        local BOX_OVER = 30        -- cm over the top rail of an obstacle
        local POST_WIDTH = 35      -- cm past each end of the rails
        local POST_HEIGHT = 205
        local FLAGS_APART = 1.3    -- the flags of a line reach this much of its half width from its middle

        -- The line the player looks along: where it starts, at the camera, its
        -- direction, and from how far along it on something is looked at. In third
        -- person the camera is behind the player, and what stands between the two
        -- isn't what they look at.
        local function sight(feet)
            local camera = feet.camera or { x = feet.x, y = feet.y, z = feet.z + EYES }
            local pitch, heading = math.rad(feet.camera and feet.pitch or EYES_DOWN), math.rad(feet.yaw)
            local level = math.cos(pitch)
            local forward_x, forward_y = math.cos(heading), math.sin(heading)
            local from = 0
            if level > 0.01 then from = math.max(0, ((feet.x - camera.x) * forward_x + (feet.y - camera.y) * forward_y) / level) end
            return { x = camera.x, y = camera.y, z = camera.z, dx = level * forward_x, dy = level * forward_y, dz = math.sin(pitch), from = from }
        end

        -- One pair of sides of a box: what of the line of sight from `near` to
        -- `far` lies between `low` and `high`, for a line that starts at `start`
        -- there and goes on by `direction`. Nil if nothing of it does.
        local function between(near, far, start, direction, low, high)
            if math.abs(direction) < 1e-6 then
                if start < low or start > high then return nil end
                return near, far
            end
            local first, second = (low - start) / direction, (high - start) / direction
            if first > second then first, second = second, first end
            near, far = math.max(near, first), math.min(far, second)
            if near > far then return nil end
            return near, far
        end

        -- Where the line of sight goes through a box that stands on `line`: how
        -- far along it goes in and comes out, or nil if it misses the box. The box
        -- reaches from `left` to `right` along the line, BOX_DEPTH to both of its
        -- sides, and from the ground at `base` up to `top`.
        local function through(ray, line, base, left, right, top)
            local x, y = ray.x - line.x, ray.y - line.y
            local near, far = between(-math.huge, math.huge, x * line.forward_x + y * line.forward_y,
                ray.dx * line.forward_x + ray.dy * line.forward_y, -BOX_DEPTH, BOX_DEPTH)
            if near then
                near, far = between(near, far, y * line.forward_x - x * line.forward_y, ray.dy * line.forward_x - ray.dx * line.forward_y, left, right)
            end
            if near then near, far = between(near, far, ray.z - base, ray.dz, 0, top) end
            return near, far
        end

        -- What the player looks at within LOOK_RADIUS of where they stand: an
        -- obstacle, the start or the finish, or the ground of the arena. Returns "obstacle"
        -- with its number, "start" or "finish", each with what stands there, or
        -- "place" for the ground, or nil. What is offered now, `kept` with
        -- `kept_index`, is looked at up to LOOK_KEPT further away.
        function looked_at(feet, kept, kept_index)
            local ray = sight(feet)
            local function within(along, kind, index)
                local x, y = ray.x + ray.dx * along - feet.x, ray.y + ray.dy * along - feet.y
                local radius = LOOK_RADIUS + ((kind == kept and index == kept_index) and LOOK_KEPT or 0)
                return x * x + y * y <= radius * radius
            end

            -- The nearest obstacle or line the player looks at, past where they stand.
            local best, kind, index, entry = math.huge, nil, nil, nil
            local function look(line, base, left, right, top, what, number, standing)
                local near, far = through(ray, line, base, left, right, top)
                if not near or far < ray.from then return end
                near = math.max(near, ray.from)
                if near < best then best, kind, index, entry = near, what, number, standing end
            end
            for number, obstacle in ipairs(built.obstacles) do
                local line, base = obstacle.line, obstacle.place.z
                local _, _, away = nearest_on(line, feet.x, feet.y)
                if away <= LOOK_RADIUS + LOOK_KEPT then
                    -- The rails, and the two posts with their flags, which are higher.
                    look(line, base, -line.half, line.half, obstacle.height * 100 + BOX_OVER, "obstacle", number, obstacle)
                    look(line, base, -line.half - POST_WIDTH, -line.half, POST_HEIGHT, "obstacle", number, obstacle)
                    look(line, base, line.half, line.half + POST_WIDTH, POST_HEIGHT, "obstacle", number, obstacle)
                end
            end
            for _, key in ipairs(LINES) do
                -- A line is its two flags and what is between them.
                local line = built[key]
                local reach = line.half * FLAGS_APART
                look(line, built.lines[key].place.z, -reach, reach, POST_HEIGHT, key, nil, built.lines[key])
            end
            if kind then
                if within(best, kind, index) then return kind, index, entry end
                return nil -- too far away, and in front of the ground there
            end

            -- Otherwise the ground, for who looks down at it inside of the arena:
            -- to its edge and no further, as nothing is set down outside of it.
            if ray.dz < -0.01 then
                local along = (ray.z - feet.z) / -ray.dz
                if along > 0 and within(along, "place", nil) and not left_arena(ray.x + ray.dx * along, ray.y + ray.dy * along, 0) then
                    return "place"
                end
            end
            return nil
        end
    end

    local function spawn_tool(subject)
        local location = subject:K2_GetActorLocation()
        local actor = spawn_board({ X = location.X, Y = location.Y, Z = location.Z }, { Pitch = 0, Yaw = 0, Roll = 0 })
        if not actor then
            log_once("The point to change the course can't be put into the world.")
            return false
        end
        local component = actor.Interactable
        tool = { actor = actor, address = actor:GetAddress(), component = component, at = { x = location.X, y = location.Y, z = location.Z },
            active = false, usable = false, used = false }
        -- The game looks for a point around its actor, not around the point: the
        -- actor is moved, with the point in its middle.
        try("letting the editor's point move", function() actor.RootComponent:SetMobility(MOVABLE) end)
        try("the place of the editor's point", function() component:K2_SetRelativeLocation({ X = 0, Y = 0, Z = 0 }, false, {}, true) end)
        -- An obstacle or the ground between the camera and the point doesn't hide it.
        try("seeing the editor's point through an obstacle", function() component.bIgnoreLineOfSightChecks = true end)
        try("the editor's point for who is on foot", function() component.MountedOptions = NOT_MOUNTED end)
        -- Used, and shown at its full size, from as far as the game finds it, see above.
        try("the range of the editor's point", function() component.InteractionRange, component.InteractionHintRange = 1200, 1200 end)
        try("the name of the editor's point", function() component:SetInteractionNameText(make_text(TITLE)) end)
        -- Not shown before it offers something, see `offer`.
        try("hiding the editor's point", function() component:SetHideWidget(true) end)
        log("The point to change the course is in the world.")
        return true
    end

    -- What the point offers to do: the game's card of a point only shows
    -- this. A point that offers nothing, with nil, isn't shown.
    local function offer(text)
        if tool.text == text then return end
        tool.text = text
        try("the text of the editor's point", function()
            if text then tool.component:SetInteractionActionText(make_text(text)) end
            -- The card reads the text when the point is shown, which this repeats.
            tool.component:SetHideWidget(text == nil)
        end)
    end

    -- The point rests: it offers nothing and can't be used.
    local function rest()
        tool.active, tool.usable, tool.used = false, false, false
        offer(nil)
    end

    local function move_tool(x, y, z)
        local at = tool.at
        if math.abs(at.x - x) < 1 and math.abs(at.y - y) < 1 and math.abs(at.z - z) < 1 then return end
        at.x, at.y, at.z = x, y, z
        try("moving the editor's point", function() tool.actor:K2_SetActorLocation({ X = x, Y = y, Z = z }, false, {}, true) end)
    end

    -- Where what is carried is in the drawing: in front of the player, on the
    -- grid, inside of the arena, looking where the player looks. So it is
    -- jumped, or crossed, from where the player stands to where they look.
    local function carry_place(feet)
        local heading = math.rad(feet.yaw)
        local x, y, rotation = to_drawing(anchor, feet.x + math.cos(heading) * CARRY_AHEAD, feet.y + math.sin(heading) * CARRY_AHEAD, feet.yaw)
        local reach_x, reach_y = 500, 500
        if arena then reach_x, reach_y = math.max(0, arena.width / 2 - EDGE), math.max(0, arena.length / 2 - EDGE) end
        x = snap(math.max(-reach_x, math.min(reach_x, x)), GRID)
        y = snap(math.max(-reach_y, math.min(reach_y, y)), GRID)
        return x, y, turned(snap(rotation, TURN))
    end

    -- Puts what is carried where `carry_place` says, when that changes.
    local function follow_carried(feet)
        local item = carried.item
        local x, y, rotation = carry_place(feet)
        if x == item.x and y == item.y and rotation == item.rotation then return end
        item.x, item.y, item.rotation = x, y, rotation
        local place = to_world(anchor, x, y, rotation)
        place.z = feet.z
        try("moving what is carried", function()
            move_actor(carried.actor, place)
            move_actor(carried.label, carried.kind == "obstacle" and number_place(place, item) or sign_place(place))
            move_arrow(carried.arrow, place)
        end)
    end

    -- Moves what is carried to where the player is and looks, and the point
    -- onto what it offers to change, or to where the camera looks. It is
    -- called on every frame where UE4SS can do that: on every tick only, what
    -- goes with the camera would stutter behind it.
    local function follow()
        if not tool or not tool.active or not built or not course then return end
        -- Between two ticks, the world may have ended: the point is gone then.
        check_world()
        if not tool then return end
        local feet = view()
        if not feet then return end
        if carried then
            follow_carried(feet)
            local item = carried.item
            move_tool(pin_place(feet, make_line(to_world(anchor, item.x, item.y, item.rotation), item.width), feet.z, item.height))
            tool.kind, tool.index, tool.usable, aimed = nil, nil, true, carried.actor
            return offer(carried.kind == "obstacle" and "Set down obstacle" or "Set down " .. carried.kind)
        end

        -- What the player looks at is meant: an obstacle or a line to change,
        -- or the ground for a new obstacle, while the course has room for one.
        local kind, index, entry = looked_at(feet, tool.kind, tool.index)
        if kind and kind ~= "place" then
            move_tool(pin_place(feet, kind == "obstacle" and entry.line or built[kind], entry.place.z, entry.height))
            tool.kind, tool.index, tool.usable, aimed = kind, index, true, entry.actor
            return offer(kind == "obstacle" and "Edit obstacle " .. index or "Edit " .. kind)
        end
        move_tool(point_place(feet))
        if kind == "place" then
            tool.kind, tool.index, tool.usable, aimed = kind, nil, #course.obstacles < MAX_OBSTACLES, nil
            return offer(tool.usable and "Place obstacle" or nil)
        end
        tool.kind, tool.index, tool.usable, aimed = nil, nil, false, nil
        offer(nil)
    end

    local function height_text(height)
        for index, value in ipairs(HEIGHTS) do
            if value == height then return string.format("%.2f m, %s", value, HEIGHT_NAMES[index]) end
        end
        return string.format("%.2f m", height)
    end

    local function metres(value)
        return string.format("%g m", value)
    end

    local function index_of(obstacle)
        for index, value in ipairs(course and course.obstacles or {}) do
            if value == obstacle then return index end
        end
        return nil
    end

    -- Takes up an obstacle or a line of the course. Returns what to say if that
    -- can't be done.
    local function carry(kind, item)
        local entry = built and built.lines[kind]
        if kind == "obstacle" then
            local index = index_of(item)
            entry = built and index and built.obstacles[index]
        end
        if not entry then return "That isn't part of the course anymore." end
        if run then give_up("The course is being changed: the round is over.") end
        carried = {
            kind = kind, item = item, actor = entry.actor, label = entry.label, arrow = entry.arrow,
            from = { x = item.x, y = item.y, rotation = item.rotation },
        }
        -- Not in the way of who carries it.
        try("carrying without walking into it", function() entry.actor:SetActorEnableCollision(false) end)
        return nil
    end

    -- A new obstacle, carried from the start: it is part of the course once it
    -- is set down.
    local function carry_new(height, width)
        local feet = view()
        if not built or not course or not feet then return "There is no course in the arena to add to." end
        if #course.obstacles >= MAX_OBSTACLES then return string.format("A course has up to %d obstacles.", MAX_OBSTACLES) end
        local item = { type = "vertical", width = width, height = height, both = false }
        item.x, item.y, item.rotation = carry_place(feet)
        local place = to_world(anchor, item.x, item.y, item.rotation)
        place.z = feet.z
        local actor = spawn_obstacle(built.world, item, place)
        if not valid(actor) then return "The obstacle of the game couldn't be put into the world, see UE4SS.log." end
        -- Gone with the course, set down or not: the obstacle and its arrow.
        local function keep(part) built.actors[#built.actors + 1] = part end
        keep(actor)
        try("carrying without walking into it", function() actor:SetActorEnableCollision(false) end)
        if run then give_up("The course is being changed: the round is over.") end
        carried = { kind = "obstacle", item = item, actor = actor, arrow = spawn_arrow(built.world, place, false, keep, not built.arrows_shown), fresh = true }
        built.arrows[#built.arrows + 1] = carried.arrow
        return nil
    end

    -- What is carried stands where it is now.
    local function set_down()
        local held = carried
        carried = nil
        if held.fresh then course.obstacles[#course.obstacles + 1] = held.item end
        return course_changed()
    end

    -- A new obstacle: the game's five heights are offered, then the lengths of
    -- its rails, then it is carried to its place.
    local function new_obstacle()
        choose("New obstacle: height", HEIGHTS, nil, height_text, function(height)
            choose("New obstacle: width", WIDTHS, nil, metres, function(width) return carry_new(height, width) end)
        end)
    end

    -- What `apply` changes is a change of the course.
    local function change(apply)
        return function(...)
            apply(...)
            return course_changed()
        end
    end

    local function obstacle_menu(index)
        local obstacle = course.obstacles[index]
        if not obstacle then return end
        local count = #course.obstacles
        local name = "Obstacle " .. index
        local entries = {
            { "Move", function() return carry("obstacle", obstacle) end },
            { "Height: " .. height_text(obstacle.height), function()
                choose(name .. ": height", HEIGHTS, obstacle.height, height_text, change(function(height) obstacle.height = height end))
            end },
            { "Width: " .. metres(obstacle.width), function()
                choose(name .. ": width", WIDTHS, obstacle.width, metres, change(function(width) obstacle.width = width end))
            end },
        }
        if count > 1 then
            -- Its place in the order: the obstacles after that place move one on.
            local numbers = {}
            for number = 1, count do numbers[number] = number end
            entries[#entries + 1] = { string.format("Number: %d of %d", index, count), function()
                choose(name .. ": jump it as number", numbers, index, tostring, change(function(number)
                    local at = index_of(obstacle)
                    if at then table.insert(course.obstacles, number, table.remove(course.obstacles, at)) end
                end))
            end }
        end
        entries[#entries + 1] = { obstacle.both and "Jump from one side only" or "Jump from both sides",
            change(function() obstacle.both = not obstacle.both end) }
        entries[#entries + 1] = { "Turn around", change(function() obstacle.rotation = turned(obstacle.rotation + 180) end) }
        entries[#entries + 1] = { "Remove", change(function()
            local at = index_of(obstacle)
            if at then table.remove(course.obstacles, at) end
        end), colour = "warning" }
        show_list(name, entries)
    end

    local function line_menu(kind)
        local line = course[kind]
        local name = kind == "start" and "Start" or "Finish"
        show_list(name, {
            { "Move", function() return carry(kind, line) end },
            { "Width: " .. metres(line.width), function()
                choose(name .. ": width", LINE_WIDTHS, line.width, metres, change(function(width) line.width = width end))
            end },
            { "Turn around", change(function() line.rotation = turned(line.rotation + 180) end) },
        })
    end

    -- The point was used.
    local function use_tool()
        if carried then
            local problem = set_down()
            if problem then open(show_message, TITLE, problem) end
        elseif tool.kind == "place" then
            open(new_obstacle)
        elseif tool.kind == "obstacle" then
            open(obstacle_menu, tool.index)
        elseif tool.kind then
            open(line_menu, tool.kind)
        end
    end

    editor_tick = function()
        if tool and not valid(tool.actor) then tool = nil end -- gone with the map
        -- A course is changed on foot, in the arena, while no menu is open.
        local subject, riding
        local can = built ~= nil and course ~= nil and not course.temporary and menu == nil
        if can then
            subject, riding = get_subject()
            can = subject ~= nil and not riding
        end
        if can then
            local location = subject:K2_GetActorLocation()
            can = not left_arena(location.X, location.Y)
                and math.abs(location.X - anchor.x) < EDIT_RANGE and math.abs(location.Y - anchor.y) < EDIT_RANGE
        end
        if not can then
            if tool then rest() end
            if not menu then aimed = nil end -- what a menu is about keeps the arrow
            -- What is carried goes back; a new obstacle is gone.
            if put_back() and built and course and not course.temporary then
                local ok, problem = build_course(anchor)
                if not ok then log("The course can't be built: " .. tostring(problem)) end
            end
            return
        end
        if not tool then
            if os.clock() - tool_tried < 5 then return end
            tool_tried = os.clock()
            if not spawn_tool(subject) then return end
        end
        tool.active = true
        -- A menu waits until the game is through with the last box; setting
        -- down what is carried doesn't.
        if tool.used and (carried or not menu_leaving()) then
            tool.used = false
            use_tool()
            if menu then rest() end -- a menu is open now
        end
        if not every_frame then follow() end
    end

    -- Where UE4SS can call the mod on every frame, the point follows then.
    if type(LoopInGameThreadAfterFrames) == "function" and EngineTickAvailable ~= false then
        every_frame = pcall(LoopInGameThreadAfterFrames, 1, function()
            local ok, problem = pcall(follow)
            if not ok then log_once("The point to change the course can't follow the player: " .. tostring(problem)) end
        end)
    end
end

---------------------------------------------------------------------------
-- The world
--
-- Changing servers ends the world the player is in and loads it again, and
-- so does going to the main menu and back. What the mod has put into the
-- world and found in it ends with it: the points, the course, the display of
-- a round, the message box, the controller.
--
-- What the mod still holds of those can't be asked whether it is gone: UE4SS
-- knows an object of the game by its place in memory, and says that it is
-- valid when an object that it has seen is at that place, which in a new
-- world may be another one. So the mod doesn't ask. Whenever UE4SS calls it,
-- it asks for the controller of the player, which is another one in every
-- world, and the game gives every controller a name that it gives to nothing
-- else. With another controller, all of the above is forgotten without being
-- touched, and is looked for and built again as after the start of the game.
---------------------------------------------------------------------------

do
    local known = nil -- the name of the controller of the world that the mod knows

    -- The controller of the player now. The game itself says it: its game
    -- instance is there for as long as the game runs and knows its players,
    -- and a player their controller, which is none while a world loads.
    local function find_controller()
        local found = try("asking the game for the controller of the player", function()
            local instance = UEHelpers.GetGameInstance()
            local players = valid(instance) and instance.LocalPlayers
            local player = players and players:GetArrayNum() > 0 and players[1]
            return valid(player) and player.PlayerController or nil
        end)
        -- Not said: looked for among all that is in the game.
        if not valid(found) then found = FindFirstOf("ThunderPlayerController") end
        return valid(found) and found or nil
    end

    check_world = function()
        controller_cache = find_controller()
        local name = controller_cache and controller_cache:GetFName():ToString() or nil
        if name == known then return end
        known = name
        if built or point or tool then
            log("The world is another one. What the mod had in it is gone with it and comes back when you are at the arena.")
        end
        put_back()
        display, leave_pressed, display_taken, time_library = nil, false, false, nil
        built, run, last, aimed = nil, nil, nil, nil
        -- A new world counts its time from zero.
        airborne_at, jump_outcome, feedback, own_jumping, hook_tried_at = -100, 0, {}, nil, -100
        point, tool, menu_wanted, rebuild_tried = nil, nil, false, -100
        menu_gone()
    end
end

local function test_obstacle()
    local subject = get_subject()
    if not subject then return false, "there is no character yet" end
    local feet = feet_of(subject)
    put_back()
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
    line("game: build " .. tostring(game_build))
    line(string.format("board: %s, list of courses: %s, display of the round: %s", point and string.format("point at %.0f m from the arena", point.distance / 100) or "no point",
        menu and "open" or "closed", display and "open" or "closed"))
    line(string.format("editor: %s, carried: %s", not tool and "no point" or not tool.active and "resting"
        or string.format("%s at %.0f %.0f %.0f", tool.text or "offers nothing", tool.at.x, tool.at.y, tool.at.z),
        carried and (carried.fresh and "a new obstacle" or carried.kind) or "nothing"))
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
    "esj anchor       without measuring: the middle of the arena is where you stand, its far end where you look",
    "esj menu         the menu of the race board: choose, make, rename or delete a course",
    "esj reset        give up the round",
    "esj test         one obstacle in front of you, without a course",
    "esj debug        what the mod sees, also written to UE4SS.log",
}

RegisterConsoleCommandHandler("esj", function(_, parameters, output)
    local command = parameters[1]
    local ok, problem = true, nil
    check_world()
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
                output:Log(size .. ". Its far end, to which the y axis of a course points, is the one you look at now.")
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
