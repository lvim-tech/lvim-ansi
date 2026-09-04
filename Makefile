.PHONY: test fmt

# The suite runs in a bare headless nvim: no config, no plugins, no framework.
test:
	nvim --headless -u NONE -l tests/run.lua

fmt:
	stylua lua tests
