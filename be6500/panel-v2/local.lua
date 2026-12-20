-- Only block YAML with one plain fleet mapping. Never decode arbitrary YAML
-- into shell variables. Mihomo remains the authoritative syntax validator.
local json=require("cjson")
local op=arg[1]
local function read(path,limit)
    local f=assert(io.open(path,"rb"))
    local t=f:read(limit+1)
    f:close()
    assert(t and #t<=limit and not t:find("%z"))
    return t
end
local function write(path,t)
    local f=assert(io.open(path,"wb"))
    assert(f:write(t));assert(f:close())
end
if op=="receive" then
    local n=assert(tonumber(arg[3]))
    assert(n>0 and n<=262144)
    local t=assert(io.read(n))
    assert(#t==n and not t:find("%z"))
    write(arg[2],t)
    return
end
if op=="fleet" then
    local f=json.decode(io.read("*a"))
    assert(f.name=="fleet" and type(f.proxies)=="table" and #f.proxies>0)
    local names={}
    for _,p in ipairs(f.proxies) do
        assert(type(p.name)=="string" and not names[p.name])
        names[p.name]=true
    end
    local stamp=type(f.updatedAt)=="string" and f.updatedAt or ""
    if not stamp:match("^%d%d%d%d%-%d%d%-%d%dT[%d:%.%+%-Z]+$") or #stamp>48 then stamp="" end
    print(json.encode({count=#f.proxies,updatedAt=stamp}))
    return
end
local marker="__FLEET_URL__"
local keymark="__CONTROLLER_SECRET__"
local function urlok(s)
    assert(#s<=4095 and s:match("^https://[%w%.%-]+:?%d*/[^%s]+$"))
    assert(not s:find([=[[%c"'\#]]=]) and not s:find(marker,1,true) and not s:find(keymark,1,true))
    return s
end
local function scalar(s)
    local a,b,c=s:match('^(%s*["\']?)([^%s"\']*)(.*)$')
    local q=a:match('["\']$')
    if q then assert(c:sub(1,1)==q); c=c:sub(2) end
    assert(c:match("^%s*$") or c:match("^%s+#"))
    return b
end
local function once(s,token,value)
    local i,j=s:find(token,1,true)
    assert(i and not s:find(token,j+1,true))
    return s:sub(1,i-1)..value..s:sub(j+1)
end
local function parse(t,split)
    assert(#t<=262144 and not t:find("[\001-\008\011\012\014-\031]"))
    local section,depth,inside,child,link,key,kind
    local blocks={}
    local out={}
    for raw in (t.."\n"):gmatch("([^\n]*)\n") do
        local line=raw:gsub("\r$","")
        assert(not line:find("\r"))
        if not line:match("^%s*$") and not line:match("^%s*#") then
            assert(not line:match("^ *\t"))
            local indent=#line:match("^ *")
            local k,v=line:match("^ *([%w_%-]+):(.*)$")
            if indent==0 and not line:match("^%- ") then
                assert(k and not blocks[k])
                section=k
                blocks[k]={}
            end
            assert(section)
            if section=="proxy-providers" and indent>0 then
                depth=depth or indent
                if indent==depth then
                    assert(k and k=="fleet" and not inside and (v:match("^%s*$") or v:match("^%s*#")))
                    inside=true
                else
                    child=child or indent
                    assert(indent>=child)
                    if indent==child then
                        assert(k)
                        if k=="url" then
                            assert(not link)
                            link=scalar(v)
                            if split then
                                urlok(link)
                                raw=once(raw,link,marker)
                            else assert(link==marker) end
                        elseif k=="type" then assert(not kind);kind=scalar(v) end
                    end
                end
            elseif section=="secret" and indent==0 then
                key=scalar(v)
                if key~="" then
                    if split then
                        assert(key:match("^[%w%._~%+/%-=]+$"))
                        raw=once(raw:sub(8),key,keymark)
                        raw="secret:"..raw
                    else assert(key==keymark) end
                end
            end
            table.insert(blocks[section],raw)
        end
        out[#out+1]=raw
    end
    assert(link and kind=="http" and blocks.rules and blocks["proxy-groups"])
    for name,lines in pairs(blocks) do blocks[name]=table.concat(lines,"\n") end
    return table.concat(out,"\n"),link,key,blocks
end
local source=read(arg[2],262144)
if op=="split" or op=="migrate" then
    local original,oldurl,key=parse(source,true)
    if op=="split" then write(arg[3],oldurl.."\n")
    else
        assert(#arg[4]==64 and arg[4]:match("^%x+$"))
        write(arg[3],json.encode({secret=key or "",cache=arg[4]}))
    end
    return
end
local meta=json.decode(read(op=="render" and arg[7] or arg[5],262144))
local key=meta.secret
assert(type(key)=="string" and key:match("^[%w%._~%+/%-=]*$"))
assert(type(meta.cache)=="string" and #meta.cache==64 and meta.cache:match("^%x+$"))
local _,_,_,base=parse(source,false)
local function render(t,url)
    local s=once(t,marker,urlok(url))
    if key and key~="" then s=once(s,keymark,key) end
    return s
end
local template=read(arg[3],262144)
local url=urlok(assert(read(arg[4],4096):match("^([^\n]+)\n$")))
local _,_,_,blocks=parse(template,false)
-- Freeze privileged sections to their reviewed migration values. Reject
-- aliases, alternate keys and new control surfaces in replacement files.
local editable={rules=true,["proxy-groups"]=true,sniffer=true,dns=true,["rule-providers"]=true,["log-level"]=true,["tcp-concurrent"]=true,["unified-delay"]=true,["geodata-mode"]=true}
for name,v in pairs(base) do
    if not editable[name] then assert(blocks[name]==v) end
end
for name,v in pairs(blocks) do
    if not editable[name] then assert(base[name]==v)
    elseif v~=base[name] then
        assert(not v:match("[ %[][%&%*!][%w_]") and not v:find("<<:",1,true))
    end
end
-- Keep the reviewed TV rule and all higher-priority rules in place.
local function prefix(v)
    local last
    for line in (v.."\n"):gmatch("([^\n]*)\n") do
        if not line:match("^%s*#") and line:find("192.168.31.208",1,true) then
            last=assert(v:find(line,1,true))+#line-1
        end
    end
    return last and v:sub(1,last)
end
local tv=prefix(base.rules)
if tv then assert(prefix(blocks.rules)==tv) end
for _,domain in ipairs({"www.caltech.edu","+.googlevideo.com"}) do
    if (base.sniffer or ""):find(domain,1,true) then
        assert((blocks.sniffer or ""):find(domain,1,true))
    end
end
if blocks["rule-providers"] and blocks["rule-providers"]~=base["rule-providers"] then
    local used={}
    for l in blocks["rule-providers"]:gmatch("[^\n]+") do
        local k,v=l:match("^ +([%w_.%-]+):%s*(.*)$")
        if k=="path" then
            local path=scalar(v)
            assert(path:match("^%./ruleset/[%w_%-][%w_.%-]*$") and not used[path])
            used[path]=true
        elseif k=="url" then urlok(scalar(v))
        elseif k=="type" then assert(scalar(v)=="http")
        elseif k then assert(v=="" or v:match("^#") or k=="behavior" or k=="format" or k=="interval" or k=="proxy")
        else assert(l:match("^rule%-providers:%s*$") or l:match("^%s*#") or l:match("^%s*$")) end
    end
end
if blocks.dns~=base.dns then
    local function listen(v) return v and v:match("\n +listen:([^\n]*)") end
    assert(listen(base.dns) and listen(blocks.dns)==listen(base.dns))
end
if op=="export" then
    assert(not template:find(url,1,true))
    assert(not (key and #key>0 and template:gsub(keymark,""):find(key,1,true)))
    assert((not blocks.proxies or blocks.proxies:match("^proxies:%s*%[%]%s*$")) and not blocks.authentication and not blocks["private-key"])
    for l in template:gmatch("[^\r\n]+") do
        local low=l:lower()
        assert(not low:match("^%s*password:") and not low:match("authorization:")
            and not low:match("^%s*header:") and not low:match("https?://[^%s/]+@")
            and not low:match("[?&]token=") and not low:find("private key",1,true))
    end
    print(json.encode({template=template}))
elseif op=="render" then
    local yaml=render(template,url)
    assert(#yaml<=262144)
    -- Different feeds must never reuse each other's warm cache. Keep the
    -- original path for the migrated feed, including on a failed replacement.
    if arg[6]~=meta.cache then
        local hash=assert(arg[6])
        assert(#hash==64 and hash:match("^%x+$"))
        local inside,fleet,path=false,false,false
        yaml=yaml:gsub("[^\n]+",function(line)
            if line:match("^[%w_-]+:") then inside=line:match("^proxy%-providers:");fleet=false end
            if inside and line:match("^ +fleet:") then fleet=true end
            if fleet and line:match("^ +path:") then
                assert(not path)
                path=true
                return line:match("^ +").."path: ./providers/fleet-"..hash..".yaml"
            end
            return line
        end)
        -- Without an explicit path Mihomo derives one from the URL.
    end
    write(arg[5],yaml)
else error("unknown action") end
