globals = {
    "vim",
}

-- The test runner injects its harness as globals (tests/run.lua); the specs read them.
files["tests/*.lua"] = {
    globals = { "describe", "it", "eq", "truthy", "fixture", "FIXTURES" },
}
