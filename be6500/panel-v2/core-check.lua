-- Explicit, read-only core release check. No asset URL is extracted or emitted.
local json = require("cjson")
local function input()
    local raw = io.read(524289)
    if not raw or #raw > 524288 then return nil end
    local ok, data = pcall(json.decode, raw)
    if not ok or type(data) ~= "table" then return nil end
    return data
end
local function valid_version(s)
    return type(s) == "string" and #s >= 1 and #s <= 64 and
        s:match("^[A-Za-z0-9][A-Za-z0-9._+%-]*$") ~= nil
end
local function sha(s, full)
    if type(s) ~= "string" or not s:match("^[0-9a-f]+$") then return nil end
    if full then return #s == 40 and s or nil end
    return #s >= 7 and #s <= 40 and s or nil
end
local function stable(s)
    if not valid_version(s) then return nil end
    local a, b, c = s:match("^v?([0-9]+)%.([0-9]+)%.([0-9]+)$")
    if not a then return nil end
    for _, n in ipairs({a, b, c}) do
        if #n > 9 or (#n > 1 and n:sub(1, 1) == "0") then return nil end
    end
    return {tonumber(a), tonumber(b), tonumber(c)}
end
local function classify(s)
    if stable(s) then return "stable" end
    if valid_version(s) and s:lower():match("^alpha%-") then
        -- Official version strings normally include a git revision. A vendor
        -- build's date label is not a commit and must never be compared as one.
        local lower = s:lower()
        local suffix = lower:match("^alpha%-([0-9a-f]+)$")
        if suffix and suffix:match("^20[0-9][0-9][0-9][0-9][0-9][0-9]$") then suffix = nil end
        return "alpha", sha(suffix, false)
    end
    return "unknown"
end
local function report(current, channel, official, status)
    -- The CGI filters this compact, fixed-order result. All emitted values
    -- are enums or the individually validated version strings, never body fields.
    print(string.format('{"current":%s,"channel":%s,"official":%s,"status":%s}',
        json.encode(current or ""), json.encode(channel),
        json.encode(official or json.null), json.encode(status)))
end
local function compare_numbers(a, b)
    for i = 1, 3 do if a[i] ~= b[i] then return a[i] < b[i] and -1 or 1 end end
    return 0
end
local function starts_with(s, p)
    return type(p) == "string" and s:sub(1, #p) == p
end
local function integer(v)
    return type(v) == "number" and v >= 0 and v <= 100000000 and v == math.floor(v)
end

local op = arg[1]
if op == "identify" then
    local data = input()
    local v = data and data.version
    if not valid_version(v) then os.exit(1) end
    local channel, rev = classify(v)
    print(v, channel, rev or "-")
    os.exit(0)
elseif op == "alpha-tag" then
    local data = input()
    if not data or data.ref ~= "refs/tags/Prerelease-Alpha" or
        type(data.object) ~= "table" or data.object.type ~= "commit" or
        not sha(data.object.sha, true) then os.exit(1) end
    print(data.object.sha)
    os.exit(0)
end

local current = valid_version(arg[2]) and arg[2] or ""
local channel, rev = classify(current)
if op == "current-unavailable" then
    report("", "unknown", nil, "unavailable")
elseif op == "unavailable" then
    report(current, channel, nil, channel == "unknown" and "unrecognized" or "unavailable")
elseif op == "stable" and channel == "stable" then
    local data = input()
    local tag = data and data.tag_name
    local official = data and data.draft == false and data.prerelease == false and
        type(tag) == "string" and tag:sub(1, 1) == "v" and stable(tag)
    if not official then report(current, channel, nil, "unavailable") else
        local direction = compare_numbers(stable(current), official)
        report(current, channel, tag, direction < 0 and "update_available" or
            direction == 0 and "up_to_date" or "ahead")
    end
elseif op == "alpha" and channel == "alpha" then
    local head = sha(arg[3], true)
    if not head then os.exit(1) end
    local official = "alpha-" .. head:sub(1, 7)
    local status = "alpha_different"
    if rev and starts_with(head, rev) then status = "up_to_date"
    elseif rev then
        local data = input()
        if data and type(data.base_commit) == "table" and type(data.merge_base_commit) == "table" then
            local base, merge = sha(data.base_commit.sha, true), sha(data.merge_base_commit.sha, true)
            if base and merge and starts_with(base, rev) and base ~= head and
                integer(data.ahead_by) and integer(data.behind_by) then
                if data.status == "ahead" and merge == base and data.ahead_by > 0 and data.behind_by == 0 then
                    status = "update_available"
                elseif data.status == "behind" and merge == head and data.ahead_by == 0 and data.behind_by > 0 then
                    status = "ahead"
                end
            end
        end
    end
    report(current, channel, official, status)
else
    os.exit(2)
end
