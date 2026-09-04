-- lvim-ansi.render: ranges onto the screen, by one of two routes.
--
-- Below `eager_limit` ranges the buffer gets real extmarks: set once, nvim keeps them, redraw
-- costs nothing. Above it that stops being affordable — a 100k-line scrollback with hundreds
-- of ranges per line is millions of marks, and the marktree has to store and shift every one
-- of them — so the buffer is painted by a DECORATION PROVIDER instead: nvim calls back per
-- visible line, per redraw, and the marks it makes there are ephemeral. The work then scales
-- with the window, not with the file, and only the parse is O(file).
--
-- One namespace for both. The provider is registered once and dispatches on the buffer, so
-- eagerly-painted buffers (which hold real marks in the same namespace) simply never reach
-- `on_line` — `on_win` turns it away.
--
-- Every range is CLAMPED to the line it lands on. A sidecar can disagree with the text it
-- describes (a truncated write, a buffer edited underneath) and `nvim_buf_set_extmark` treats
-- a column past the end of the line as an error, which would lose every later range too.
--
---@module "lvim-ansi.render"

local config = require("lvim-ansi.config")

local M = {}

--- The one namespace every range is painted in.
---@type integer
M.ns = vim.api.nvim_create_namespace("lvim_ansi")

---@type table<integer, LvimAnsiSpans>  buffers painted by the decoration provider
local lazy = {}

---@type boolean  the provider is registered once, for the lifetime of the session
local provider = false

--- Paint every range at once as real extmarks.
---@param buf   integer
---@param sp    LvimAnsiSpans
---@return integer placed
local function eager(buf, sp)
    -- one API call for the line lengths, rather than one per range
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local set = vim.api.nvim_buf_set_extmark
    local ns = M.ns
    -- one options table, refilled per range: nvim reads it synchronously, and a fresh table
    -- per range is the single biggest allocation in this loop
    local opts = { end_row = 0, end_col = 0, hl_group = "", priority = config.priority }
    local rows, starts, ends, groups = sp.row, sp.s, sp.e, sp.group
    local placed = 0
    for i = 1, sp.count do
        local row = rows[i]
        local text = lines[row + 1]
        if text then
            local len = #text
            local s, e = starts[i], ends[i]
            if e > len then
                e = len
            end
            if s < e then
                opts.end_row = row
                opts.end_col = e
                opts.hl_group = groups[i]
                set(buf, ns, row, s, opts)
                placed = placed + 1
            end
        end
    end
    return placed
end

--- Register the decoration provider (once). It serves every lazily-painted buffer.
---@return nil
local function ensure_provider()
    if provider then
        return
    end
    provider = true
    local get_lines = vim.api.nvim_buf_get_lines
    local set = vim.api.nvim_buf_set_extmark
    local ns = M.ns
    vim.api.nvim_set_decoration_provider(ns, {
        on_win = function(_, _, buf)
            return lazy[buf] ~= nil
        end,
        on_line = function(_, _, buf, row)
            local sp = lazy[buf]
            if not sp then
                return
            end
            local from = sp.first[row]
            if not from then
                return
            end
            local text = get_lines(buf, row, row + 1, false)[1]
            if not text then
                return
            end
            local len = #text
            local starts, ends, groups = sp.s, sp.e, sp.group
            local opts = { end_row = row, end_col = 0, hl_group = "", priority = config.priority, ephemeral = true }
            for i = from, sp.last[row] do
                local s, e = starts[i], ends[i]
                if e > len then
                    e = len
                end
                if s < e then
                    opts.end_col = e
                    opts.hl_group = groups[i]
                    set(buf, ns, row, s, opts)
                end
            end
        end,
    })
end

--- Paint a buffer. Clears whatever was there first, so re-attaching is not additive.
---@param buf integer
---@param sp  LvimAnsiSpans
---@return string mode  "empty" | "eager" | "lazy"
function M.apply(buf, sp)
    M.clear(buf)
    if sp.count == 0 then
        return "empty"
    end
    if sp.count <= config.eager_limit then
        eager(buf, sp)
        return "eager"
    end
    lazy[buf] = sp
    ensure_provider()
    return "lazy"
end

--- Remove every range from a buffer (both routes).
---@param buf integer
---@return nil
function M.clear(buf)
    lazy[buf] = nil
    if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_clear_namespace(buf, M.ns, 0, -1)
    end
end

return M
