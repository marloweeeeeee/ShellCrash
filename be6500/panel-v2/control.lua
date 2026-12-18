local json = require("cjson")
local action = arg[1]
local function fail() os.exit(1) end
local function valid_name(s)
    return type(s) == "string" and #s > 0 and #s <= 160
        and s ~= "." and s ~= ".." and not s:find("%c")
end
local function escape(s)
    return (s:gsub("([^a-zA-Z0-9%._~%-])", function(c)
        return string.format("%%%02X", c:byte())
    end))
end
local function array(v)
    return #v == 0 and "[]" or json.encode(v)
end

if action == "rules-report" then
    local report = {updated = {}, failed = {}, skipped = {}, uncertain = {}}
    local seen, limit = {}, 0
    for line in io.lines() do
        local status, encoded = line:match("^(%l+) ([a-zA-Z0-9._~%%%-]+)$")
        if not status or not report[status] then fail() end
        local name = encoded:gsub("%%([0-9A-F][0-9A-F])", function(part)
            return string.char(tonumber(part, 16))
        end)
        if not valid_name(name) or escape(name) ~= encoded or seen[name] then fail() end
        seen[name], limit = true, limit + 1
        if limit > 128 then fail() end
        table.insert(report[status], name)
    end
    print('{"updated":' .. array(report.updated) .. ',"failed":' .. array(report.failed)
        .. ',"skipped":' .. array(report.skipped) .. ',"uncertain":' .. array(report.uncertain) .. '}')
    return
end

-- Never relay an unfiltered controller response.
local ok, data = pcall(json.decode, io.read("*a"))
if not ok or type(data) ~= "table" then fail() end
if action == "mode" then
    local m = data.mode
    if m ~= "rule" and m ~= "direct" and m ~= "global" then fail() end
    print('{"mode":"' .. m .. '"}')
elseif action == "version" then
    local v = data.version
    if type(v) ~= "string" or #v > 128 or not v:match("^[a-zA-Z0-9][a-zA-Z0-9%._+%-]*$") then fail() end
    print('{"version":"' .. v .. '"}')
elseif action == "rules" or action == "rules-plan" then
    if type(data.providers) ~= "table" then fail() end
    local providers = {}
    for name, p in pairs(data.providers) do
        if not valid_name(name) or type(p) ~= "table" or p.name ~= name or p.type ~= "Rule" then fail() end
        local at, count = p.updatedAt, p.ruleCount
        if type(at) ~= "string" or #at > 48 or not at:match("^[0-9T:+.Z%-]+$")
            or type(count) ~= "number" or count < 0 or count > 2147483647 or count % 1 ~= 0 then fail() end
        table.insert(providers, {
            name = name, updatedAt = at, ruleCount = count,
            updatable = p.vehicleType == "HTTP" and p.format == "MrsRule"
        })
        if #providers > 128 then fail() end
    end
    table.sort(providers, function(a, b) return a.name < b.name end)
    if action == "rules" then
        print('{"rules":' .. array(providers) .. '}')
    else
        for _, p in ipairs(providers) do
            print((p.updatable and "yes" or "no") .. " " .. escape(p.name))
        end
    end
else
    fail()
end
