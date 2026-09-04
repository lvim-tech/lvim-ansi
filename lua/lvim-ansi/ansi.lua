-- lvim-ansi.ansi: the SGR state machine — raw escapes in, plain text plus ranges out.
--
-- This is the SECOND front-end onto the same core. The first one reads ranges somebody else
-- already computed (a .spans sidecar from lvim-zcopy, whose Rust parser did this work once,
-- on the way in); this one does the parsing itself, for a buffer that arrives with the
-- escapes still in it. Both end in lvim-ansi.spans and are painted by the same renderer.
--
-- It is a FAITHFUL port of lvim-zcopy's `apply_sgr` / `extended_colour` / `load`, deliberately
-- so: two implementations of the same format that drift apart mean the same dump looks
-- different depending on which door it came through. The coverage is the same — 16 / 256 /
-- truecolour for both planes, bold / italic / underline / reverse, and both SGR spellings,
-- `38;2;R;G;B` and the subparameter form `38:2::R:G:B`.
--
-- Two things carry that fidelity:
--
--   * An empty field is NOT a zero. `\x1b[;1m` has one, and so does the colon form's
--     colour-space slot in `38:2::R:G:B`. Read as 0, that empty slot is taken for the red
--     component and every value shifts by one — a wrong colour rather than a missing one. So a
--     field is nil-or-a-number, and the extended-colour reader skips nils instead of counting
--     them.
--   * A truncated colour leaves the style ALONE. Guessing there paints the wrong colour for
--     the rest of the line.
--
-- BYTES. Offsets are byte offsets into the CLEANED line — the escapes are gone by the time
-- they are counted, which is the only ordering that can be right, since removing them moves
-- everything after them. Escape scanning is byte-wise and stays UTF-8 safe: every byte of a
-- multi-byte character is >= 0x80 and can never be mistaken for ESC or a CSI final.
--
---@module "lvim-ansi.ansi"

local highlights = require("lvim-ansi.highlights")
local spans = require("lvim-ansi.spans")

local M = {}

---@class LvimAnsiCell
---@field fg        string|nil  colour token ("iN" / "#rrggbb"), nil = the terminal default
---@field bg        string|nil  colour token, nil = the terminal default
---@field bold      boolean
---@field italic    boolean
---@field underline boolean
---@field reverse   boolean

---@class LvimAnsiRun
---@field s    integer        byte start in the cleaned line, 0-based
---@field e    integer        byte end, exclusive
---@field cell LvimAnsiCell   the appearance of that stretch

---@class LvimAnsiScanState
---@field cell   LvimAnsiCell  the running style — it carries ACROSS lines, as in a terminal
---@field mode   string|nil    nil | "esc" | "csi" | "osc" | "osc_esc": a sequence still open
---@field params string        CSI parameters read so far

--- A fresh default cell — "whatever the terminal's own default is", which is neither black nor
--- white: the pane this came from was drawn against the user's background.
---@return LvimAnsiCell
function M.cell()
    return { fg = nil, bg = nil, bold = false, italic = false, underline = false, reverse = false }
end

--- A parser state, ready for the first line.
---@return LvimAnsiScanState
function M.state()
    return { cell = M.cell(), mode = nil, params = "" }
end

--- A copy of a cell (a run keeps the appearance it had, the state keeps moving).
---@param c LvimAnsiCell
---@return LvimAnsiCell
function M.copy(c)
    return {
        fg = c.fg,
        bg = c.bg,
        bold = c.bold,
        italic = c.italic,
        underline = c.underline,
        reverse = c.reverse,
    }
end

--- Do two cells look the same? (Neighbouring runs that do are merged into one range.)
---@param a LvimAnsiCell
---@param b LvimAnsiCell
---@return boolean
function M.same(a, b)
    return a.fg == b.fg
        and a.bg == b.bg
        and a.bold == b.bold
        and a.italic == b.italic
        and a.underline == b.underline
        and a.reverse == b.reverse
end

--- Is this the terminal's plain default? Such a range says nothing and is never recorded.
---@param c LvimAnsiCell
---@return boolean
function M.is_default(c)
    return c.fg == nil
        and c.bg == nil
        and not c.bold
        and not c.italic
        and not c.underline
        and not c.reverse
end

--- A cell as the three .spans fields: fg token, bg token, flags ("biur" subset or "-").
---@param c LvimAnsiCell
---@return string fg, string bg, string flags
function M.encode(c)
    local flags = ""
    if c.bold then
        flags = flags .. "b"
    end
    if c.italic then
        flags = flags .. "i"
    end
    if c.underline then
        flags = flags .. "u"
    end
    if c.reverse then
        flags = flags .. "r"
    end
    return c.fg or "-", c.bg or "-", flags ~= "" and flags or "-"
end

