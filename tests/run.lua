-- lvim-ansi test runner. No framework: a dependency for eight files of asserts is a worse
-- trade than twenty lines of harness.
--
--     nvim --headless -u NONE -l tests/run.lua
--
-- or, from the plugin root, `make test`.

-- A spec may open a store, write a cache or persist state. None of that may reach the real
-- editor's data, so `make test` redirects the XDG homes into a throwaway directory and this is
-- the guard that the redirection actually happened: refuse to run rather than write into
-- ~/.local/share/nvim. (This suite once wrote into the real store twice; a guard is cheaper than
-- remembering.)
local sandbox = vim.env.LVIM_TEST_HOME
local data_dir = vim.fn.stdpath("data")
if not sandbox or sandbox == "" or not vim.startswith(vim.fs.normalize(data_dir), vim.fs.normalize(sandbox)) then
    io.write(
        "refusing to run: the data directory is not a sandbox\n",
        "  stdpath('data') = ",
        data_dir,
        "\n  LVIM_TEST_HOME  = ",
        tostring(sandbox),
        "\nRun the suite through `make test`, which redirects the XDG homes.\n"
    )
    os.exit(2)
end

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
-- lvim-utils is a hard dependency: its sibling checkout ($LVIM_PLUGINS_DIR overrides the parent directory)
local plugins = vim.env.LVIM_PLUGINS_DIR or vim.fs.dirname(root)
vim.opt.runtimepath:append(plugins .. "/lvim-utils")
vim.opt.runtimepath:prepend(root)
package.path = table.concat({
    root .. "/lua/?.lua",
    root .. "/lua/?/init.lua",
    package.path,
}, ";")

local passed, failed, skipped = 0, 0, 0
---@type boolean  raised by skip() so the it() it was called from is not ALSO counted as a pass
local skipped_current = false
local current = "?"

---@type string  absolute path to tests/fixtures
_G.FIXTURES = root .. "/tests/fixtures"

--- Name the group the next tests belong to.
---@param name string
function _G.describe(name)
    current = name
    io.write("\n", name, "\n")
end

--- Run one test; a failure is reported and the run continues.
---@param name string
---@param fn   fun()
function _G.it(name, fn)
    skipped_current = false
    local ok, err = pcall(fn)
    if skipped_current then
        -- skip() has already reported this one, and a skip must never read as a pass: counting
        -- both left every total overstating what is known to work by the number of skips.
        return
    end
    if ok then
        passed = passed + 1
        io.write("  ok   ", name, "\n")
    else
        failed = failed + 1
        io.write("  FAIL ", current, " / ", name, "\n       ", (tostring(err):gsub("\n", "\n       ")), "\n")
    end
end

--- Say that a test could not be run here, and why. Counted apart from a pass: "the dependency
--- is missing" must never read as "the code works".
---@param name string
---@param why string
function _G.skip(name, why)
    skipped = skipped + 1
    skipped_current = true
    io.write("  skip ", name, " — ", why, "\n")
end

--- Assert deep equality, showing both sides when they differ.
---@param expected any
---@param got      any
---@param what?    string
function _G.eq(expected, got, what)
    if not vim.deep_equal(expected, got) then
        error(
            ("%sexpected %s\n     got %s"):format(
                what and (what .. ": ") or "",
                vim.inspect(expected),
                vim.inspect(got)
            ),
            2
        )
    end
end

--- Assert truthiness.
---@param value any
---@param what? string
function _G.truthy(value, what)
    if not value then
        error((what or "expected a truthy value") .. (", got " .. vim.inspect(value)), 2)
    end
end

--- Read a fixture whole, bytes as they are on disk.
---@param name string
---@return string
function _G.fixture(name)
    local fd = assert(io.open(_G.FIXTURES .. "/" .. name, "rb"), "missing fixture " .. name)
    local data = fd:read("*a")
    fd:close()
    return data
end

for _, spec in ipairs({ "baseline_spec.lua",
    "sgr_spec.lua", "spans_spec.lua", "render_spec.lua" }) do
    dofile(root .. "/tests/" .. spec)
end

io.write(("\n%d passed, %d failed, %d skipped\n"):format(passed, failed, skipped))
os.exit(failed > 0 and 1 or 0)
