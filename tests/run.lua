-- Run from the repository root: lua5.1 tests/run.lua [model|storage|series|actions|ui|page_links]
package.path = "./tests/?.lua;./charactertracker.koplugin/?.lua;" .. package.path
local support = require("support")
local suites = { "model", "storage", "series", "actions", "ui", "page_links" }
local selected = arg and arg[1]
local found = not selected
for _, suite in ipairs(suites) do
    if not selected or selected == suite then
        found = true
        require(suite .. "_spec")
    end
end
assert(found, "Unknown test suite: " .. tostring(selected))
local passed, failed = support.run()
print(string.format("%d passed, %d failed (%s)", passed, failed, jit and jit.version or _VERSION))
if failed > 0 then os.exit(1) end
