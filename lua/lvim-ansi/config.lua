-- lvim-ansi: the live configuration table.
-- Holds the defaults; setup() merges user overrides into it in place (lvim-utils.utils.merge),
-- so every require("lvim-ansi.config") reader sees the effective values. No runtime state lives
-- here — the attached buffers are the plugin's state, this table is pure configuration and
-- everything in it may be flipped live (the next attach/colorize reads the current values).
--
---@module "lvim-ansi.config"

---@class LvimAnsiBufferConfig
---@field manage     boolean  Apply the dump-buffer options on attach() (a scrollback is not a file)
---@field bufhidden  string   'bufhidden' for a managed buffer — "wipe" throws the dump away when hidden

---@class LvimAnsiAutoConfig
---@field enabled  boolean   Colorize matching buffers automatically on BufReadPost
---@field patterns string[]  File patterns the autocmd watches (only consulted when enabled)

---@class LvimAnsiStripConfig
---@field trim_trailing_blank boolean  Drop trailing lines that paint nothing (a dump's dead space)

---@class LvimAnsiConfig
---@field eager_limit integer               Ranges placed as real extmarks at once; above it, a decoration provider
---@field max_groups  integer               Distinct appearances given an exact highlight group; past it, approximated
---@field priority    integer               Extmark priority for every painted range
---@field notify      boolean               Report an unreadable / malformed spans file (decoration must not shout)
---@field buffer      LvimAnsiBufferConfig  Buffer options applied by attach()
---@field strip       LvimAnsiStripConfig   Behaviour of the raw-escape colorizer
---@field auto        LvimAnsiAutoConfig    Opt-in autocmd for the colorizer

---@type LvimAnsiConfig
return {
    -- Above this many ranges the buffer is painted by a decoration provider instead of real
    -- extmarks: only the lines actually on screen are marked, and they are re-marked on every
    -- redraw. Real extmarks are cheaper per redraw but every one of them is stored and shifted
    -- by the marktree, so a 100k-line scrollback with hundreds of ranges per line has to be
    -- lazy. Below the threshold the eager path is the simpler, sturdier one.
    eager_limit = 20000,
    -- Highlight groups are a GLOBAL, FINITE resource — nvim runs out at about 19,600 of them,
    -- shared with the colorscheme's and every syntax group in the session, and asking for one
    -- past that is a hard error. One group per distinct appearance is normally a few hundred
    -- (a terminal draws with a palette), but a truecolour gradient has one per character. Past
    -- this many, appearances are approximated instead: the foreground is quantised to the
    -- 256-colour palette and the background dropped, which is bounded at ~4,100 more groups.
    -- Colours go slightly wrong there; without it they would stop entirely.
    max_groups = 8192,
    -- Above the default syntax/treesitter layers (0/100) — this IS the appearance of the text,
    -- not an annotation on it — and below the 200-ish range plugins use for cursor/selection
    -- overlays, which must still win.
    priority = 100,
    notify = true,
    buffer = {
        -- A scrollback dump is not a file: nothing here should be written back, swapped, or
        -- kept around after it is closed. Off if you attach ranges to a buffer you own.
        manage = true,
        bufhidden = "wipe",
    },
    strip = {
        -- A pane dump ends in whatever was below the last output. Trimming that is right for a
        -- dump and wrong for a buffer the user owns, so the colorizer does not do it by
        -- default — deleting lines is not what "colorize" promises.
        trim_trailing_blank = false,
    },
    -- Nothing attaches itself. Colorizing rewrites the buffer text (the escapes come out), which
    -- is too much to do behind someone's back to every buffer that happens to hold an escape.
    auto = {
        enabled = false,
        patterns = { "*.ansi" },
    },
}
