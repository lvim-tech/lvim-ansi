-- lvim-ansi test runner. No framework: a dependency for eight files of asserts is a worse
-- trade than twenty lines of harness.
--
--     nvim --headless -u NONE -l tests/run.lua
--
-- or, from the plugin root, `make test`.

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
package.path = table.concat({
    root .. "/lua/?.lua",
    root .. "/lua/?/init.lua",
    package.path,
}, ";")

local passed, failed = 0, 0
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
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        io.write("  ok   ", name, "\n")
    else
        failed = failed + 1
        io.write("  FAIL ", current, " / ", name, "\n       ", (tostring(err):gsub("\n", "\n       ")), "\n")
    end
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

for _, spec in ipairs({ "sgr_spec.lua", "spans_spec.lua", "render_spec.lua" }) do
    dofile(root .. "/tests/" .. spec)
end

io.write(("\n%d passed, %d failed\n"):format(passed, failed))
os.exit(failed > 0 and 1 or 0)
