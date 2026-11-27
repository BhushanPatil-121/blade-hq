Activity = {}

local batch = Batch.new('adminpanel_activity_logs', {
    { 'citizenid', 'text' }, { 'license', 'text' }, { 'category', 'text' }, { 'details', 'text' }, { 'created_at', 'ts' },
})

local lastGroup = {} -- "cid:job" / "cid:gang" -> "name:grade" to log only real changes
local loaded = {}    -- source -> { citizenid, license } of the active character

--- Queue an activity row.
---@param cid string|nil
---@param license string|nil
---@param category string
---@param details table|nil
function Activity.log(cid, license, category, details)
    Batch.add(batch, {
        citizenid = cid, license = license, category = category,
        details = details and json.encode(details) or nil, created_at = os.time(),
    })
end

-- Join / leave -------------------------------------------------------------------

--- Store the player's identifiers (and hashed hardware tokens) for search and alt detection.
local function saveIdentifiers(src, license)
    local ids = Utils.identifiers(src)
    local rows = {}
    for kind, value in pairs(ids) do
        if kind == 'iphash' then
            rows[#rows + 1] = { 'ip', value }
        elseif kind ~= 'license' and kind ~= 'license2' then
            rows[#rows + 1] = { kind:sub(1, 16), tostring(value):sub(1, 80) }
        end
    end
    for i = 0, math.min(GetNumPlayerTokens(src), 5) - 1 do
        local token = GetPlayerToken(src, i)
        if token then rows[#rows + 1] = { 'token', Crypto.sha256(token) } end
    end
    if #rows == 0 then return end
    local places, params = {}, {}
    for _, r in ipairs(rows) do
        places[#places + 1] = '(?, ?, ?)'
        params[#params + 1] = license
        params[#params + 1] = r[1]
        params[#params + 1] = r[2]
    end
    MySQL.insert(('INSERT INTO adminpanel_identifiers (license, kind, value) VALUES %s ON DUPLICATE KEY UPDATE last_seen = NOW()')
        :format(table.concat(places, ',')), params)
end

AddEventHandler('QBCore:Server:PlayerLoaded', function(player)
    local pd = player and player.PlayerData
    if not pd or not pd.source then return end
    loaded[pd.source] = { citizenid = pd.citizenid, license = pd.license }
    saveIdentifiers(pd.source, pd.license)
    Feed.push('join', ('%s (%s) joined'):format(GetPlayerName(pd.source) or '?', pd.citizenid), { citizenid = pd.citizenid })
    local ids = Utils.identifiers(pd.source)
    Activity.log(pd.citizenid, pd.license, 'join', {
        name = GetPlayerName(pd.source), discord = ids.discord, steam = ids.steam, fivem = ids.fivem, ip_hash = ids.iphash,
    })
    if pd.job then lastGroup[pd.citizenid .. ':job'] = pd.job.name .. ':' .. tostring(pd.job.grade and pd.job.grade.level) end
    if pd.gang then lastGroup[pd.citizenid .. ':gang'] = pd.gang.name .. ':' .. tostring(pd.gang.grade and pd.gang.grade.level) end
end)

-- Our own cache is used on leave because qbx_core may already have removed the player
-- when our handler runs (handler order is not guaranteed).
AddEventHandler('QBCore:Server:OnPlayerUnload', function(src)
    src = tonumber(src)
    local ch = loaded[src]
    loaded[src] = nil
    if ch then
        Activity.log(ch.citizenid, ch.license, 'leave', { reason = 'logout' })
        Feed.push('leave', ch.citizenid .. ' logged out', { citizenid = ch.citizenid })
    end
end)

AddEventHandler('playerDropped', function(reason)
    local src = tonumber(source)
    local ch = loaded[src]
    loaded[src] = nil
    if ch then
        Activity.log(ch.citizenid, ch.license, 'leave', { reason = tostring(reason):sub(1, 200) })
        Feed.push('leave', ('%s left (%s)'):format(ch.citizenid, tostring(reason):sub(1, 80)), { citizenid = ch.citizenid })
    end
end)

-- Chat and commands --------------------------------------------------------------------
-- The chat resource fires 'chatMessage' for chat text and for slash commands.

AddEventHandler('chatMessage', function(src, _, message)
    src = tonumber(src)
    if not src or src <= 0 or type(message) ~= 'string' then return end
    local ch = Utils.getCharacter(src)
    local cid, license = ch and ch.citizenid, ch and ch.license or Utils.identifiers(src).license

    if message:sub(1, 1) == '/' then
        if not Config.Activity.LogCommands then return end
        local cmd, rest = message:match('^/(%S+)%s*(.*)$')
        if not cmd then return end
        local args = rest
        if Utils.contains(Config.Activity.IgnoredCommands, cmd:lower()) then args = '(hidden)' end
        Activity.log(cid, license, 'command', { command = cmd:sub(1, 50), args = args:sub(1, 200) })
    elseif Config.Activity.LogChat then
        Activity.log(cid, license, 'chat', { message = message:sub(1, 255) })
        Feed.push('chat', ('%s: %s'):format(GetPlayerName(src) or '?', message:sub(1, 120)), { citizenid = cid })
    end
end)

-- Job / gang changes (qbx_core fires these with (source, groupData)) ---------------------

--- Log a job or gang change when name/grade actually differ from the last known value.
local function groupChanged(kind, src, data)
    local ch = Utils.getCharacter(tonumber(src))
    if not ch or type(data) ~= 'table' then return end
    local sig = tostring(data.name) .. ':' .. tostring(data.grade and data.grade.level)
    local key = ch.citizenid .. ':' .. kind
    if lastGroup[key] == sig then return end
    lastGroup[key] = sig
    Activity.log(ch.citizenid, ch.license, kind .. '_change', {
        name = data.name, label = data.label, grade = data.grade and data.grade.level,
    })
end

AddEventHandler('QBCore:Server:OnJobUpdate', function(src, job) groupChanged('job', src, job) end)
AddEventHandler('QBCore:Server:OnGangUpdate', function(src, gang) groupChanged('gang', src, gang) end)

-- ox_inventory item movement (swapItems hook) -------------------------------------------------
-- Note: ox_inventory does not run hooks for AddItem/RemoveItem calls made by other scripts.
-- Those are only visible to ox_inventory's own logger.

--- Describe one side of an inventory move.
local function describeSide(invType, id)
    if invType == 'player' then
        local ch = Utils.getCharacter(tonumber(id))
        return ch and ch.citizenid or ('player:' .. tostring(id))
    end
    return tostring(invType) .. ':' .. tostring(id)
end

local function onSwapItems(payload)
    if not Config.Activity.LogItems then return end
    if payload.fromInventory == payload.toInventory then return end
    local fromSlot = payload.fromSlot
    if type(fromSlot) ~= 'table' or not fromSlot.name then return end

    local ch = Utils.getCharacter(tonumber(payload.source))
    if not ch then return end

    local category
    if payload.fromType == 'player' and payload.toType == 'player' then
        category = 'item_transfer'
    elseif payload.fromType == 'player' then
        category = 'item_remove'
    else
        category = 'item_add'
    end

    Activity.log(ch.citizenid, ch.license, category, {
        item = fromSlot.name,
        count = payload.count,
        from = describeSide(payload.fromType, payload.fromInventory),
        to = describeSide(payload.toType, payload.toInventory),
        action = payload.action,
    })
end

--- Register the ox_inventory hook (re-run whenever ox_inventory starts).
local function registerHooks()
    if GetResourceState('ox_inventory') ~= 'started' then return end
    local ok, err = pcall(function()
        exports.ox_inventory:registerHook('swapItems', function(payload)
            local good, e = pcall(onSwapItems, payload)
            if not good then Utils.debug('swapItems hook error: ' .. tostring(e)) end
            return true -- never block the move
        end, {})
    end)
    if not ok then print('^1[BladeHQ] could not register ox_inventory hook: ' .. tostring(err) .. '^7') end
end

AddEventHandler('onResourceStart', function(res)
    if res == 'ox_inventory' then registerHooks() end
end)

--- Start tracking. Called once the database is ready.
function Activity.init()
    local ok, players = pcall(function() return exports.qbx_core:GetQBPlayers() end)
    if ok and players then
        for src, player in pairs(players) do
            local pd = player.PlayerData
            if pd and pd.citizenid then
                loaded[tonumber(src)] = { citizenid = pd.citizenid, license = pd.license }
            end
        end
    end
    registerHooks()
end
