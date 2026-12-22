-- Burstkin: water-main breaks that beget breaks.
-- usage: lua burstkin.lua <command> [NETWORK_FILE] [options]   (lua burstkin.lua help)
local dir = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
package.path = dir .. "/?.lua;" .. package.path

local cli = require("burstkin.cli")
local args = {}
for i = 1, #arg do args[i] = arg[i] end
local code = cli.main(args, print)
if code ~= 0 then os.exit(code) end
