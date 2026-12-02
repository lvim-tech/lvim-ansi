-- lvim-ansi: :checkhealth lvim-ansi.
--
-- Diagnoses what makes a dump look WRONG rather than broken — the failures that produce a
-- plausible picture and no error. Chief among them 'termguicolors': without it nvim cannot
-- paint a `#rrggbb` at all, so a truecolour dump silently comes out in whatever the 16-colour
-- approximation is. Then the terminal colours behind indices 0–15 (a theme that names none
-- falls back to xterm's, which will not match the rest of the editor), and what is actually
-- painted in the current buffer.
--
-- Read-only reporting; never mutates config or state.
--
---@module "lvim-ansi.health"

local config = require("lvim-ansi.config")
local highlights = require("lvim-ansi.highlights")
local palette = require("lvim-ansi.palette")

local M = {}

--- The one that decides whether the colours are real.
---@param health table  the vim.health reporter
---@return nil
local function check_colours(health)
    if vim.o.termguicolors then
        health.ok("'termguicolors' is on — 24-bit colours are painted as written")
    else
        health.error(
            "'termguicolors' is off — every #rrggbb is approximated to the 16-colour palette, "
                .. "so a dump comes out in the wrong colours rather than none. Set it: vim.o.termguicolors = true"
        )
    end

    local named, missing = {}, {}
    for i = 0, 15 do
        local value = vim.g["terminal_color_" .. i]
        if type(value) == "string" and value:match("^#%x%x%x%x%x%x$") then
            named[#named + 1] = i
        else
            missing[#missing + 1] = i
        end
    end
    if #missing == 0 then
        health.ok("the colorscheme names all 16 terminal colours — indices 0–15 match the editor")
    elseif #named == 0 then
        health.warn(
            "the colorscheme names no terminal colours (vim.g.terminal_color_0..15) — "
                .. "indices 0–15 fall back to xterm's defaults, which will not match your theme"
        )
    else
        health.warn(
            ("the colorscheme names only %d of the 16 terminal colours; %s fall back to xterm's defaults"):format(
                #named,
                table.concat(missing, ", ")
            )
        )
    end

    local normal = palette.normal()
    if normal.bg then
        health.ok(("Normal background is %s — reverse has something to swap in"):format(normal.bg))
    else
        health.info(
            "Normal names no background (a transparent theme) — a reversed range that carries only a "
                .. "foreground gets half a swap, which is the honest answer for a surface with no colour of its own"
        )
    end
end

--- What is painted right now.
---@param health table  the vim.health reporter
---@return nil
local function check_buffers(health)
    local attached = require("lvim-ansi").attached()
    local n = 0
    for buf, info in pairs(attached) do
        n = n + 1
        health.info(
            ("buffer %d: %d ranges from %s, painted %s%s"):format(
                buf,
                info.count,
                info.source == "spans" and info.path or "the buffer's own escapes",
                info.mode,
                info.mode == "lazy" and " (decoration provider — visible lines only)" or ""
            )
        )
    end
    if n == 0 then
        health.info("no buffer is painted right now")
    end
    local groups, approximating = highlights.count()
    if approximating then
        health.warn(
            ("%d highlight groups defined — the budget (config.max_groups = %d) ran out, so further "):format(
                groups,
                config.max_groups
            ) .. "colours are quantised onto the 256-colour palette and lose their background"
        )
    else
        health.info(("%d highlight groups defined (one per distinct appearance)"):format(groups))
    end
end

--- Validate the live config; error per violation, ok when clean.
---@param health table  the vim.health reporter
---@return nil
local function check_config(health)
    local problems = 0
    if type(config.eager_limit) ~= "number" or config.eager_limit < 0 then
        health.error(("eager_limit must be a non-negative number (got %s)"):format(vim.inspect(config.eager_limit)))
        problems = problems + 1
    end
    if type(config.max_groups) ~= "number" or config.max_groups < 1 then
        health.error(("max_groups must be a positive number (got %s)"):format(vim.inspect(config.max_groups)))
        problems = problems + 1
    elseif config.max_groups > 16000 then
        health.warn(
            ("max_groups = %d leaves little room — nvim runs out of highlight groups at about 19,600, "):format(
                config.max_groups
            ) .. "shared with the colorscheme's and every syntax group in the session"
        )
    end
    if type(config.priority) ~= "number" then
        health.error(("priority must be a number (got %s)"):format(vim.inspect(config.priority)))
        problems = problems + 1
    end
    if type(config.buffer) ~= "table" or type(config.buffer.manage) ~= "boolean" then
        health.error("buffer.manage must be a boolean")
        problems = problems + 1
    end
    if config.auto.enabled and vim.tbl_isempty(config.auto.patterns or {}) then
        health.warn("auto.enabled is true but auto.patterns is empty — nothing will ever be colorized")
    end
    if problems == 0 then
        health.ok(
            ("config valid (eager_limit=%d, max_groups=%d, priority=%d)"):format(
                config.eager_limit,
                config.max_groups,
                config.priority
            )
        )
    end
end

--- Run the health report.
---@return nil
function M.check()
    local health = vim.health
    health.start("lvim-ansi")

    if vim.fn.has("nvim-0.12") == 1 then
        health.ok("Neovim >= 0.12")
    else
        health.error("Neovim >= 0.12 is required (the lvim-tech set targets 0.12)")
    end

    if pcall(require, "lvim-utils.utils") then
        health.ok("lvim-utils found (config merge)")
    else
        health.error("lvim-utils not found — lvim-ansi requires it")
    end

    check_colours(health)

    if vim.fn.executable("lvim-zcopy") == 1 then
        health.ok("lvim-zcopy found — its `o` key hands nvim a plain dump plus a .spans sidecar")
    else
        health.info("lvim-zcopy not on $PATH — :LvimAnsi colorize still reads raw escapes from any buffer")
    end

    -- The live report loads the plugin itself, which cannot load without lvim-utils (reported above).
    if pcall(require, "lvim-utils.utils") then
        check_buffers(health)
    end
    check_config(health)
end

return M
