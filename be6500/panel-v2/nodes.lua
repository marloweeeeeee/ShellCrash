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
    if not n or n ~= n or n <= 0 or n > 60000 or n % 1 ~= 0 then os.exit(1) end
    print(json.encode({delay=n}))
    return
end
if op == "snapshot" or op == "changes" then
    local current = json.decode(io.read("*a")).proxies
    local saved,pinned = {},{}
    if op=="changes" and arg[3] and arg[3]~="-" then
        local f=assert(io.open(arg[3],"rb"))
        pinned=json.decode(f:read(16385))
        f:close()
    end
    if op == "changes" then
        local file = assert(io.open(arg[2], "rb"))
        saved = json.decode(file:read("*a"))
        file:close()
    end
    local entries = {}
    for name,p in pairs(current) do
        if valid(name) and p.type == "Selector" and not p.hidden and type(p.all) == "table" then
            local wanted = saved[name]
            if op == "snapshot" then wanted = p.now end
            if valid(wanted) then
                for _,member in ipairs(p.all) do
                    if member == wanted then
                        if op == "snapshot" then
                            entries[#entries+1] = json.encode(name)..":"..json.encode(wanted)
                        elseif not pinned[name] and p.now ~= wanted then
                            entries[#entries+1] = escape(name).." "..json.encode({name=wanted})
                        end
                        break
                    end
                end
            end
        end
    end
    table.sort(entries)
    if op == "snapshot" then
        if #entries > 0 then print("{"..table.concat(entries,",").."}") end
    else
        print(table.concat(entries,"\n"))
    end
    return
end
local group, node = io.read("*l"), io.read("*l")
-- The standalone /proxies map can omit provider members. Do not use
-- presence in that map as a prerequisite for measuring a selector choice.
local sources = io.read("*l")
local proxies = json.decode(io.read("*a")).proxies
local owners, members = {}, {}
local function index(raw)
    local ok, data = pcall(json.decode, raw)
    if not ok or type(data) ~= "table" or type(data.providers) ~= "table" then return false end
    for name,p in pairs(data.providers) do
        if type(p) ~= "table" or (p.vehicleType ~= nil and type(p.vehicleType) ~= "string") then return false end
        if p.vehicleType ~= "Compatible" then
            if not valid(name) or type(p.proxies) ~= "table" then return false end
            for _,v in ipairs(p.proxies) do
                if type(v) ~= "table" then return false end
                if valid(v.name) then
                    if owners[v.name] ~= nil then
                        owners[v.name] = false
                    else
                        owners[v.name], members[v.name] = name, v
                    end
                end
            end
        end
    end
    return true
end
if op == "groups" or op == "measure" then
    if not index(sources) then
        if op == "measure" then os.exit(1) end
        owners, members = {}, {}
    end
end
local groups = {selector=true, urltest=true, fallback=true, loadbalance=true, relay=true}
local actions = {direct=true, reject=true, rejectdrop=true, compatible=true, pass=true, dns=true}
local function kind(name)
    if owners[name]==false then return "unknown" end
    local p = proxies[name] or members[name]
    if type(p) ~= "table" then return "unknown" end
    local t = type(p.type) == "string" and p.type:lower() or ""
    if type(p.all) == "table" or groups[t] then return "group" end
    if actions[t] then return "action" end
    if t == "" and not owners[name] then return "unknown" end
    return "node"
end
local list = {}
for name,p in pairs(proxies) do
    if (op == "groups" or name == group) and p.type == "Selector" and valid(name) and type(p.all)=="table" and not p.hidden then
        local choices, kinds = {}, {}
        for _,v in ipairs(p.all) do
            if valid(v) then
                if op == "groups" then
                    choices[#choices+1] = v
                    kinds[v] = kind(v)
                end
                if group == name and node == v then
                    if op == "select" then
                        print(escape(name))
                        print(json.encode({name=v}))
                    elseif op == "measure" then
                        if kind(v) ~= "node" or owners[v] == false then os.exit(1) end
                        if owners[v] then
                            print("providers/proxies/"..escape(owners[v]).."/"..escape(v).."/healthcheck")
                        else
                            print("proxies/"..escape(v).."/delay")
                        end
                    elseif op == "verify" and p.now == v then
                        print("ok")
                    else os.exit(1) end
                    return
                end
            end
        end
        if #choices > 0 then
            list[#list+1] = {name=name,now=p.now,choices=choices,kinds=kinds}
        end
    end
end
if op ~= "groups" then os.exit(1) end
-- Only rank existing selectors. No configuration text leaves the router.
-- Read the active runtime copy, never a staged upload or a retired slot.
local function groupOrder(path)
    local order={}
    local f=path and io.open(path,"rb")
    if not f then return order end
    local yaml=f:read(262145)
    f:close()
    if not yaml or #yaml>262144 then return order end
    local inside,indent,field,rank=false,nil,nil,0
    for line in yaml:gmatch("[^\r\n]+") do
        if line:match("^proxy%-groups:%s*$") or line:match("^proxy%-groups:%s*#") then
            inside=true
        elseif inside and not line:match("^%s*#") then
            if line:match("^[%w_%-]+:") then break end
            local pad,gap,rest=line:match("^( *)%-( +)(.*)$")
            if pad and (not indent or #pad==indent) then
                indent,field,rank=#pad,#pad+1+#gap,rank+1
                line=rest:gsub("^%{%s*","")
            elseif field and #line:match("^ *")==field then
                line=line:sub(field+1)
            else line="" end
            local value=line:match("^name%s*:%s*(.+)")
            if value then
                local name
                if value:sub(1,1)=='"' then
                    local ok,decoded=pcall(json.decode,value:match('^(".-")%s*[,}#]') or value)
                    if ok then name=decoded end
                elseif value:sub(1,1)=="'" then
                    name=value:match("^'(.-)'%s*[,}#]") or value:match("^'(.*)'%s*$")
                    if name then name=name:gsub("''","'") end
                else
                    name=value:gsub("%s+#.*$",""):gsub("%s+$","")
                    if not proxies[name] then name=name:match("^([^,}]+)") end
                end
                if valid(name) and not order[name] then order[name]=rank end
            end
        end
    end
    return order
end
local rank=groupOrder(arg[2])
table.sort(list,function(a,b)
    if a.name=="GLOBAL" or b.name=="GLOBAL" then return b.name=="GLOBAL" and a.name~="GLOBAL" end
    local i,j=rank[a.name] or math.huge,rank[b.name] or math.huge
    if i~=j then return i<j end
    return a.name<b.name
end)
print(#list == 0 and '{"groups":[]}' or json.encode({groups=list}))
