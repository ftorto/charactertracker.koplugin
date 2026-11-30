-- Compile AND execute every supplied plugin module with isolated KOReader stubs.
-- From repository root: lua5.1 tests/check_modules.lua charactertracker.koplugin/*.lua
package.path = "./tests/?.lua;./charactertracker.koplugin/?.lua;" .. package.path
require("support")
assert(arg and #arg > 0, "supply all plugin Lua paths (charactertracker.koplugin/*.lua)")
for _, path in ipairs(arg) do
    local chunk = assert(loadfile(path))
    assert(type(chunk()) == "table", "module must return a table: " .. path)
    print("LOAD " .. path)
end
print(string.format("%d modules compiled and loaded (%s)", #arg, jit and jit.version or _VERSION))
