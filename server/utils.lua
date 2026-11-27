Utils = {}
Crypto = {}

local RES = GetCurrentResourceName()

-- Crypto wrappers (implemented in server/crypto.js) -------------------------

--- Hash a password with scrypt.
function Crypto.hashPassword(pw) return exports[RES]:hashPassword(pw) end
--- Constant-time password verification.
function Crypto.verifyPassword(pw, stored) return exports[RES]:verifyPassword(pw, stored) end
--- Random URL-safe token.
function Crypto.randomToken(bytes) return exports[RES]:randomToken(bytes or 32) end
--- Random readable password.
function Crypto.randomPassword(len) return exports[RES]:randomPassword(len or 16) end
--- SHA-256 hex digest.
function Crypto.sha256(s) return exports[RES]:sha256(s) end

-- General helpers -----------------------------------------------------------

--- Print a debug line when Config.Debug is on.
function Utils.debug(...)
    if Config.Debug then print('^3[BladeHQ:debug]^7', ...) end
end

--- Print an info line.
function Utils.info(msg)
    print(('^2[BladeHQ]^7 %s'):format(msg))
end

--- Trim whitespace from both ends of a string.
function Utils.trim(s)
    return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

--- Return the IP in the form that is safe to store (salted hash in privacy mode).
function Utils.storeIp(ip)
    ip = tostring(ip or 'unknown')
    if Config.PrivacyMode then
        return Crypto.sha256(Config.IpHashSalt .. ip)
    end
    return ip
end

--- Decode a percent-encoded URL component.
function Utils.urlDecode(s)
    s = tostring(s):gsub('+', ' ')
    return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end

--- Parse a query string ("a=1&b=2") into a table.
function Utils.parseQuery(qs)
    local out = {}
    if not qs or qs == '' then return out end
    for pair in qs:gmatch('[^&]+') do
        local k, v = pair:match('^([^=]*)=?(.*)$')
        if k and k ~= '' then out[Utils.urlDecode(k)] = Utils.urlDecode(v) end
    end
    return out
end

--- Clamp a value to an integer range, falling back to default when not numeric.
function Utils.clampInt(v, min, max, default)
    v = tonumber(v)
    if not v then return default end
    v = math.floor(v)
    if v < min then return min end
    if v > max then return max end
    return v
end

