-- lvim-ansi: terminal colours in a Neovim buffer, without the escapes in the text.
--
-- A scrollback that a terminal drew in colour arrives in an editor as one of two bad things:
-- flat grey text, or `[36m` noise all through it. This plugin makes it look like the pane it
-- came from — foreground and background, bold, italic, underline, reverse — while the BUFFER
-- STAYS PLAIN. Search matches what you see, `yank` puts text in the register and not escape
-- codes, and the columns line up, because the colour lives in extmarks beside the text rather
-- than in the text.
--
-- Two ways in, one core:
--
--   attach(buf, path)   ranges somebody already computed — the .spans sidecar lvim-zcopy
--                       writes next to the plain copy it hands to nvim. Nothing is parsed
--                       here; the ANSI was read once, in Rust, on the way out.
--   colorize(buf)       a buffer that still has the escapes in it. lvim-ansi.ansi parses them
--                       (a faithful port of that same Rust parser), takes them out of the
--                       text, and produces the same ranges.
--
-- Everything after that is shared: one namespace, one highlight group per distinct appearance
-- (lvim-ansi.highlights), colours resolved against the live theme (lvim-ansi.palette), and a
-- renderer that switches to a decoration provider when a dump is too big to mark all at once
-- (lvim-ansi.render).
--
---@module "lvim-ansi"

local ansi = require("lvim-ansi.ansi")
local config = require("lvim-ansi.config")
local highlights = require("lvim-ansi.highlights")
local render = require("lvim-ansi.render")
local spans = require("lvim-ansi.spans")

local ok_utils, utils = pcall(require, "lvim-utils.utils")

local M = {}

---@class LvimAnsiAttachment
---@field source string   "spans" | "buffer"
---@field path   string   the sidecar it came from ("-" for a colorized buffer)
---@field count  integer  ranges painted
---@field mode   string   "empty" | "eager" | "lazy"

---@type table<integer, LvimAnsiAttachment>
local attached = {}

---@type boolean one-time registration (command, auto-colorize autocmd) done
local registered = false

---@type integer|nil  the augroup holding the per-buffer cleanup autocmds
local aug = nil

--- `0` (or nothing) means the current buffer, like every buffer-taking API in nvim.
---@param bufnr? integer
---@return integer|nil
local function resolve(bufnr)
    local buf = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
    if type(buf) ~= "number" or not vim.api.nvim_buf_is_valid(buf) then
        return nil
    end
    return buf
end

--- Report a problem, unless the user asked for silence. Colour is decoration: a missing or
--- broken sidecar must never be louder than the thing it was decorating.
---@param msg string
---@return nil
local function complain(msg)
    if config.notify then
        vim.notify("lvim-ansi: " .. msg, vim.log.levels.WARN)
    end
end

--- Forget a buffer when it goes away, so nothing holds a dead buffer's ranges.
---@param buf integer
---@return nil
local function watch_buffer(buf)
    aug = aug or vim.api.nvim_create_augroup("LvimAnsiBuffers", { clear = false })
    vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
        group = aug,
        buffer = buf,
        once = true,
        callback = function()
            attached[buf] = nil
            render.clear(buf)
        end,
        desc = "lvim-ansi: drop the ranges when the buffer goes",
    })
end

--- Turn the buffer into what a dump is: something to read, not a file to edit. `filetype` is
--- deliberately left alone — syntax detection has nothing true to say about a terminal dump
--- and would fight the ranges for the same characters.
---@param buf integer
---@return nil
local function prepare_buffer(buf)
    if not config.buffer.manage then
        return
    end
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].swapfile = false
    vim.bo[buf].bufhidden = config.buffer.bufhidden
    vim.bo[buf].modifiable = false
end

--- Paint a buffer from a .spans sidecar. This is the lvim-zcopy path: the ranges are already
--- computed, nothing is parsed here.
---@param bufnr? integer  buffer handle, 0 or nil for the current one
---@param path   string   path to the .spans file
---@return boolean  painted
function M.attach(bufnr, path)
    local buf = resolve(bufnr)
    if not buf then
        complain("attach: not a valid buffer")
        return false
    end
    if type(path) ~= "string" or path == "" then
        complain("attach: no spans file given")
        return false
    end
    highlights.setup()
    local sp, err = spans.read(path)
    if not sp then
        complain(err or ("cannot read " .. path))
        return false
    end
    prepare_buffer(buf)
    local ok, mode = pcall(render.apply, buf, sp)
    if not ok then
        render.clear(buf)
        complain(("could not paint %s: %s"):format(path, mode))
        return false
    end
    ---@cast mode string
    attached[buf] = { source = "spans", path = path, count = sp.count, mode = mode }
    watch_buffer(buf)
    return true
end

