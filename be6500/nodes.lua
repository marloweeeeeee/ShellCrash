-- No raw controller response, URLs or authentication material reach the browser.
local json = require("cjson")
local op = arg[1]
local function valid(s)
    return type(s) == "string" and #s > 0 and #s <= 1024 and
           s ~= "." and s ~= ".." and not s:find("%c")
end
local function escape(s)
    return (s:gsub("([^%w%-%._~])", function(c) return string.format("%%%02X", c:byte()) end))
end
if op == "delay" then
    local n = tonumber(json.decode(io.read("*a")).delay)
    if not n or n <= 0 or n > 60000 then os.exit(1) end
    print(json.encode({delay=n}))
    return
end
local group, node = io.read("*l"), io.read("*l")
local data = json.decode(io.read("*a"))
if op == "provider" then
    -- The selector was checked before probing. Never guess between duplicate names.
    if not valid(node) then os.exit(1) end
    local owner
    for name,p in pairs(data.providers) do
        if p.vehicleType ~= "Compatible" and type(p.proxies) == "table" then
            for _,proxy in ipairs(p.proxies) do
                if proxy.name == node then
                    if owner or not valid(name) then os.exit(1) end
                    owner = name
                    break
                end
            end
        end
    end
    if not owner then os.exit(1) end
    print(escape(owner).."/"..escape(node))
    return
end
local proxies = data.proxies
local list = {}
for name,p in pairs(proxies) do
    if p.type == "Selector" and valid(name) and type(p.all)=="table" and not p.hidden then
        local choices = {}
        for _,v in ipairs(p.all) do
            if valid(v) then
                choices[#choices+1] = v
                if group == name and node == v then
                    if op == "select" then
                        print(escape(name))
                        print(json.encode({name=v}))
                    elseif op == "measure" then
                        print(escape(v))
                    elseif op == "verify" and p.now == v then
                        print("ok")
                    else os.exit(1) end
                    return
                end
            end
        end
        if #choices > 0 then
            list[#list+1] = {name=name,now=p.now,choices=choices}
        end
    end
end
if op ~= "groups" then os.exit(1) end
table.sort(list,function(a,b)
    if a.name == "GLOBAL" then return false end
    return b.name == "GLOBAL" or a.name < b.name
end)
print(#list == 0 and '{"groups":[]}' or json.encode({groups=list}))
