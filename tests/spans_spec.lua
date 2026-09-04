-- The range model, the sidecar reader, and the colour resolution.
--
-- The important one here is the PARITY test. tests/fixtures/dump.ansi is a raw dump;
-- dump.spans is what lvim-zcopy's Rust `build_spans` made of it and dump.txt is the plain text
-- it hands nvim. The Lua parser must produce that sidecar byte for byte — that is the whole
-- claim of the two-front-end design, and the only thing that will notice when one side gets a
-- fix the other does not.

local ansi = require("lvim-ansi.ansi")
local palette = require("lvim-ansi.palette")
local spans = require("lvim-ansi.spans")

--- Scan a whole dump body the way lvim-zcopy's `load` does, trailing trim included.
---@param body string
---@return string[] clean, LvimAnsiRun[][] runs
local function load_dump(body)
    local raw = vim.split(body, "\n", { plain = true })
    local state = ansi.state()
    local clean, runs = {}, {}
    for i, line in ipairs(raw) do
        clean[i], runs[i] = ansi.scan(line, state)
    end
    while #clean > 1 and ansi.paints_nothing(clean[#clean], runs[#clean]) do
        clean[#clean] = nil
        runs[#runs] = nil
    end
    return clean, runs
end

--- Write scanned runs out in the .spans format, exactly as build_spans does.
---@param runs LvimAnsiRun[][]
---@return string
local function to_spans(runs)
    local out = {}
    for row, line in ipairs(runs) do
        for _, run in ipairs(line) do
            if not ansi.is_default(run.cell) then
                local fg, bg, flags = ansi.encode(run.cell)
                out[#out + 1] = table.concat({ row - 1, run.s, run.e, fg, bg, flags }, "\t")
            end
        end
    end
    return #out > 0 and (table.concat(out, "\n") .. "\n") or ""
end

describe("lvim-ansi — parity with the Rust parser")

it("the Lua parser rebuilds lvim-zcopy's sidecar byte for byte", function()
    local clean, runs = load_dump(fixture("dump.ansi"))
    eq(fixture("dump.txt"), table.concat(clean, "\n"), "the plain text")
    eq(fixture("dump.spans"), to_spans(runs), "the sidecar")
end)

it("the fixture's ranges land on character boundaries", function()
    -- The fixture holds Cyrillic and Nerd Font glyphs on purpose: a character-counted offset
    -- would both slide the colours left and eventually split a character, which nvim rejects.
    local lines = vim.split(fixture("dump.txt"), "\n", { plain = true })
    local rows = 0
    for row, s, e in fixture("dump.spans"):gmatch("(%d+)\t(%d+)\t(%d+)\t") do
        local text = lines[tonumber(row) + 1]
        truthy(text, "range on row " .. row .. " has no line")
        for _, offset in ipairs({ tonumber(s), tonumber(e) }) do
            truthy(offset <= #text, ("offset %d past the end of %q"):format(offset, text))
            -- a continuation byte is 0b10xxxxxx: 0x80..0xBF
            local b = offset < #text and text:byte(offset + 1) or nil
            truthy(b == nil or b < 0x80 or b > 0xbf, ("offset %d splits a character in %q"):format(offset, text))
        end
        rows = rows + 1
    end
    truthy(rows > 0, "the fixture has ranges")
    -- and the multi-byte case is genuinely covered
    truthy(fixture("dump.txt"):find("[\128-\255]"), "the fixture has multi-byte text")
end)

describe("lvim-ansi.spans — the sidecar reader")

it("reads every range and indexes them by row", function()
    local sp = assert(spans.read(FIXTURES .. "/dump.spans"))
    local rows = select(2, fixture("dump.spans"):gsub("\n", ""))
    eq(rows, sp.count, "one range per line of the sidecar")
    -- row 2 of the fixture carries three ranges, contiguous in the arrays
    eq(3, sp.last[2] - sp.first[2] + 1)
    eq(0, sp.s[sp.first[2]])
    eq(4, sp.e[sp.first[2]])
end)

it("a missing sidecar is an error, not a crash", function()
    local sp, err = spans.read(FIXTURES .. "/does-not-exist.spans")
    eq(nil, sp)
    truthy(err, "an error message")
end)

it("malformed rows are skipped, not fatal", function()
    local path = vim.fn.tempname()
    local fd = assert(io.open(path, "wb"))
    -- a good row, a truncated one, a row with an empty range, and a good one after
    fd:write("0\t0\t4\ti1\t-\t-\n", "1\t0\n", "2\t5\t5\ti2\t-\t-\n", "3\t0\t2\t-\ti236\tb\n")
    fd:close()
    local sp = assert(spans.read(path))
    os.remove(path)
    eq(2, sp.count, "only the two usable rows")
    eq(0, sp.row[1])
    eq(3, sp.row[2])
end)

it("an unreadable colour field becomes the default, not junk in a group name", function()
    local path = vim.fn.tempname()
    local fd = assert(io.open(path, "wb"))
    fd:write("0\t0\t4\tpurple\t#GGHHII\tzz\n")
    fd:close()
    local sp = assert(spans.read(path))
    os.remove(path)
    eq(1, sp.count)
    eq("LvimAnsi_f_d_b_d_n", sp.group[1])
end)

describe("lvim-ansi.palette — an index into a colour")

it("the 6x6x6 cube is arithmetic, not a table", function()
    eq("#000000", palette.index(16)) -- the cube's origin
    eq("#ffffff", palette.index(231)) -- and its far corner
    -- 203 = 16 + 187 -> r 5, g 1, b 1 -> 255, 95, 95
    eq("#ff5f5f", palette.index(203))
end)

it("the grey ramp is 8 + 10 per step", function()
    eq("#080808", palette.index(232))
    eq("#eeeeee", palette.index(255))
end)

it("indices 0-15 follow the colorscheme, and fall back to xterm's when it names none", function()
    local saved = vim.g.terminal_color_1
    vim.g.terminal_color_1 = nil
    palette.flush()
    eq("#cd0000", palette.index(1), "xterm's own red")
    vim.g.terminal_color_1 = "#cb4f4f"
    palette.flush()
    eq("#cb4f4f", palette.index(1), "the theme's red")
    vim.g.terminal_color_1 = saved
    palette.flush()
end)

it("a token resolves to a colour, and the default stays the default", function()
    eq(nil, palette.resolve("-"), "the default is a real answer, not a failure")
    eq("#ff8000", palette.resolve("#FF8000"), "case-folded")
    eq("#080808", palette.resolve("i232"))
    eq(nil, palette.resolve("chartreuse"))
end)