--- Reset a cell in place (SGR 0).
---@param c LvimAnsiCell
---@return nil
local function reset(c)
    c.fg, c.bg = nil, nil
    c.bold, c.italic, c.underline, c.reverse = false, false, false, false
end

--- The colour token of a basic SGR code: 30–37 are the first eight, 90–97 the bright ones.
---@param code integer
---@return string|nil
local function sgr_colour(code)
    if code >= 30 and code <= 37 then
        return "i" .. (code - 30)
    end
    if code >= 90 and code <= 97 then
        return "i" .. (code - 90 + 8)
    end
    return nil
end

---@param v integer
---@return integer
local function clamp(v)
    return math.max(0, math.min(255, math.floor(v)))
end

--- Split an SGR parameter string into fields. Both separators, and an EMPTY field stays empty
--- (nil) rather than becoming a zero — see the module header. Holes make `#` useless, so the
--- count travels in `.n`.
---@param params string
---@return table  1..n, entries integer|nil, plus `.n`
local function fields(params)
    local out = { n = 0 }
    local from = 1
    while true do
        local sep = params:find("[;:]", from)
        local field = sep and params:sub(from, sep - 1) or params:sub(from)
        out.n = out.n + 1
        if field ~= "" then
            out[out.n] = tonumber(field)
        end
        if not sep then
            return out
        end
        from = sep + 1
    end
end

--- The colour after a `38`/`48`, and how many fields it took.
---
--- Two forms: `5;n` for a palette index, `2;r;g;b` for a truecolour. Empty fields are skipped
--- rather than counted, which is what makes the colon form (`38:2::R:G:B`, with its empty
--- colour-space slot) read the same as the semicolon one.
---
--- nil for anything else — a truncated sequence at the end of the parameters, or a form we do
--- not know. The style then keeps the colour it had, which is the only safe answer.
---@param codes table    the field list
---@param from  integer  first index after the 38/48
---@return string|nil colour_token, integer|nil used
function M.extended_colour(codes, from)
    local want, vals, got = 0, {}, 0
    for i = from, codes.n do
        local v = codes[i]
        if v ~= nil then
            if want == 0 then
                if v == 5 then
                    want = 1
                elseif v == 2 then
                    want = 3
                else
                    return nil, nil
                end
            else
                got = got + 1
                vals[got] = v
                if got == want then
                    if want == 1 then
                        return "i" .. clamp(vals[1]), i - from + 1
                    end
                    return ("#%02x%02x%02x"):format(clamp(vals[1]), clamp(vals[2]), clamp(vals[3])), i - from + 1
                end
            end
        end
    end
    return nil, nil
end

--- Run one SGR parameter string over a cell, in place.
---@param params string        digits, ';' and ':' only (the scanner filters)
---@param cell   LvimAnsiCell
---@return nil
function M.apply_sgr(params, cell)
    local codes
    if params == "" then
        codes = { n = 1, 0 } -- an empty parameter list means 0
    else
        codes = fields(params)
    end

    local k = 1
    while k <= codes.n do
        local code = codes[k]
        if code ~= nil then
            if code == 0 then
                reset(cell)
            elseif code == 1 then
                cell.bold = true
            elseif code == 3 then
                cell.italic = true
            elseif code == 4 then
                -- a styled underline (`4:3` is curly) is still an underline
                cell.underline = true
            elseif code == 7 then
                cell.reverse = true
            elseif code == 22 then
                cell.bold = false
            elseif code == 23 then
                cell.italic = false
            elseif code == 24 then
                cell.underline = false
            elseif code == 27 then
                cell.reverse = false
            elseif (code >= 30 and code <= 37) or (code >= 90 and code <= 97) then
                cell.fg = sgr_colour(code)
            elseif code == 39 then
                cell.fg = nil
            -- The backgrounds. Their absence is what makes an editor's scrollback look
            -- colourless: an editor paints its theme mostly with the background — the whole
            -- surface, the visual selection, the statusline, the cursor line.
            elseif (code >= 40 and code <= 47) or (code >= 100 and code <= 107) then
                cell.bg = sgr_colour(code - 10)
            elseif code == 49 then
                cell.bg = nil
            elseif code == 38 or code == 48 then
                local colour, used = M.extended_colour(codes, k + 1)
                if colour and used then
                    if code == 38 then
                        cell.fg = colour
                    else
                        cell.bg = colour
                    end
                    k = k + used
                end
            end
        end
        k = k + 1
    end
end

