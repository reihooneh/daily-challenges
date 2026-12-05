-- Layerhop: steer a hot-air balloon by choosing its wind layers.
-- usage: lua layerhop.lua <command> FLIGHT_FILE [options]   (lua layerhop.lua help)
local dir = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
package.path = dir .. "/?.lua;" .. package.path

local cli = require("layerhop.cli")
local args = {}
for i = 1, #arg do args[i] = arg[i] end
local code = cli.main(args, print)
if code ~= 0 then os.exit(code) end