--- True when the list contains the value.
function Utils.contains(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then return true end
    end
    return false
end

-- Qbox helpers ----------------------------------------------------------------

--- Return the loaded Qbox player object for a source, or nil.
function Utils.getPlayer(src)
    local ok, player = pcall(function() return exports.qbx_core:GetPlayer(tonumber(src)) end)
    if ok then return player end
    return nil
end

--- Return { citizenid, license, name, player } for a source with a loaded character, or nil.
function Utils.getCharacter(src)
    local player = Utils.getPlayer(src)
    if not player or not player.PlayerData then return nil end
    local pd = player.PlayerData
    return { citizenid = pd.citizenid, license = pd.license, name = GetPlayerName(src), player = player }
end

--- Collect identifiers of a source (license, discord, steam, ...). The IP is stored hashed.
function Utils.identifiers(src)
    local out = {}
    for _, id in ipairs(GetPlayerIdentifiers(src)) do
        local kind, value = id:match('^(%w+):(.+)$')
        if kind and kind ~= 'ip' then out[kind] = value end
    end
    local endpoint = GetPlayerEndpoint(src)
    if endpoint then out.iphash = Utils.storeIp(endpoint) end
    return out
end

--- Coordinates of a player's ped as a "x,y,z" string, or nil when not available.
function Utils.coordString(src)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return nil end
    local c = GetEntityCoords(ped)
    return ('%.1f,%.1f,%.1f'):format(c.x, c.y, c.z)
end

-- Batched inserts ----------------------------------------------------------------
-- Rows are queued in memory and written with one multi-row INSERT every few seconds.
-- Column kinds: 'text' (nil -> NULL), 'num' (nil -> 0), 'ts' (unix time -> TIMESTAMP).

Batch = { list = {} }
local KIND_EXPR = { text = "NULLIF(?, '')", num = '?', ts = 'FROM_UNIXTIME(?)' }

--- Create a batch writer for a table. columns = { { 'name', 'kind' }, ... }
function Batch.new(tbl, columns)
    local b = { tbl = tbl, cols = columns, rows = {} }
    Batch.list[#Batch.list + 1] = b
    return b
end

--- Queue one row (values keyed by column name).
function Batch.add(b, values)
    local row = {}
    for i, c in ipairs(b.cols) do
        local v = values[c[1]]
        if v == nil then
            if c[2] == 'num' then v = 0 elseif c[2] == 'ts' then v = os.time() else v = '' end
        elseif type(v) == 'boolean' then
            v = v and 1 or 0
        end
        row[i] = v
    end
    b.rows[#b.rows + 1] = row
    if #b.rows >= 200 then Batch.flush(b) end
end

--- Write queued rows. When `wait` is true the call blocks until the DB confirms (used on stop).
function Batch.flush(b, wait)
    if #b.rows == 0 then return end
    local rows = b.rows
    b.rows = {}

    local names, exprs = {}, {}
    for i, c in ipairs(b.cols) do
        names[i] = '`' .. c[1] .. '`'
        exprs[i] = KIND_EXPR[c[2]]
    end
    local rowSql = '(' .. table.concat(exprs, ',') .. ')'

    for start = 1, #rows, 100 do
        local params, places = {}, {}
        for r = start, math.min(start + 99, #rows) do
            places[#places + 1] = rowSql
            for _, v in ipairs(rows[r]) do params[#params + 1] = v end
        end
        local sql = ('INSERT INTO `%s` (%s) VALUES %s'):format(b.tbl, table.concat(names, ','), table.concat(places, ','))
        if wait then MySQL.insert.await(sql, params) else MySQL.insert(sql, params) end
    end
end

--- Flush every batch.
function Batch.flushAll(wait)
    for _, b in ipairs(Batch.list) do Batch.flush(b, wait) end
end

CreateThread(function()
    while true do
        Wait(3000)
        Batch.flushAll(false)
    end
end)

AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then Batch.flushAll(true) end
end)

-- Flags ------------------------------------------------------------------------------
-- Soft flags for staff review (adminpanel_flags). A cooldown stops the same flag spamming.

Flags = { last = {} }

--- Record a flag. webhook is the Config.Discord.Webhooks key to notify ('flags' by default).
function Flags.add(citizenid, ftype, severity, details, webhook, cooldownSec)
    local key = tostring(citizenid) .. ':' .. ftype
    local now = os.time()
    if Flags.last[key] and now - Flags.last[key] < (cooldownSec or 60) then return end
    Flags.last[key] = now

    MySQL.insert('INSERT INTO adminpanel_flags (citizenid, type, severity, details) VALUES (?, ?, ?, ?)',
        { citizenid, ftype, severity or 1, json.encode(details or {}) })

    local fields = { { name = 'Citizen', value = tostring(citizenid), inline = true } }
    for k, v in pairs(details or {}) do
        fields[#fields + 1] = { name = tostring(k), value = tostring(v), inline = true }
    end
    Discord.send(webhook or 'flags', 'Flag: ' .. ftype, fields, 15105570)
    Feed.push('flag', ('%s flagged: %s'):format(tostring(citizenid), ftype), { citizenid = citizenid })
end

-- TOTP wrappers (implemented in server/crypto.js) ---------------------------------
function Crypto.totpSecret() return exports[RES]:totpSecret() end
--- Returns the matched time-step counter, or -1 when the code is wrong.
function Crypto.totpVerify(secret, code) return exports[RES]:totpVerify(secret, code) end

-- Query helpers --------------------------------------------------------------------

--- Safe JSON decode: returns fallback instead of raising.
function Utils.decode(str, fallback)
    if type(str) ~= 'string' or str == '' then return fallback end
    local ok, value = pcall(json.decode, str)
    if ok and value ~= nil then return value end
    return fallback
end

--- Escape LIKE wildcards in user input and wrap with %.
function Utils.like(q)
    q = tostring(q or ''):sub(1, 100):gsub('[\\%%_]', '\\%0')
    return '%' .. q .. '%'
end

--- Build "?,?,?" for an IN() list of n values.
function Utils.placeholders(n)
    local t = {}
    for i = 1, n do t[i] = '?' end
    return table.concat(t, ',')
end

--- Parse paging/sorting input. sortMap = { key = 'sql column' } (whitelist, never user text).
function Utils.paging(query, sortMap, defaultSort)
    local page = Utils.clampInt(query.page, 1, 100000, 1)
    local limit = Utils.clampInt(query.limit, 1, 100, 25)
    local col = sortMap[query.sort or ''] or sortMap[defaultSort]
    local dir = (query.dir == 'asc') and 'ASC' or 'DESC'
    return { page = page, limit = limit, offset = (page - 1) * limit, order = col .. ' ' .. dir }
end

--- Validate a YYYY-MM-DD date string; returns it or nil.
function Utils.date(s)
    if type(s) == 'string' and s:match('^%d%d%d%d%-%d%d%-%d%d$') then return s end
    return nil
end

--- Validate an identifier such as a citizenid or license (letters, digits, : _ -).
function Utils.ident(s, maxLen)
    if type(s) ~= 'string' or #s < 1 or #s > (maxLen or 80) then return nil end
    if not s:match('^[%w:_%-]+$') then return nil end
    return s
end

--- Character display name from a charinfo JSON string.
function Utils.charName(charinfo)
    local ci = Utils.decode(charinfo, {})
    local name = ((ci.firstname or '') .. ' ' .. (ci.lastname or '')):gsub('^%s+', ''):gsub('%s+$', '')
    if name == '' then return nil end
    return name
end

--- Map citizenid -> "First Last" for a list of citizenids.
function Utils.charNames(list)
    local out, seen, unique = {}, {}, {}
    for _, cid in ipairs(list) do
        if cid and cid ~= '' and not seen[cid] then seen[cid] = true; unique[#unique + 1] = cid end
    end
    if #unique == 0 then return out end
    local rows = MySQL.query.await(('SELECT citizenid, charinfo FROM players WHERE citizenid IN (%s)')
        :format(Utils.placeholders(#unique)), unique) or {}
    for _, r in ipairs(rows) do out[r.citizenid] = Utils.charName(r.charinfo) end
    return out
end

--- Find the online player (qbx player object) for a citizenid, or nil.
function Utils.onlineByCitizenId(citizenid)
    local ok, player = pcall(function() return exports.qbx_core:GetPlayerByCitizenId(citizenid) end)
    if ok and player and player.PlayerData and player.PlayerData.source then return player end
    return nil
end

--- Return the ox_inventory item definitions table (cached for 5 minutes).
local itemCache, itemCacheAt = nil, 0
function Utils.items()
    if itemCache and os.time() - itemCacheAt < 300 then return itemCache end
    local ok, items = pcall(function() return exports.ox_inventory:Items() end)
    if ok and type(items) == 'table' then
        itemCache, itemCacheAt = items, os.time()
    end
    return itemCache or {}
end

-- Live feed (in-memory ring buffer) -----------------------------------------------------

Feed = { list = {}, nextId = 1 }

--- Push an event to the live feed. kind: join, leave, kill, admin, flag, chat, report.
function Feed.push(kind, text, extra)
    local entry = { id = Feed.nextId, t = os.time(), kind = kind, text = tostring(text):sub(1, 300), extra = extra }
    Feed.nextId = Feed.nextId + 1
    Feed.list[#Feed.list + 1] = entry
    if #Feed.list > 200 then table.remove(Feed.list, 1) end
end

--- Entries newer than sinceId (optionally filtered by kind).
function Feed.since(sinceId)
    local out = {}
    for _, e in ipairs(Feed.list) do
        if e.id > sinceId then out[#out + 1] = e end
    end
    return out
end

-- Audit log ---------------------------------------------------------------------------------

Audit = {}

--- Write an admin action to adminpanel_admin_logs, the live feed and Discord.
---@param staff table|nil  session row (staff_id, username)
---@param action string
---@param target table|nil { citizenid, license }
---@param details table|nil
---@param ip string|nil raw IP (stored via Utils.storeIp)
---@return number the inserted row's id (awaited: callers that need to update the row later, like
---  closing out a watch session, can rely on it being committed; this is audit logging, not a hot path)
function Audit.log(staff, action, target, details, ip)
    target = target or {}
    local id = MySQL.insert.await([[
        INSERT INTO adminpanel_admin_logs (staff_id, staff_name, action, target_cid, target_license, details, ip)
        VALUES (?, ?, ?, ?, ?, ?, ?)
    ]], { staff and staff.staff_id or nil, staff and staff.username or 'system', action:sub(1, 64),
        target.citizenid, target.license, json.encode(details or {}), ip and Utils.storeIp(ip) or nil })

    local who = staff and staff.username or 'system'
    Feed.push('admin', ('%s: %s %s'):format(who, action, target.citizenid or ''), { target = target.citizenid })

    local fields = {
        { name = 'Staff', value = who, inline = true },
        { name = 'Action', value = action, inline = true },
        { name = 'Target', value = target.citizenid or target.license or '-', inline = true },
    }
    for k, v in pairs(details or {}) do
        if type(v) ~= 'table' then fields[#fields + 1] = { name = tostring(k), value = tostring(v), inline = true } end
    end
    local kind = (action == 'ban' or action == 'unban') and 'bans' or 'admin'
    Discord.send(kind, 'Panel action: ' .. action, fields, kind == 'bans' and 15158332 or 3447003)
    return id
end

-- Online players ------------------------------------------------------------------------------

--- List of online characters: { source, citizenid, license, name, charname, job, jobLabel, gang }.
function Utils.onlinePlayers()
    local out = {}
    local ok, players = pcall(function() return exports.qbx_core:GetQBPlayers() end)
    if not ok or type(players) ~= 'table' then return out end
    for src, player in pairs(players) do
        local pd = player.PlayerData
        if pd and pd.citizenid then
            local ci = pd.charinfo or {}
            out[#out + 1] = {
                source = tonumber(src),
                citizenid = pd.citizenid,
                license = pd.license,
                name = GetPlayerName(src) or '?',
                charname = ((ci.firstname or '') .. ' ' .. (ci.lastname or '')),
                job = pd.job and pd.job.name or 'unemployed',
                jobLabel = pd.job and pd.job.label or nil,
                gang = pd.gang and pd.gang.name or nil,
            }
        end
    end
    return out
end

--- Cached check whether a table/column exists in the current database (10 minutes).
local schemaCache = {}
function Utils.hasColumn(tbl, column)
    local key = tbl .. '.' .. (column or '')
    local hit = schemaCache[key]
    if hit and os.time() - hit.t < 600 then return hit.v end
    local count
    if column then
        count = MySQL.scalar.await([[SELECT COUNT(*) FROM information_schema.COLUMNS
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?]], { tbl, column })
    else
        count = MySQL.scalar.await([[SELECT COUNT(*) FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?]], { tbl })
    end
    local v = (count or 0) > 0
    schemaCache[key] = { v = v, t = os.time() }
    return v
end

--- Tiny TTL cache: Cache.get(key) / Cache.set(key, value, seconds).
Cache = { store = {} }
function Cache.get(key)
    local e = Cache.store[key]
    if e and e.exp > os.time() then return e.value end
    return nil
end
function Cache.set(key, value, seconds)
    Cache.store[key] = { value = value, exp = os.time() + seconds }
    return value
end

--- Vehicle model hash -> model name using qbx_core's vehicle list (built lazily).
local modelNames
function Utils.vehicleName(hash)
    if not hash or hash == 0 then return nil end
    if not modelNames then
        modelNames = {}
        local ok, vehicles = pcall(function() return exports.qbx_core:GetVehiclesByName() end)
        if ok and type(vehicles) == 'table' then
            for name in pairs(vehicles) do
                modelNames[GetHashKey(tostring(name)) & 0xFFFFFFFF] = tostring(name)
            end
        end
    end
    return modelNames[math.floor(hash) & 0xFFFFFFFF] or tostring(hash)
end

-- Diagnostics (in-memory rings, never written to the database) --------------------------------

Diag = { clientErrors = {}, serverErrors = {}, startedAt = os.time() }

--- Append to a ring buffer capped at 100 entries.
local function ring(list, entry)
    list[#list + 1] = entry
    if #list > 100 then table.remove(list, 1) end
end

--- Remember a failed API handler (shown on the Diagnostics page).
function Diag.serverError(method, path, message)
    ring(Diag.serverErrors, { t = os.time(), method = method, path = path, message = tostring(message):sub(1, 400) })
end

--- Remember an error reported by the browser.
function Diag.clientError(entry)
    ring(Diag.clientErrors, entry)
end
