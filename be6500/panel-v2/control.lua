-- Never relay any raw API object fields other than the allowlisted scalar.
local ok, data = pcall(require("cjson").decode, io.read("*a"))
if not ok or type(data) ~= "table" then os.exit(1) end
if arg[1] == "mode" then
    local m = data.mode
    if m ~= "rule" and m ~= "direct" and m ~= "global" then os.exit(1) end
    print('{"mode":"' .. m .. '"}')
elseif arg[1] == "version" then
    local v = data.version
    if type(v) ~= "string" or #v > 128 or not v:match("^[a-zA-Z0-9][a-zA-Z0-9%._+%-]*$") then os.exit(1) end
    print('{"version":"' .. v .. '"}')
else
    os.exit(1)
end
