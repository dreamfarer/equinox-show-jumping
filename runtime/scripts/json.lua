-- A small JSON reader and writer, enough for course files.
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

local function quoted(text)
    -- By their bytes, not by %c: what that is depends on the language of
    -- Windows and could take a letter of several bytes apart.
    return '"' .. text:gsub('[\0-\31"\\]', function(character)
        if character == '"' then return '\\"' end
        if character == "\\" then return "\\\\" end
        if character == "\n" then return "\\n" end
        if character == "\r" then return "\\r" end
        if character == "\t" then return "\\t" end
        return string.format("\\u%04x", character:byte())
    end) .. '"'
end

-- Writes a value as JSON that is easy to read and to compare: the outermost
-- object has a line for every value, its lists a line for every element. A
-- table without names is a list, also an empty one. The names in `order` come
-- first and in that order, the others after them by the alphabet, so that a
-- file doesn't change from one writing to the next.
function json.encode(value, order)
    local rank = {}
    for index, key in ipairs(order or {}) do rank[key] = index end

    local function write(item, depth)
        local kind = type(item)
        if kind == "string" then return quoted(item) end
        if kind == "boolean" then return tostring(item) end
        if kind == "number" then
            if item ~= item or item == math.huge or item == -math.huge then error("JSON: not a number that can be written") end
            if item == math.floor(item) and math.abs(item) < 2 ^ 53 then return string.format("%d", item) end
            return (string.format("%.6f", item):gsub("0+$", ""))
        end
        if kind ~= "table" then error("JSON: a " .. kind .. " can't be written") end
        if depth > MAX_DEPTH then error("JSON: too many levels") end

        local keys = {}
        for key in pairs(item) do
            if type(key) == "string" then keys[#keys + 1] = key end
        end
        local parts = {}
        if #keys == 0 then
            for index = 1, #item do parts[index] = write(item[index], depth + 1) end
            if #parts == 0 then return "[]" end
            if depth == 2 then return "[\n    " .. table.concat(parts, ",\n    ") .. "\n  ]" end
            return "[" .. table.concat(parts, ", ") .. "]"
        end
        table.sort(keys, function(a, b)
            local first, second = rank[a] or math.huge, rank[b] or math.huge
            if first ~= second then return first < second end
            return a < b
        end)
        for index, key in ipairs(keys) do parts[index] = quoted(key) .. ": " .. write(item[key], depth + 1) end
        if depth == 1 then return "{\n  " .. table.concat(parts, ",\n  ") .. "\n}" end
        return "{ " .. table.concat(parts, ", ") .. " }"
    end

    return write(value, 1) .. "\n"
end

return json
