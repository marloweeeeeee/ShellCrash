-- Selector-only adapter. Never print an unfiltered controller response.
local json = require("cjson")
local max_entries, max_name = 64, 256
local function fail() os.exit(1) end
local function valid(s)
    return type(s) == "string" and #s > 0 and #s <= max_name and
           s ~= "." and s ~= ".." and not s:find("%c")
end
local function esc(s)
    return (s:gsub("([^A-Za-z0-9%-._~])", function(c)
        return string.format("%%%02X", c:byte())
    end))
end
local function decode()
    local ok, v = pcall(json.decode, io.read("*a"))
    if not ok or type(v) ~= "table" then fail() end
    return v
end
local function contains(p, n)
    if type(p) ~= "table" or p.type ~= "Selector" or p.hidden or type(p.all) ~= "table" then return false end
    for _, v in ipairs(p.all) do if v == n then return true end end
    return false
end
local function read_state(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read(16385)
    f:close()
    if data == nil or #data > 16384 or data:sub(1, 4) ~= "SC1\n" then return nil end
    local map, count = {}, 0
    local rest = data:sub(5)
    if rest ~= "" and rest:sub(-1) ~= "\n" then return nil end
    for line in rest:gmatch("([^\n]*)\n") do
        local g, n = line:match("^([^\t]+)\t([^\t]+)$")
        if not valid(g) or not valid(n) or map[g] ~= nil then return nil end
        count = count + 1
        if count > max_entries then return nil end
        map[g] = n
    end
    return map
end
local function keys(map)
    local out = {}
    for k in pairs(map) do out[#out + 1] = k end
    table.sort(out)
    if #out > max_entries then fail() end
    return out
end
local function write_state(map)
    local lines = {"SC1\n"}
    for _, k in ipairs(keys(map)) do lines[#lines + 1] = k .. "\t" .. map[k] .. "\n" end
    local out = table.concat(lines)
    if #out > 16384 then fail() end
    io.write(out)
end
local op = arg[1]
if op == "capture" then
    local d = decode()
    if type(d.proxies) ~= "table" then fail() end
    local map = {}
    for g, p in pairs(d.proxies) do
        if valid(g) and type(p) == "table" and valid(p.now) and contains(p, p.now) then map[g] = p.now end
    end
    write_state(map)
elseif op == "validate" then
    if not read_state(arg[2]) then fail() end
elseif op == "plan" then
    local map, d = read_state(arg[2]), decode()
    if not map or type(d.proxies) ~= "table" then fail() end
    -- An older release may have saved a different choice. The managed
    -- startup gate has already selected and verified every pinned member.
    local dir = assert(arg[2]:match("^(.*)/groups%.v1$"))
    local f = io.open(dir.."/pins.v1", "rb")
    if f then
        local data = f:read(16385)
        f:close()
        if not data or #data > 16384 or data:sub(1,1) ~= "{" then fail() end
        for g,n in pairs(json.decode(data)) do
            if not valid(g) or not valid(n) then fail() end
            map[g] = n
        end
    end
    for _, g in ipairs(keys(map)) do
        local n = map[g]
        local p = d.proxies[g]
        if not contains(p, n) then
            print("skip\t" .. g .. "\t" .. n)
        elseif p.now == n then
            print("selected\t" .. g .. "\t" .. n)
        else
            print("change\t" .. g .. "\t" .. n)
        end
    end
elseif op == "request" then
    if not valid(arg[2]) or not valid(arg[3]) then fail() end
    print(esc(arg[2]))
    print(json.encode({name=arg[3]}))
elseif op == "check" then
    local p = decode()
    if not valid(arg[2]) or not contains(p, arg[2]) or p.now ~= arg[2] then fail() end
elseif op == "record" then
    if not valid(arg[3]) or not valid(arg[4]) then fail() end
    local map = read_state(arg[2]) or {}
    map[arg[3]] = arg[4]
    write_state(map)
else
    fail()
end
