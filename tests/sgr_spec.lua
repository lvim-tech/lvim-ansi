-- The SGR state machine — the nine tests lvim-zcopy's Rust `mod tests` holds, carried over
-- one for one. Same names, same cases, same expectations. They exist twice on purpose: two
-- parsers of the same format that drift apart mean the same dump looks different depending on
-- which door it came through, and these are the assertions that would notice.

local ansi = require("lvim-ansi.ansi")

--- The style a run of SGR parameter strings leaves behind.
---@param params string[]
---@return LvimAnsiCell
local function style(params)
    local cell = ansi.cell()
    for _, p in ipairs(params) do
        ansi.apply_sgr(p, cell)
    end
    return cell
end

--- The Lua equivalent of the Rust `load`: split a dump on newlines and scan every line with
--- one carried state, then trim the dead space at the bottom.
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

--- The appearance of one byte of a scanned line.
---@param runs LvimAnsiRun[]
---@param byte integer  0-based
---@return LvimAnsiCell
local function cell_at(runs, byte)
    for _, run in ipairs(runs) do
        if byte >= run.s and byte < run.e then
            return run.cell
        end
    end
    return ansi.cell()
end

describe("lvim-ansi.ansi — the SGR parser (ported from lvim-zcopy)")

it("backgrounds_are_read", function()
    -- The whole point: an editor paints its theme with the background.
    eq("i1", style({ "41" }).bg)
    eq("i12", style({ "104" }).bg)
    eq("i236", style({ "48;5;236" }).bg)
    eq("#282c34", style({ "48;2;40;44;52" }).bg)
    -- ...and are given back.
    eq(nil, style({ "41", "49" }).bg)
    eq(nil, style({ "41", "0" }).bg)
end)

it("a_background_does_not_disturb_the_foreground", function()
    local cell = style({ "38;5;203;48;5;236" })
    eq("i203", cell.fg)
    eq("i236", cell.bg)
end)

it("the_colon_form_reads_the_same_as_the_semicolon_form", function()
    -- `38:2::R:G:B` carries an empty colour-space field. Read as a zero it would be taken for
    -- the red component and every value would shift by one — a wrong colour, not a missing one.
    local semi = style({ "38;2;255;128;0" })
    local colon = style({ "38:2::255:128:0" })
    eq(semi.fg, colon.fg)
    eq("#ff8000", colon.fg)
    -- The short colon form, without the empty slot.
    eq("i236", style({ "48:5:236" }).bg)
end)

it("attributes_go_on_and_off", function()
    local on = style({ "1;3;4;7" })
    truthy(on.bold and on.italic and on.underline and on.reverse, "all four on")
    local off = style({ "1;3;4;7", "22;23;24;27" })
    truthy(not (off.bold or off.italic or off.underline or off.reverse), "all four off")
    -- A styled underline (`4:3` is curly) is still an underline.
    truthy(style({ "4:3" }).underline, "4:3 underlines")
end)

it("a_reset_clears_everything", function()
    eq(ansi.cell(), style({ "1;4;38;5;9;48;5;236", "0" }))
    -- An empty parameter list means 0.
    eq(ansi.cell(), style({ "1;41", "" }))
end)

it("a_truncated_colour_leaves_the_style_alone", function()
    -- Keeping the previous colour is the only safe answer: a guess here paints the wrong
    -- colour for the rest of the line.
    eq("i1", style({ "31", "38;2;255" }).fg)
    eq(nil, ansi.extended_colour({ n = 1, 9 }, 1))
end)

it("trailing_blank_lines_are_trimmed_however_they_are_spelled", function()
    -- Empty, and padded out with spaces: both are dead space below the output, and a pane
    -- dump produces both.
    local clean = load_dump("text\n\n    \n\t\n\n")
    eq(1, #clean, "line count")
    eq("text", clean[1])
end)

it("a_coloured_bar_of_spaces_is_not_blank", function()
    -- A statusline is spaces with a background. Trimming it would delete something the pane
    -- actually showed.
    local clean, runs = load_dump("text\n\x1b[48;5;236m      \x1b[0m\n")
    eq(2, #clean, "the coloured bar was trimmed")
    eq("i236", cell_at(runs[2], 0).bg)
    -- Reverse and underline paint on a space too.
    eq(2, #load_dump("text\n\x1b[7m   \x1b[0m\n"), "a reversed bar was trimmed")
    eq(2, #load_dump("text\n\x1b[4m   \x1b[0m\n"), "an underlined bar was trimmed")
    -- ...but a plain foreground on spaces is invisible, so it is blank.
    eq(1, #load_dump("text\n\x1b[31m   \x1b[0m\n"), "an invisible line was kept")
end)

it("the_dump_becomes_lines_with_a_colour_for_every_character", function()
    local clean, runs = load_dump("\x1b[48;5;236m\x1b[38;5;203mred\x1b[0m plain\nsecond\n")
    eq(2, #clean)
    eq("red plain", clean[1])
    eq("second", clean[2])
    -- The escapes are gone from the text but not from the appearance.
    eq("i236", cell_at(runs[1], 0).bg)
    eq("i203", cell_at(runs[1], 0).fg)
    eq(nil, cell_at(runs[1], 4).bg, "the reset must end the background")
end)

describe("lvim-ansi.ansi — what only the Lua side has to get right")

it("the style carries across lines, the way a terminal's does", function()
    local _, runs = load_dump("\x1b[35mopen\nstill magenta\x1b[0m\n")
    eq("i5", cell_at(runs[1], 0).fg)
    eq("i5", cell_at(runs[2], 0).fg, "a colour opened on one line colours the next")
end)

it("offsets are bytes on the CLEANED line, not characters", function()
    -- Both hazards at once: the escapes move everything after them, and Cyrillic is two bytes
    -- a character. Counted as characters this range would say 6; measured on the raw line it
    -- would say 15. The editor needs 12.
    local clean, runs = load_dump("\x1b[31mПривет\x1b[0m свят\n")
    eq("Привет свят", clean[1])
    eq(2, #runs[1], "the coloured word and the plain rest are two runs")
    eq(0, runs[1][1].s)
    eq(12, runs[1][1].e)
    eq("i1", runs[1][1].cell.fg)
    eq(12, #"Привет", "six Cyrillic characters are twelve bytes")
    eq("Привет", clean[1]:sub(1, 12), "the range covers the coloured word and nothing else")
end)

it("identical neighbours are one run, not one per character", function()
    -- An escape that changes nothing (a cursor move) must not split a range either.
    local _, runs = load_dump("\x1b[1;31mabc\x1b[2Kdef\x1b[0m\n")
    eq(1, #runs[1], "got " .. vim.inspect(runs[1]))
    eq(0, runs[1][1].s)
    eq(6, runs[1][1].e)
end)

it("non-SGR sequences leave the text and the style alone", function()
    -- A cursor move, an OSC title (BEL-terminated), an OSC with the ESC-\ terminator, and a
    -- carriage return: all plumbing, none of it text.
    local clean = load_dump("\x1b[2Ka\x1b]0;title\x07b\x1b]8;;url\x1b\\c\rd\n")
    eq("abcd", clean[1])
end)

it("a lone ESC inside an OSC is not a terminator", function()
    local clean = load_dump("a\x1b]0;ti\x1bXtle\x07b\n")
    eq("ab", clean[1])
end)
