# lvim-ansi

Terminal colours in a Neovim buffer, without the escapes in the text.

A scrollback that a terminal drew in colour arrives in an editor as one of two bad
things: flat grey text, or `[36m` noise all the way through it. This plugin makes it
look like the pane it came from — foreground and background, bold, italic, underline,
reverse — while **the buffer stays plain**. Search matches what you see, `yank` puts
text in the register and not escape codes, and the columns line up, because the colour
lives in extmarks *beside* the text rather than in it.

There are two ways in and one core:

- **`attach(buf, path)`** — ranges somebody already computed. `lvim-zcopy` writes a
  `.spans` sidecar next to the plain copy it hands to nvim; nothing is parsed here, the
  ANSI was read once on the way out, in Rust.
- **`colorize(buf)`** — a buffer that still has the escapes in it. The SGR parser reads
  them, takes them out of the text and produces the same ranges. It is a faithful port
  of that same Rust parser, and the test suite holds both sides to the same fixture.

Everything after that is shared: one namespace, one highlight group per distinct
*appearance* (not per range), colours resolved against the live theme, and a renderer
that switches to a decoration provider when a dump is too big to mark all at once.

[![License: BSD-3-Clause](https://img.shields.io/badge/License-BSD--3--Clause-blue.svg)](https://github.com/lvim-tech/lvim-ansi/blob/main/LICENSE)

## Installation

Requires Neovim >= 0.12 and `'termguicolors'` (without it every `#rrggbb` is
approximated to the 16-colour palette — `:checkhealth lvim-ansi` says so) and
[`lvim-utils`](https://github.com/lvim-tech/lvim-utils) (the config merge).

### lvim-installer (recommended)

```vim
:LvimInstaller plugins
```

### Native (vim.pack)

```lua
vim.pack.add({
    { src = "https://github.com/lvim-tech/lvim-utils" },
    { src = "https://github.com/lvim-tech/lvim-ansi" },
})
require("lvim-ansi").setup({})
```

lvim-pack installs the required plugins by itself (from `lua/lvim-ansi/pack.lua`); with any other manager list them as above.

`setup()` is optional. `attach()` and `colorize()` both work without it — which is what
lets `lvim-zcopy` hand nvim a one-line `-c` and get colours.

## Setup

The full default configuration — every option at its default value:

```lua
require("lvim-ansi").setup({
    -- Above this many ranges the buffer is painted by a decoration provider instead of
    -- real extmarks: only the visible lines are marked, re-marked on each redraw. The
    -- work then scales with the window, not with the file.
    eager_limit = 20000,
    -- Highlight groups are a finite global resource (nvim runs out at ~19,600, shared
    -- with the colorscheme's). One group per distinct appearance is normally a few
    -- hundred, but a truecolour gradient has one per character. Past this many, further
    -- appearances are approximated onto the 256-colour palette instead of refused.
    max_groups = 8192,
    priority = 100, -- above syntax/treesitter, below cursor & selection overlays
    notify = true, -- report an unreadable or malformed sidecar
    buffer = {
        manage = true, -- attach() makes the buffer a dump: nofile, noswap, nomodifiable
        bufhidden = "wipe",
    },
    strip = {
        -- Trailing lines that paint nothing are a dump's dead space. Right for a dump,
        -- wrong for a buffer you own, so the colorizer does not do it by default.
        trim_trailing_blank = false,
    },
    -- Nothing attaches itself: colorizing rewrites the buffer text.
    auto = {
        enabled = false,
        patterns = { "*.ansi" },
    },
})
```

## Usage

### From lvim-zcopy

Nothing to do. [`lvim-zcopy`](https://github.com/lvim-tech/lvim-zcopy)'s `o` key writes
the plain text and the sidecar, and opens nvim with:

```sh
nvim /tmp/lvim-zcopy-plain-<pid>.txt \
  -c "lua local ok, m = pcall(require, 'lvim-ansi') if ok then m.attach(0, '/tmp/lvim-zcopy-plain-<pid>.spans') end"
```

The `pcall` is the point: without this plugin installed, `o` still opens the dump, just
without the colours.

### Any buffer with raw escapes

```vim
:LvimAnsi colorize
```

The escapes come out of the text and the colours go on. It is a real, undoable edit —
`u` puts the escapes back.

## API

```lua
local ansi = require("lvim-ansi")

ansi.setup(opts) -- merge opts into the live config (optional, idempotent)
ansi.attach(bufnr, path) -- read a .spans sidecar and paint the buffer
ansi.colorize(bufnr, opts) -- parse the buffer's own escapes, strip them, paint
ansi.detach(bufnr) -- remove every range (the text is not touched)
ansi.attached() -- what is painted where
```

`bufnr` is `0` or `nil` for the current buffer. `colorize` takes
`{ trim_trailing_blank = bool, manage = bool }`, both defaulting to the config.

## Command

```
:LvimAnsi                  " status: what is painted here, group count, termguicolors
:LvimAnsi colorize         " parse this buffer's own escapes
:LvimAnsi attach {file}    " paint from a .spans sidecar
:LvimAnsi detach           " remove the ranges
```

## The `.spans` format

The seam between the two projects. Text, one range per line, TAB-separated fields, LF
line endings:

```text
line<TAB>byte_start<TAB>byte_end<TAB>fg<TAB>bg<TAB>flags
```

| field                    | meaning                                                                     |
| ------------------------ | --------------------------------------------------------------------------- |
| `line`                   | line number, **0-based** — exactly what `nvim_buf_set_extmark` wants          |
| `byte_start`, `byte_end` | **byte** offsets into the UTF-8 line, 0-based, `end` exclusive                |
| `fg`, `bg`               | `-` = default · `iN` = palette index 0–255 · `#rrggbb` = truecolour           |
| `flags`                  | a subset of `biur` in that order (bold, italic, underline, reverse), or `-`   |

Rules: a range that is entirely default (`- - -`) is **not written**; ranges never
overlap and are sorted by `(line, byte_start)`; neighbouring characters with an
identical appearance are merged into one range.

```text
0	0	7	#cb4f4f	i236	b
0	7	40	i4	-	-
2	0	64	-	i236	-
```

**Bytes, not characters.** `nvim_buf_set_extmark` counts bytes. Cyrillic and Nerd Font
glyphs are 2–4 bytes each, so a character-counted offset both slides every colour after
the first such glyph and eventually lands *inside* a character, which nvim rejects
outright. The producer accumulates offsets with the encoded length of each character,
and measures them on the **cleaned** text — removing the escapes moves everything after
them.

## Colours

- **0–15** are not a fixed table. They come from `vim.g.terminal_color_0..15` (the
  colorscheme's own terminal palette); xterm's defaults are only the fallback for a
  theme that names none. These are re-derived on every `ColorScheme` and on
  `User LvimColorscheme` (lvim-colorscheme's variant / live-preview path), under the
  same group names, so nothing has to be repainted.
- **16–231** are the 6×6×6 cube: `n = i - 16`, channels `n//36`, `(n%36)//6`, `n%6`,
  each through `{0, 95, 135, 175, 215, 255}`.
- **232–255** are the grey ramp: `8 + (i - 232) * 10` on all three channels.
- **reverse** swaps foreground and background. The missing half comes from `Normal`,
  read rather than guessed; a transparent theme gets half a swap, which is the honest
  answer for a surface with no colour of its own.

## Highlights

Group names are derived from the appearance itself, so the same look asked for ten
thousand times is defined once: `LvimAnsi_f_<fg>_b_<bg>_<flags>`, where a default colour
is `d`, a palette index stays `i203`, a truecolour drops its `#`, and no attributes is
`n` — for example `LvimAnsi_f_cb4f4f_b_2b2b2b_bu`.

## Health

```vim
:checkhealth lvim-ansi
```

Reports `'termguicolors'` (the one that silently makes every colour wrong), how many of
the 16 terminal colours the colorscheme names, whether `Normal` has a background for
reverse to swap in, what is painted in which mode, and validates the live config.

## Scope

lvim-ansi paints ranges. It does not emulate a terminal: cursor positioning, scroll
regions and the rest of the escape vocabulary are skipped, not replayed, so a dump of a
full-screen TUI is read as the text stream it is rather than as a grid.

## License

BSD 3-Clause
