-- A small JSON reader, enough for course files.
-- decode() raises an error with the position of what it can't read.

local json = {}

local ESCAPES = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

-- Courses are a few kilobytes; anything far beyond that is not a course.
local MAX_LENGTH = 1024 * 1024
local MAX_DEPTH = 16

function json.decode(text)
    if type(text) ~= "string" then error("JSON: not a text") end
    if #text > MAX_LENGTH then error("JSON: the file is too large") end
    local position = 1

    local function fail(what)
        error(string.format("JSON: %s at character %d", what, position), 0)
    end

    local function skip()
        position = text:find("[^ \t\r\n]", position) or #text + 1
    end

    local value

    local function string_value()
        position = position + 1 -- the opening quote
        local parts = {}
        while true do
            local stop = text:find('["\\]', position)
            if not stop then fail("a text without end") end
            parts[#parts + 1] = text:sub(position, stop - 1)
            if text:sub(stop, stop) == '"' then
                position = stop + 1
                return table.concat(parts)
            end
            local escape = text:sub(stop + 1, stop + 1)
            if escape == "u" then
                local code = tonumber(text:sub(stop + 2, stop + 5), 16)
                if not code then fail("a wrong \\u escape") end
                parts[#parts + 1] = utf8.char(code)
                position = stop + 6
            elseif ESCAPES[escape] then
                parts[#parts + 1] = ESCAPES[escape]
                position = stop + 2
            else
                fail("a wrong escape")
            end
        end
    end

    local function array_value(depth)
        position = position + 1
        local result = {}
        skip()
        if text:sub(position, position) == "]" then
            position = position + 1
            return result
        end
        while true do
            result[#result + 1] = value(depth)
            skip()
            local next_character = text:sub(position, position)
            position = position + 1
            if next_character == "]" then return result end
            if next_character ~= "," then fail("a list without end") end
        end
    end

    local function object_value(depth)
        position = position + 1
        local result = {}
        skip()
        if text:sub(position, position) == "}" then
            position = position + 1
            return result
        end
        while true do
            skip()
            if text:sub(position, position) ~= '"' then fail("a name was expected") end
            local key = string_value()
            skip()
            if text:sub(position, position) ~= ":" then fail("a colon was expected") end
            position = position + 1
            result[key] = value(depth)
            skip()
            local next_character = text:sub(position, position)
            position = position + 1
            if next_character == "}" then return result end
            if next_character ~= "," then fail("an object without end") end
        end
    end

    value = function(depth)
        depth = (depth or 0) + 1
        if depth > MAX_DEPTH then fail("too many levels") end
        skip()
        local character = text:sub(position, position)
        if character == "{" then return object_value(depth) end
        if character == "[" then return array_value(depth) end
        if character == '"' then return string_value() end
        if text:sub(position, position + 3) == "true" then
            position = position + 4
            return true
        end
        if text:sub(position, position + 4) == "false" then
            position = position + 5
            return false
        end
        if text:sub(position, position + 3) == "null" then
            position = position + 4
            return nil
        end
        local number = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", position)
        if not number or not tonumber(number) then fail("a value was expected") end
        position = position + #number
        return tonumber(number)
    end

    local result = value()
    skip()
    if position <= #text then fail("text after the end") end
    return result
end

return json