--- Parse the raw ANSI escapes in a buffer, take them OUT of its text, and paint what they
--- described. The text change is a real, undoable edit — the escapes were in the buffer and
--- now they are not — so a buffer you care about can be put back with `u`.
---@param bufnr? integer  buffer handle, 0 or nil for the current one
---@param opts?  { trim_trailing_blank?: boolean, manage?: boolean }
---@return boolean  painted
function M.colorize(bufnr, opts)
    local buf = resolve(bufnr)
    if not buf then
        complain("colorize: not a valid buffer")
        return false
    end
    opts = opts or {}
    highlights.setup()

    local raw = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local trim = opts.trim_trailing_blank
    if trim == nil then
        trim = config.strip.trim_trailing_blank
    end
    local clean, sp = ansi.parse(raw, { trim_trailing_blank = trim })

    -- Only rewrite when something actually came out. A buffer with no escapes in it must not
    -- be marked modified for nothing.
    local changed = #clean ~= #raw
    if not changed then
        for i = 1, #raw do
            if raw[i] ~= clean[i] then
                changed = true
                break
            end
        end
    end
    if changed then
        local modifiable = vim.bo[buf].modifiable
        vim.bo[buf].modifiable = true
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, clean)
        vim.bo[buf].modifiable = modifiable
    end

    if opts.manage then
        prepare_buffer(buf)
    end
    local ok, mode = pcall(render.apply, buf, sp)
    if not ok then
        render.clear(buf)
        complain("could not paint the buffer: " .. tostring(mode))
        return false
    end
    ---@cast mode string
    attached[buf] = { source = "buffer", path = "-", count = sp.count, mode = mode }
    watch_buffer(buf)
    return true
end

--- Remove every range from a buffer. The text is not touched — a colorized buffer keeps its
--- stripped text (that is what undo is for).
---@param bufnr? integer  buffer handle, 0 or nil for the current one
---@return nil
function M.detach(bufnr)
    local buf = resolve(bufnr)
    if not buf then
        return
    end
    render.clear(buf)
    attached[buf] = nil
end

--- What is painted where (health, `:LvimAnsi status`).
---@return table<integer, LvimAnsiAttachment>
function M.attached()
    local out = {}
    for buf, info in pairs(attached) do
        if vim.api.nvim_buf_is_valid(buf) then
            out[buf] = info
        else
            attached[buf] = nil
        end
    end
    return out
end

--- Register the :LvimAnsi command (once).
---@return nil
local function register_command()
    vim.api.nvim_create_user_command("LvimAnsi", function(cmd)
        local sub = cmd.fargs[1]
        if sub == "colorize" then
            M.colorize(0)
        elseif sub == "attach" then
            local path = cmd.fargs[2]
            if not path then
                vim.notify("lvim-ansi: :LvimAnsi attach needs a .spans file", vim.log.levels.ERROR)
                return
            end
            M.attach(0, vim.fn.expand(path))
        elseif sub == "detach" then
            M.detach(0)
        else
            local info = attached[vim.api.nvim_get_current_buf()]
            vim.notify(
                ("lvim-ansi: buffer=%s  groups=%d  termguicolors=%s"):format(
                    info and ("%s/%s %d ranges"):format(info.source, info.mode, info.count) or "not painted",
                    highlights.count(),
                    tostring(vim.o.termguicolors)
                )
            )
        end
    end, {
        nargs = "*",
        complete = function(arg, line)
            if line:match("^%s*LvimAnsi%s+attach%s") then
                return vim.fn.getcompletion(arg, "file")
            end
            return vim.tbl_filter(function(c)
                return arg == "" or c:find(arg, 1, true) == 1
            end, { "colorize", "attach", "detach", "status" })
        end,
        desc = "lvim-ansi: colorize / attach {spans} / detach / status",
    })
end

--- Install the opt-in auto-colorize autocmd. Off by default: colorizing rewrites the text, and
--- that is too much to do behind someone's back to every buffer that happens to hold an escape.
---@return nil
local function register_auto()
    if not config.auto.enabled or vim.tbl_isempty(config.auto.patterns or {}) then
        return
    end
    vim.api.nvim_create_autocmd("BufReadPost", {
        group = vim.api.nvim_create_augroup("LvimAnsiAuto", { clear = true }),
        pattern = config.auto.patterns,
        callback = function(ev)
            M.colorize(ev.buf)
        end,
        desc = "lvim-ansi: colorize matching buffers on read",
    })
end

--- Configure the plugin. Optional — attach() and colorize() both work without it, which is
--- what lets lvim-zcopy hand nvim a one-line `-c` and get colours. Idempotent: calling it
--- again re-merges the config and re-syncs the auto-colorize autocmd.
---@param opts? LvimAnsiConfig
---@return nil
function M.setup(opts)
    if ok_utils and utils.merge then
        utils.merge(config, opts or {})
    elseif opts then
        -- degraded merge without lvim-utils (nested tables force-extended in place)
        local merged = vim.tbl_deep_extend("force", config, opts)
        for k, v in pairs(merged) do
            config[k] = v
        end
    end
    highlights.setup()
    register_auto()
    if registered then
        return
    end
    registered = true
    register_command()
end

return M
