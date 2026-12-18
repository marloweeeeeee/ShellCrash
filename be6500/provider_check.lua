-- Only require provider types declared in the active profile.
local payload = require("cjson").decode(io.read("*a"))
local found = false
for _, p in pairs(payload.providers) do
    if arg[1] == "rules" then
        if (tonumber(p.ruleCount) or 0) < 1 then os.exit(1) end
        found = true
    elseif p.vehicleType ~= "Compatible" then
        if type(p.proxies) ~= "table" or #p.proxies == 0 then os.exit(1) end
        found = true
    end
end
if not found then os.exit(1) end