--- Read one raw line: the escapes come out of the text, and what is left is described as runs
--- of identical appearance with BYTE offsets into the cleaned line.
---
--- `state` carries across lines, the way a terminal's does — a colour opened on one line and
--- closed three lines down colours all three. A sequence left open at the end of a line stays
--- open into the next one (the line break itself is always kept: a dump's shape is part of
--- what it says).
---@param raw   string
---@param state LvimAnsiScanState
---@return string clean, LvimAnsiRun[] runs
function M.scan(raw, state)
    local n = #raw
    local pieces, np = {}, 0
    local runs, nr = {}, 0
    local len = 0
    local text_from = nil

    --- Take raw[from..to] into the cleaned line, as a run of the CURRENT style. Always called
    --- before the style moves, so the snapshot is the style that stretch was written under.
    local function emit(from, to)
        if to < from then
            return
        end
        local piece = raw:sub(from, to)
        np = np + 1
        pieces[np] = piece
        local s = len
        len = len + #piece
        local prev = nr > 0 and runs[nr] or nil
        if prev and prev.e == s and M.same(prev.cell, state.cell) then
            prev.e = len
        else
            nr = nr + 1
            runs[nr] = { s = s, e = len, cell = M.copy(state.cell) }
        end
    end

    local i = 1
    while i <= n do
        local b = raw:byte(i)
        local mode = state.mode
        if mode == nil then
            if b == 0x1b then
                if text_from then
                    emit(text_from, i - 1)
                    text_from = nil
                end
                state.mode = "esc"
            elseif b == 0x0d then
                -- carriage returns are terminal plumbing, not text
                if text_from then
                    emit(text_from, i - 1)
                    text_from = nil
                end
            elseif not text_from then
                text_from = i
            end
        elseif mode == "esc" then
            if b == 0x5b then -- '['
                state.mode = "csi"
                state.params = ""
            elseif b == 0x5d then -- ']'
                state.mode = "osc"
            else
                state.mode = nil -- a two-character escape; this was its second half
            end
        elseif mode == "csi" then
            if b >= 0x40 and b <= 0x7e then -- a final byte ends the sequence
                if b == 0x6d then -- 'm' — the only one that changes how text looks
                    -- Keep ':' as well as ';': SGR has a subparameter form and real programs
                    -- use it. Dropping the colons would turn `38:2::R:G:B` into one
                    -- unparseable number — a silent loss of exactly the colours this is for.
                    -- Private markers ('?', '>') go, along with everything else.
                    M.apply_sgr((state.params:gsub("[^%d;:]", "")), state.cell)
                end
                state.mode = nil
            else
                state.params = state.params .. string.char(b)
            end
        elseif mode == "osc" then
            -- an OSC runs to a BEL or to the string terminator, ESC '\'
            if b == 0x07 then
                state.mode = nil
            elseif b == 0x1b then
                state.mode = "osc_esc"
            end
        else -- "osc_esc"
            if b == 0x5c or b == 0x07 then -- '\' completes the ST; a BEL ends it either way
                state.mode = nil
            elseif b ~= 0x1b then
                state.mode = "osc" -- a lone ESC inside the string: not a terminator, keep going
            end
        end
        i = i + 1
    end
    if text_from then
        emit(text_from, n)
    end

    return table.concat(pieces), runs
end

--- Would this line leave the screen as it found it?
---
--- Every character is whitespace AND nothing on it paints on a space: a background, a reverse
--- (which turns the foreground into one), or an underline. A foreground and bold are invisible
--- on a space and do not count.
---@param clean string
---@param runs  LvimAnsiRun[]
---@return boolean
function M.paints_nothing(clean, runs)
    if clean:find("%S") then
        return false
    end
    for i = 1, #runs do
        local c = runs[i].cell
        if c.bg ~= nil or c.reverse or c.underline then
            return false
        end
    end
    return true
end

--- Parse a whole buffer's worth of raw lines: the plain text, and the ranges over it.
---@param lines string[]
---@param opts? { trim_trailing_blank?: boolean }
---@return string[] clean, LvimAnsiSpans ranges
function M.parse(lines, opts)
    local state = M.state()
    local clean, all = {}, {}
    for i = 1, #lines do
        clean[i], all[i] = M.scan(lines[i], state)
    end

    -- A dump ends in whatever was below the last output: empty lines, and lines padded out
    -- with spaces. Both are dead space — but deleting lines is not what "colorize" promises
    -- for a buffer somebody owns, so this is off unless asked for.
    if opts and opts.trim_trailing_blank then
        local last = #clean
        while last > 1 and M.paints_nothing(clean[last], all[last]) do
            clean[last], all[last] = nil, nil
            last = last - 1
        end
    end

    local sp = spans.new()
    local push, group = spans.push, highlights.group
    for i = 1, #clean do
        local runs = all[i]
        for j = 1, #runs do
            local run = runs[j]
            if not M.is_default(run.cell) then
                push(sp, i - 1, run.s, run.e, group(M.encode(run.cell)))
            end
        end
    end
    return clean, sp
end

return M
