-- lvim-ansi.spans: the range model, and the reader for the .spans sidecar.
--
-- A range is (row, byte_start, byte_end, group). They are held as four PARALLEL ARRAYS rather
-- than a list of tables: a 100k-line scrollback runs to millions of ranges, and a table per
-- range costs more in header overhead than the three numbers and the string it holds. `first`
-- and `last` index the (sorted, non-overlapping) ranges by row, which is what the lazy painter
-- needs — it is handed a row and must find that row's ranges without scanning.
--
-- The sidecar format, one range per line, TAB-separated (lvim-zcopy writes it):
--
--     line<TAB>byte_start<TAB>byte_end<TAB>fg<TAB>bg<TAB>flags
--
-- `line` 0-based, `byte_end` exclusive, offsets in BYTES, `fg`/`bg` one of "-" / "iN" /
-- "#rrggbb", `flags` a subset of "biur" or "-". Fully-default ranges are not written at all.
--
-- Nothing here parses ANSI. The escapes are the other module's problem (lvim-ansi.ansi), and
-- both of them end up here, in the same four arrays.
--
---@module "lvim-ansi.spans"

local highlights = require("lvim-ansi.highlights")

local M = {}

---@class LvimAnsiSpans
---@field count integer                   Number of ranges
---@field row   integer[]                 0-based buffer row per range
---@field s     integer[]                 0-based byte start per range
---@field e     integer[]                 exclusive byte end per range
---@field group string[]                  highlight group per range
---@field first table<integer, integer>   row -> index of its first range
---@field last  table<integer, integer>   row -> index of its last range

--- An empty range set.
---@return LvimAnsiSpans
function M.new()
    return { count = 0, row = {}, s = {}, e = {}, group = {}, first = {}, last = {} }
end

--- Append one range. Rows must arrive non-decreasing and ranges must not overlap — both
--- producers guarantee it, and `first`/`last` describe a contiguous slice per row on that
--- assumption.
---@param sp    LvimAnsiSpans
---@param row   integer
---@param s     integer
---@param e     integer
---@param group string
---@return nil
function M.push(sp, row, s, e, group)
    local n = sp.count + 1
    sp.count = n
    sp.row[n] = row
    sp.s[n] = s
    sp.e[n] = e
    sp.group[n] = group
    if not sp.first[row] then
        sp.first[row] = n
    end
    sp.last[row] = n
end

---@type table<string, string>  raw colour field -> the token we trust
local colour_token = {}

--- Sanitise one colour field. Anything unrecognised becomes the default, which is the only
--- safe reading of a field we cannot parse: it leaves the editor's own colour showing instead
--- of painting a made-up one, and it keeps the group names free of junk.
---@param field string
---@return string
local function colour(field)
    local known = colour_token[field]
    if known then
        return known
    end
    local token = "-"
    if field:match("^i%d+$") or field:match("^#%x%x%x%x%x%x$") then
        token = field
    end
    colour_token[field] = token
    return token
end

---@type table<string, string>  raw flags field -> canonical "biur" subset
local flag_token = {}

--- Sanitise the flags into canonical "biur" order, so the same appearance always produces the
--- same group name however the field happened to be spelled.
---@param field string
---@return string
local function flags(field)
    local known = flag_token[field]
    if known then
        return known
    end
    local out = ""
    if field:find("b", 1, true) then
        out = out .. "b"
    end
    if field:find("i", 1, true) then
        out = out .. "i"
    end
    if field:find("u", 1, true) then
        out = out .. "u"
    end
    if field:find("r", 1, true) then
        out = out .. "r"
    end
    if out == "" then
        out = "-"
    end
    flag_token[field] = out
    return out
end

--- Read a .spans sidecar.
---
--- One gmatch pass over the whole file rather than a match per line: the file can hold
--- millions of ranges and the per-range work has to stay at "three tonumbers and four hash
--- lookups". A row that does not match the shape is skipped rather than fatal — a truncated
--- sidecar should cost the colours of its tail, not the whole file.
---@param path string
---@return LvimAnsiSpans|nil spans, string|nil err
function M.read(path)
    local fd, oerr = io.open(path, "rb")
    if not fd then
        return nil, oerr or ("cannot open " .. path)
    end
    local data = fd:read("*a")
    fd:close()
    if not data then
        return nil, "cannot read " .. path
    end
    if data ~= "" and data:sub(-1) ~= "\n" then
        data = data .. "\n"
    end

    local sp = M.new()
    local push, group = M.push, highlights.group
    for r, a, b, fg, bg, fl in data:gmatch("(%d+)\t(%d+)\t(%d+)\t([^\t\n]+)\t([^\t\n]+)\t([^\t\n]+)\n") do
        -- the pattern only matches digits, so these cannot fail; `or 0` is for the reader
        -- (and the type checker), not for the data
        local start, stop = tonumber(a) or 0, tonumber(b) or 0
        if start < stop then
            push(sp, tonumber(r) or 0, start, stop, group(colour(fg), colour(bg), flags(fl)))
        end
    end
    return sp, nil
end

return M
