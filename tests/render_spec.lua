-- The two front-ends against a real buffer: what actually ends up on the screen.
--
-- Everything here is checked through the public API — attach / colorize / detach — because
-- that is the only thing lvim-zcopy's one-line `-c` can reach.

local ansi = require("lvim-ansi")
local config = require("lvim-ansi.config")
local highlights = require("lvim-ansi.highlights")
local render = require("lvim-ansi.render")

--- A scratch buffer holding `lines`.
---@param lines string[]
---@return integer
local function buffer(lines)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    return buf
end

--- Every range painted in a buffer, as (row, start_col, end_col, group).
---@param buf integer
---@return table[]
local function marks(buf)
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, render.ns, 0, -1, { details = true })) do
        out[#out + 1] = { m[2], m[3], m[4].end_col, m[4].hl_group }
    end
    return out
end

---@return string[]
local function plain_lines()
    return vim.split(fixture("dump.txt"), "\n", { plain = true })
end

describe("lvim-ansi.attach — ranges somebody else computed")

it("paints the sidecar's ranges and leaves the text alone", function()
    local lines = plain_lines()
    local buf = buffer(lines)
    truthy(ansi.attach(buf, FIXTURES .. "/dump.spans"), "attach")

    local painted = marks(buf)
    local rows = select(2, fixture("dump.spans"):gsub("\n", ""))
    eq(rows, #painted, "one extmark per range")
    -- the first range of the fixture: row 0, bytes 0..3, palette red
    eq({ 0, 0, 3 }, { painted[1][1], painted[1][2], painted[1][3] })
    eq("LvimAnsi_f_i1_b_d_n", painted[1][4])

    -- criterion 2: the buffer is the plain text, byte for byte, with no escape in it
    eq(lines, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    truthy(not fixture("dump.txt"):find("\27", 1, true), "no escape reached the buffer")
    ansi.detach(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
end)

it("the multi-byte range lands where the sidecar said, not one character early", function()
    local buf = buffer(plain_lines())
    truthy(ansi.attach(buf, FIXTURES .. "/dump.spans"))
    local found = nil
    for _, m in ipairs(marks(buf)) do
        if m[1] == 4 and m[2] == 26 then
            found = m
        end
    end
    truthy(found, "the underlined range on the Cyrillic + Nerd Font line")
    eq(37, found[3], "and it ends at the end of the line, in bytes")
    ansi.detach(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
end)

it("turns the buffer into a dump, not a file", function()
    local buf = buffer(plain_lines())
    truthy(ansi.attach(buf, FIXTURES .. "/dump.spans"))
    eq("nofile", vim.bo[buf].buftype)
    eq(false, vim.bo[buf].swapfile)
    eq(false, vim.bo[buf].modifiable)
    eq("wipe", vim.bo[buf].bufhidden)
    ansi.detach(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
end)

it("detach removes every range", function()
    local buf = buffer(plain_lines())
    truthy(ansi.attach(buf, FIXTURES .. "/dump.spans"))
    truthy(#marks(buf) > 0)
    ansi.detach(buf)
    eq(0, #marks(buf))
    vim.api.nvim_buf_delete(buf, { force = true })
end)

it("a missing sidecar fails quietly — the dump still opens", function()
    local buf = buffer({ "text" })
    local saved = config.notify
    config.notify = false
    eq(false, ansi.attach(buf, FIXTURES .. "/nope.spans"))
    config.notify = saved
    eq(0, #marks(buf))
    eq({ "text" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    vim.api.nvim_buf_delete(buf, { force = true })
end)

it("over the threshold it goes lazy, and places no real extmarks", function()
    local buf = buffer(plain_lines())
    local saved = config.eager_limit
    config.eager_limit = 0
    truthy(ansi.attach(buf, FIXTURES .. "/dump.spans"))
    config.eager_limit = saved
    eq("lazy", ansi.attached()[buf].mode)
    eq(0, #marks(buf), "a lazy buffer holds nothing until it is drawn")
    ansi.detach(buf)
    vim.api.nvim_buf_delete(buf, { force = true })
end)

describe("lvim-ansi.colorize — a buffer that still has the escapes in it")

it("strips the escapes and paints exactly what the sidecar would have", function()
    local raw = vim.split(fixture("dump.ansi"), "\n", { plain = true })
    local buf = buffer(raw)
    truthy(ansi.colorize(buf, { trim_trailing_blank = true }), "colorize")

    eq(plain_lines(), vim.api.nvim_buf_get_lines(buf, 0, -1, false), "the text is the plain dump")

    -- and the ranges are the same ones attach() would have placed
    local reference = buffer(plain_lines())
    truthy(ansi.attach(reference, FIXTURES .. "/dump.spans"))
    eq(marks(reference), marks(buf), "both doors produce the same painting")

    ansi.detach(buf)
    ansi.detach(reference)
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.api.nvim_buf_delete(reference, { force = true })
end)

it("a buffer with no escapes is left exactly as it was", function()
    local buf = buffer({ "nothing", "to", "strip" })
    truthy(ansi.colorize(buf))
    eq({ "nothing", "to", "strip" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    eq(false, vim.bo[buf].modified, "and not marked modified for nothing")
    eq(0, #marks(buf))
    vim.api.nvim_buf_delete(buf, { force = true })
end)

it("colorize leaves the buffer editable unless asked otherwise", function()
    local buf = buffer({ "\27[31mred\27[0m" })
    truthy(ansi.colorize(buf))
    eq(true, vim.bo[buf].modifiable)
    eq({ "red" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    vim.api.nvim_buf_delete(buf, { force = true })
end)

describe("lvim-ansi.highlights — one group per appearance, re-derived on theme change")

it("the same appearance asked for twice is one group", function()
    local before = highlights.count()
    local a = highlights.group("i203", "i236", "bu")
    local b = highlights.group("i203", "i236", "bu")
    eq(a, b)
    eq("LvimAnsi_f_i203_b_i236_bu", a)
    eq(before + 1, highlights.count(), "only one new definition")
end)

it("reverse swaps the colours instead of asking nvim to", function()
    vim.api.nvim_set_hl(0, "Normal", { fg = "#c0c0c0", bg = "#101010" })
    require("lvim-ansi.palette").flush()
    local name = highlights.group("#cb4f4f", "-", "r")
    local hl = vim.api.nvim_get_hl(0, { name = name })
    eq(0x101010, hl.fg, "the foreground comes from Normal's background")
    eq(0xcb4f4f, hl.bg, "and the old foreground becomes the background")
    truthy(not hl.reverse, "the swap is resolved, not delegated")
end)

it("a colorscheme change re-derives indices 0-15 under the same group name", function()
    vim.g.terminal_color_2 = "#00cd00"
    require("lvim-ansi.palette").flush()
    local name = highlights.group("i2", "-", "-")
    eq(0x00cd00, vim.api.nvim_get_hl(0, { name = name }).fg)

    -- the theme changes; the ranges keep pointing at the same group, which must now hold the
    -- new colour
    vim.g.terminal_color_2 = "#7fb219"
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    eq(name, highlights.group("i2", "-", "-"), "the name is stable")
    eq(0x7fb219, vim.api.nvim_get_hl(0, { name = name }).fg, "the colour is not")

    -- a truecolour range is theme-independent and must NOT move
    local fixed = highlights.group("#ff8000", "-", "-")
    vim.api.nvim_exec_autocmds("ColorScheme", {})
    eq(0xff8000, vim.api.nvim_get_hl(0, { name = fixed }).fg)
end)

it("past the budget, appearances are approximated instead of refused", function()
    -- nvim runs out of highlight groups at about 19,600 and asking for one past that is a
    -- hard error, so an unbounded set of truecolours has to collapse onto a bounded one.
    local palette = require("lvim-ansi.palette")
    local saved_max, saved_notify = config.max_groups, config.notify
    config.max_groups = 0 -- already over budget: everything is approximated
    config.notify = false

    local a = highlights.group("#ff0102", "i236", "b")
    local b = highlights.group("#ff0304", "i236", "b")
    eq(a, b, "two near truecolours collapse onto one quantised group")
    truthy(not a:find("i236", 1, true), "the background is dropped in the approximate tier")
    eq(select(2, highlights.count()), true, "and the module says it is approximating")

    config.max_groups, config.notify = saved_max, saved_notify
    -- the quantiser itself
    eq("i196", palette.quantise("#ff0000"), "pure red lands on the cube")
    eq("i16", palette.quantise("#000000"))
    eq("i231", palette.quantise("#ffffff"))
    eq("i240", palette.quantise("#585858"), "a grey prefers the ramp over a washed-out cube cell")
    eq("i203", palette.quantise("i203"), "an index is already quantised")
    eq("-", palette.quantise("-"))
end)
