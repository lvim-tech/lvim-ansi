-- lvim-ansi.highlights: one highlight group per distinct APPEARANCE, not per range.
--
-- A scrollback has tens of thousands of coloured ranges and perhaps forty different looks
-- among them. The group name is derived from the appearance itself
-- (`LvimAnsi_f_cb4f4f_b_2b2b2b_bu`), so the same look asked for a thousand times is looked up
-- a thousand times and defined once — the naive group-per-range approach makes nvim carry
-- tens of thousands of highlight definitions for a file it will show for ten seconds.
--
-- These groups are NOT palette-derived, so they do not go through lvim-utils.highlight.bind:
-- their colours come from the dump, not from the theme. Two things in them do depend on the
-- theme — the terminal colours behind indices 0–15, and Normal, which reverse borrows the
-- missing half of its swap from — and that is what the ColorScheme autocmd here is for: it
-- drops the palette cache and re-defines every group under its existing name, so the ranges
-- keep pointing at groups that now hold the new theme's colours.
--
---@module "lvim-ansi.highlights"

local config = require("lvim-ansi.config")
local palette = require("lvim-ansi.palette")

local M = {}

---@type table<string, table<string, table<string, string>>>  fg -> bg -> flags -> group name
local cache = {}

---@type table<string, [string, string, string]>  group name -> the (fg, bg, flags) it was built from
local defined = {}

---@type integer  exact groups defined so far (checked against config.max_groups)
local exact = 0

---@type boolean  the exact tier is full; further appearances are approximated
local saturated = false

---@type boolean  nvim itself refused a group; nothing more can be defined at all
local exhausted = false

---@type boolean one-time autocmd guard
local watching = false

--- Always exists, in every colorscheme: what an appearance falls back to when nvim will not
--- take another group at all. It paints nothing, which is better than an error per range.
---@type string
local LAST_RESORT = "Normal"

--- The name-safe spelling of a colour token: "d" for the default, "i203" as-is, a truecolour
--- without its "#". Highlight group names take letters, digits and underscores only.
---@param token string
---@return string
local function encode(token)
    if token == "-" then
        return "d"
    end
    if token:sub(1, 1) == "#" then
        return token:sub(2)
    end
    return token
end

--- The nvim_set_hl attributes for one appearance.
---
--- `reverse` is resolved HERE rather than passed through as the `reverse` attribute, because
--- the swap has to happen against real colours: a reversed cell that names only a foreground
--- must take its new foreground from the editor's background, and nvim's own `reverse` would
--- swap against whatever the group happens to hold. The missing side comes from Normal — read,
--- not guessed (5.4) — and stays nil if the theme is transparent, which is still the right
--- answer: half a swap on a surface that has no colour of its own.
---@param fg    string  colour token
---@param bg    string  colour token
---@param flags string  subset of "biur", or "-"
---@return table
local function attributes(fg, bg, flags)
    local f = palette.resolve(fg)
    local b = palette.resolve(bg)
    if flags:find("r", 1, true) then
        local normal = palette.normal()
        f, b = b or normal.bg, f or normal.fg
    end
    return {
        fg = f,
        bg = b,
        bold = flags:find("b", 1, true) ~= nil or nil,
        italic = flags:find("i", 1, true) ~= nil or nil,
        underline = flags:find("u", 1, true) ~= nil or nil,
    }
end

--- Install the theme-change watch (idempotent). Both events are needed: `:colorscheme` clears
--- every highlight group, and lvim-colorscheme applies its variants (including the picker's
--- live preview) by setting highlights directly and firing `User LvimColorscheme` instead.
---@return nil
local function watch()
    if watching then
        return
    end
    watching = true
    local aug = vim.api.nvim_create_augroup("LvimAnsiHighlights", { clear = true })
    vim.api.nvim_create_autocmd("ColorScheme", {
        group = aug,
        callback = M.refresh,
        desc = "lvim-ansi: re-derive the ANSI groups after a colorscheme change",
    })
    vim.api.nvim_create_autocmd("User", {
        group = aug,
        pattern = "LvimColorscheme",
        callback = M.refresh,
        desc = "lvim-ansi: re-derive the ANSI groups after an lvim-colorscheme variant change",
    })
