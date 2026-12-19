-- All inputs come from the managed CLI, never forward raw API objects.
local json=require("cjson")
local op,file,root=arg[1],arg[2],arg[3]
local function valid(s)
    return type(s)=="string" and #s>0 and #s<=256 and not s:find("%c") and s~="." and s~=".."
end
local function read(path,limit)
    local f=io.open(path,"rb")
    if not f then return end
    local v=f:read(limit+1)
    f:close()
    if v and #v<=limit then return v end
end
local function atomic(path,s)
    local tmp=path..".new"
    local f=assert(io.open(tmp,"wb"))
    assert(f:write(s))
    assert(f:close())
    assert(os.rename(tmp,path))
end
local function delayfile(n)
    if not valid(n) or #n>110 then return end
    return root.."/configs/.ms-"..n:gsub(".",function(c) return string.format("%02x",c:byte()) end)
end
if op=="cache" then
    local n=io.read("*l")
    local path=delayfile(n)
    local d=json.decode(io.read("*a")).delay
    if path and type(d)=="number" and d>0 and d<=60000 then
        local tmp=path.."."..assert(arg[5])
        atomic(tmp,json.encode({time=os.time(),delay=d,revision=arg[4]}))
        assert(os.rename(tmp,path))
    end
    return
end
if op=="info" then
    local pid=arg[4]
    local rss
    if pid and pid:match("^%d+$") then
        local status=read("/proc/"..pid.."/status",16384) or ""
        rss=tonumber(status:match("VmRSS:%s*(%d+)"))
    end
    local h=read(root.."/configs/.last-health",128) or ""
    local t,reason,outcome=h:match("^(%d+) (%a+) (%a+)")
    print(json.encode({rss=rss or json.null,time=tonumber(t),reason=reason,outcome=outcome}))
    return
end
local pins={}
if file~="-" then
    local raw=assert(read(file,16384))
    assert(raw:sub(1,1)=="{")
    pins=json.decode(raw)
    for g,n in pairs(pins) do assert(valid(g) and valid(n)) end
end
if op=="allow" then
    local g=io.read("*l")
    assert(valid(g) and not pins[g])
    return
end
if op=="mode" then assert(not next(pins));return end
if op=="overview" then
    local status=json.decode(io.read("*l"))
    local mode=json.decode(io.read("*l")).mode
    local inventory=json.decode(io.read("*a"))
    local list=inventory.groups
    status.unavailable=inventory.unavailable
    local started=tonumber((read(arg[5].."/crash_start_time",32)))
    -- Use the same slot snapshot as the status, including legacy one-line indexes.
    local revision=status.slot.."-"..(type(status.applied_at)=="number" and string.format("%.0f",status.applied_at) or "")
    local delays,seen={},{}
    for _,g in ipairs(list) do
        for n,k in pairs(g.kinds) do
            if k=="node" and not seen[n] then
                seen[n]=true
                local path=delayfile(n)
                local raw=path and read(path,512)
                if raw then
                    local ok,d=pcall(json.decode,raw)
                    if ok and type(d)=="table" and d.revision==revision and type(d.delay)=="number"
                        and type(d.time)=="number" then delays[n]={delay=d.delay,time=d.time} end
                end
            end
        end
    end
    status.mode=mode
    status.uptime=started and math.max(0,os.time()-started) or nil
    print('{"status":'..json.encode(status)..',"pins":'..json.encode(pins)..',"delays":'..
        json.encode(delays)..',"groups":'..(#list==0 and "[]" or json.encode(list))..'}')
    return
end
local group,node=io.read("*l"),io.read("*l")
local groups={}
for _,g in ipairs(json.decode(io.read("*a")).groups) do groups[g.name]=g end
local function physical(g,n)
    assert(g and g.kinds[n]=="node" and not groups[n])
    for _,v in ipairs(g.choices) do if v==n then return end end
    error("missing member")
end
if op=="plan" or op=="verify" then
    for name,n in pairs(pins) do
        local g=groups[name]
        physical(g,n)
        if g.now~=n then
            assert(op=="plan")
            local path=name:gsub("([^%w%-%._~])",function(c)return string.format("%%%02X",c:byte())end)
            print(path.." "..json.encode({name=n}))
        end
    end
    return
end
assert(valid(group) and valid(node))
if op=="pin" then
    physical(groups[group],node)
    assert(groups[group].now==node and not pins[group] and group~="GLOBAL")
    pins[group]=node
elseif op=="unpin" then
    assert(pins[group]==node)
    pins[group]=nil
else error("unknown operation") end
local out=json.encode(pins)
assert(#out<=16384)
print(out)
