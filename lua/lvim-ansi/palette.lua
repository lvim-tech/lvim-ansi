-- lvim-ansi.palette: an ANSI colour token turned into something Neovim can paint.
--
-- Three tokens, exactly as the .spans format spells them (and as the SGR parser produces
-- them): "-" is the terminal's own default, "iN" is a palette index 0–255, "#rrggbb" is a
-- truecolour. Only the indices need resolving; a truecolour is already an answer.
--
-- Indices 0–15 are NOT a fixed table. They are whatever the terminal was themed with, and in
-- this stack that is the colorscheme: `vim.g.terminal_color_0..15`. Hard-coding them would
-- paint a dump in xterm's 1990s primaries next to an editor in the user's own theme — the two
-- halves of the same screen disagreeing about what "red" is. xterm's defaults are only the
-- fallback, for a theme that names none. Because the theme owns them, every resolved colour is
-- cached and the cache is dropped on ColorScheme (see highlights.refresh).
--
-- 16–255 are arithmetic and theme-independent: the 6x6x6 cube, then the 24-step grey ramp.
--
---@module "lvim-ansi.palette"

local M = {}

--- xterm's own 0–15. The fallback, used only when the colorscheme names no terminal colours.
---@type string[]  1-indexed; entry i+1 is ANSI index i
local XTERM = {
    "#000000", -- 0  black
    "#cd0000", -- 1  red
    "#00cd00", -- 2  green
    "#cdcd00", -- 3  yellow
    "#0000ee", -- 4  blue
    "#cd00cd", -- 5  magenta
    "#00cdcd", -- 6  cyan
    "#e5e5e5", -- 7  white
    "#7f7f7f", -- 8  bright black
    "#ff0000", -- 9  bright red
    "#00ff00", -- 10 bright green
    "#ffff00", -- 11 bright yellow
    "#5c5cff", -- 12 bright blue
    "#ff00ff", -- 13 bright magenta
    "#00ffff", -- 14 bright cyan
    "#ffffff", -- 15 bright white
}

--- The six levels of the 6x6x6 cube. Not evenly spaced — the first step is the big one.
---@type integer[]
local CUBE = { 0, 95, 135, 175, 215, 255 }

---@type table<string, string> token -> hex, dropped on theme change
local cache = {}

---@type { fg: string|nil, bg: string|nil }|nil  Normal, read once per theme
local normal = nil

--- Forget every theme-dependent answer. Called from highlights.refresh on ColorScheme.
---@return nil
function M.flush()
    cache = {}
    normal = nil
end

--- The editor's own foreground / background, read from the Normal group rather than guessed.
--- Either may be nil (a transparent theme names no background) — a caller must cope, because
--- inventing one here is exactly the wrong answer for a dump drawn against another surface.
---@return { fg: string|nil, bg: string|nil }
function M.normal()
    if not normal then
        local hl = vim.api.nvim_get_hl(0, { name = "Normal", link = false }) or {}
        normal = {
            fg = type(hl.fg) == "number" and ("#%06x"):format(hl.fg) or nil,
            bg = type(hl.bg) == "number" and ("#%06x"):format(hl.bg) or nil,
        }
    end
    return normal
end

--- One palette index as a hex colour.
---@param i integer  0–255 (clamped)
---@return string  "#rrggbb"
function M.index(i)
    i = math.max(0, math.min(255, math.floor(i)))
    if i < 16 then
        -- the theme's terminal colours first; xterm's only when it names none
        local themed = vim.g["terminal_color_" .. i]
        if type(themed) == "string" and themed:match("^#%x%x%x%x%x%x$") then
            return themed:lower()
        end
        return XTERM[i + 1]
    end
    if i < 232 then
        local n = i - 16
        local r = CUBE[math.floor(n / 36) + 1]
        local g = CUBE[math.floor(n % 36 / 6) + 1]
        local b = CUBE[n % 6 + 1]
        return ("#%02x%02x%02x"):format(r, g, b)
    end
    local v = 8 + (i - 232) * 10
    return ("#%02x%02x%02x"):format(v, v, v)
end

--- The nearest 256-palette index to a truecolour — the cube, or the grey ramp when the three
--- channels are close enough that a grey is the better answer than a washed-out cube cell.
---
--- Only used when the exact tier of highlight groups is full (see config.max_groups). It is
--- what turns an unbounded set of truecolours back into a bounded one, and it degrades a
--- gradient into a gradient rather than into nothing.
---@param token string  "-" | "iN" | "#rrggbb"
---@return string  "-" | "iN"
function M.quantise(token)
    if token == "-" or token:match("^i%d+$") then
        return token
    end
    local hex = token:match("^#(%x%x%x%x%x%x)$")
    if not hex then
        return "-"
    end
    local r = tonumber(hex:sub(1, 2), 16)
    local g = tonumber(hex:sub(3, 4), 16)
    local b = tonumber(hex:sub(5, 6), 16)

    --- nearest cube level, and how far off it is
    ---@param v integer
    ---@return integer level, integer err
    local function level(v)
        local best, dist = 1, math.huge
        for i = 1, 6 do
            local d = math.abs(CUBE[i] - v)
            if d < dist then
                best, dist = i, d
            end
        end
        return best - 1, dist
    end

    local lr, er = level(r)
    local lg, eg = level(g)
    local lb, eb = level(b)
    local cube_err = er * er + eg * eg + eb * eb

    -- the grey ramp: 24 steps of 10 from 8, plus the cube's own black and white
    local avg = (r + g + b) / 3
    local step = math.max(0, math.min(23, math.floor((avg - 8) / 10 + 0.5)))
    local grey = 8 + step * 10
    local grey_err = (r - grey) ^ 2 + (g - grey) ^ 2 + (b - grey) ^ 2

    if grey_err < cube_err then
        return "i" .. (232 + step)
    end
    return "i" .. (16 + 36 * lr + 6 * lg + lb)
end

--- Resolve one colour token. nil means "the default" — a real answer, not a failure: the
--- highlight group simply leaves that side alone and the editor's own colour shows through.
---@param token string  "-" | "iN" | "#rrggbb"
---@return string|nil  "#rrggbb"
function M.resolve(token)
    if token == "-" then
        return nil
    end
    local hit = cache[token]
    if hit then
        return hit
    end
    local hex
    local idx = token:match("^i(%d+)$")
    if idx then
        hex = M.index(tonumber(idx) or 0)
    elseif token:match("^#%x%x%x%x%x%x$") then
        hex = token:lower()
    end
    if not hex then
        return nil
    end
    cache[token] = hex
    return hex
end

return M