end

--- Prepare the module (idempotent). attach()/colorize() call it, so the plugin works without
--- ever calling setup().
---@return nil
function M.setup()
    watch()
end

--- The slot in the appearance cache for one (fg, bg, flags), created on the way.
---@param fg    string
---@param bg    string
---@return table<string, string>
local function slot(fg, bg)
    local by_bg = cache[fg]
    if not by_bg then
        by_bg = {}
        cache[fg] = by_bg
    end
    local by_flags = by_bg[bg]
    if not by_flags then
        by_flags = {}
        by_bg[bg] = by_flags
    end
    return by_flags
end

--- Define one appearance's group, remembering it so a theme change can re-derive it.
--- Returns nil if nvim would not take another group — see LAST_RESORT.
---@param fg    string
---@param bg    string
---@param flags string
---@return string|nil name
local function define(fg, bg, flags)
    local name = ("LvimAnsi_f_%s_b_%s_%s"):format(encode(fg), encode(bg), flags == "-" and "n" or flags)
    if exhausted then
        return nil
    end
    -- Groups are a finite global resource and running out is a hard error, not a return value;
    -- one refusal must not take the whole dump down with it.
    local ok = pcall(vim.api.nvim_set_hl, 0, name, attributes(fg, bg, flags))
    if not ok then
        exhausted = true
        return nil
    end
    defined[name] = { fg, bg, flags }
    slot(fg, bg)[flags] = name
    return name
end

--- The group for one appearance, defining it the first time it is asked for.
---
--- Three tiers, in order: the exact appearance while there is budget for it; an approximation
--- once there is not (see config.max_groups); and Normal — which paints nothing — if nvim
--- refuses even that. A dump that runs out of colours must still show its text.
---@param fg    string  colour token: "-" | "iN" | "#rrggbb"
---@param bg    string  colour token
---@param flags string  subset of "biur" in that order, or "-"
---@return string  highlight group name
function M.group(fg, bg, flags)
    local by_flags = slot(fg, bg)
    local name = by_flags[flags]
    if name then
        return name
    end

    if not saturated and exact < config.max_groups then
        name = define(fg, bg, flags)
        if name then
            exact = exact + 1
            return name
        end
    end

    -- Past the budget the appearance is APPROXIMATED rather than refused: the foreground is
    -- quantised onto the 256-colour palette and the background dropped. That maps an unbounded
    -- set of truecolours onto at most 257 x 16 combinations, so the group count stops growing
    -- while a gradient still comes out a gradient.
    if not saturated then
        saturated = true
        if config.notify then
            vim.notify(
                ("lvim-ansi: %d distinct appearances — further colours are approximated onto "):format(exact)
                    .. "the 256-colour palette (see config.max_groups)",
                vim.log.levels.WARN
            )
        end
    end

    local qfg = palette.quantise(fg)
    name = slot(qfg, "-")[flags] or define(qfg, "-", flags) or LAST_RESORT
    by_flags[flags] = name
    return name
end

--- Re-derive every group already handed out, under the same name. The ranges keep their group,
--- so nothing has to be repainted — indices 0–15 and the reverse swap simply mean something
--- else now. Called on every theme change.
---@return nil
function M.refresh()
    palette.flush()
    for name, spec in pairs(defined) do
        pcall(vim.api.nvim_set_hl, 0, name, attributes(spec[1], spec[2], spec[3]))
    end
end

--- How many groups are defined, and whether the exact tier ran out (health, :LvimAnsi status).
---@return integer count, boolean approximating
function M.count()
    local n = 0
    for _ in pairs(defined) do
        n = n + 1
    end
    return n, saturated
end

return M
