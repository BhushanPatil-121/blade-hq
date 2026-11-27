-- Shield: server-side detections, event/entity/weapon/explosion rules, client heartbeat and the position heatmap.
--
-- Design notes
--  * Every detection reports through Shield.report(). That applies the per-detection "strikes" rule (N reports inside a
--    time window before anything happens), the bypass rules, then records the event and runs the chosen punishment.
--  * Defaults are conservative: every detection only logs/flags. Kick/ban must be chosen in the panel.
--  * Client reports are only facts from the sender about itself; a cheater can suppress them, so the heartbeat and the
--    purely server-side checks (position, health, entities, explosions, events) matter more.

Shield = { state = {}, strikes = {}, recentStops = {}, registeredEvents = {}, bypassCache = { at = 0, licenses = {} } }

local cfg = Config.Shield

local function u32(n) return math.floor(tonumber(n) or 0) & 0xFFFFFFFF end
Shield.u32 = u32

-- Detection catalogue ------------------------------------------------------------------------
-- where: server = checked on the server, client = reported by the client script, list = driven by a block list.
Shield.defs = {
    { id = 'teleport', label = 'Teleport / warp', where = 'server', enabled = true, action = 'flag', strikes = 3, window = 120,
      description = 'A player moved much further than is possible in one check. Spawns and admin teleports are ignored for a short time.' },
    { id = 'speed', label = 'On-foot speed hack', where = 'server', enabled = true, action = 'flag', strikes = 4, window = 60,
      description = 'Sustained on-foot speed far above sprinting speed (not falling, not in a vehicle).' },
    { id = 'godmode', label = 'Godmode', where = 'server', enabled = true, action = 'flag', strikes = 2, window = 180,
      description = 'The server reports the player as invincible for several checks in a row.' },
    { id = 'health', label = 'Impossible health or armor', where = 'server', enabled = true, action = 'flag', strikes = 2, window = 120,
      description = 'Health or armor above the maximum the game allows.' },
    { id = 'entity_spam', label = 'Entity spam', where = 'server', enabled = true, action = 'flag', strikes = 1, window = 120,
      description = 'One player created far too many vehicles, peds or objects in a few seconds.' },
    { id = 'client_silent', label = 'Shield client stopped', where = 'server', enabled = true, action = 'flag', strikes = 1, window = 300,
      description = 'The BladeHQ client script stopped answering (it was stopped or blocked). Needs the heartbeat from client/shield.lua.' },
    { id = 'noclip', label = 'Noclip / flying on foot', where = 'client', enabled = true, action = 'flag', strikes = 2, window = 180,
      description = 'The client sees the player staying high above the ground on foot without falling, jumping or a parachute.' },
    { id = 'invisible', label = 'Invisible player', where = 'client', enabled = true, action = 'flag', strikes = 2, window = 180,
      description = 'The player ped stays invisible outside cutscenes.' },
    { id = 'resource_stopped', label = 'Protected resource stopped', where = 'client', enabled = true, action = 'flag', strikes = 1, window = 600,
      description = 'A watched client resource stopped on a player without the server stopping it.' },
    { id = 'unknown_resource', label = 'Unknown client resource', where = 'client', enabled = true, action = 'log', strikes = 1, window = 600,
      description = 'The client has a resource the server does not have (injected or side-loaded).' },
    { id = 'blacklisted_event', label = 'Blocked server event', where = 'list', enabled = true, action = 'flag', strikes = 1, window = 60,
      description = 'A client triggered a server event from the "Blocked events" list. Add event names that no legitimate client sends.' },
    { id = 'blacklisted_entity', label = 'Blocked entity model', where = 'list', enabled = false, action = 'flag', strikes = 2, window = 60,
      description = 'A model from the "Blocked entity models" list was created. The creation is cancelled.' },
    { id = 'blacklisted_weapon', label = 'Blocked weapon', where = 'list', enabled = false, action = 'flag', strikes = 2, window = 60,
      description = 'Damage was dealt with a weapon from the "Blocked weapons" list. The damage is cancelled.' },
    { id = 'explosion', label = 'Explosions', where = 'list', enabled = true, action = 'flag', strikes = 1, window = 60,
      description = 'Too many explosions from one player, or an explosion type from the "Blocked explosion types" list (cancelled).' },
}

Shield.actions = { 'log', 'flag', 'warn', 'kick', 'ban' }
local defById = {}
for _, d in ipairs(Shield.defs) do defById[d.id] = d end
Shield.defById = defById

-- Settings (stored in adminpanel_shield_settings) --------------------------------------------

local DEFAULT_LISTS = {
    events = {},
    entities = { 'jet', 'lazer', 'hydra', 'rhino', 'khanjali', 'cargoplane', 'blimp' },
    weapons = { 'weapon_rpg', 'weapon_minigun', 'weapon_railgun', 'weapon_hominglauncher', 'weapon_grenadelauncher', 'weapon_firework' },
    explosions = {},
}

Shield.settings = { detections = {}, lists = {} }
Shield.sets = { entities = {}, weapons = {}, explosions = {} } -- lookups built from the lists

local function copyList(list)
    local out = {}
    for i, v in ipairs(list) do out[i] = v end
    return out
end

local function rebuildLookups()
    local L = Shield.settings.lists
    Shield.sets.entities, Shield.sets.weapons, Shield.sets.explosions = {}, {}, {}
    for _, name in ipairs(L.entities) do Shield.sets.entities[u32(GetHashKey(name))] = name end
    for _, name in ipairs(L.weapons) do Shield.sets.weapons[u32(GetHashKey(name))] = name end
    for _, n in ipairs(L.explosions) do Shield.sets.explosions[tonumber(n)] = true end
end

--- Effective settings of one detection: defaults overlaid with what was saved in the panel.
function Shield.detection(id)
    local d = defById[id]
    local saved = Shield.settings.detections[id] or {}
    return {
        enabled = saved.enabled == nil and d.enabled or saved.enabled,
        action = saved.action or d.action,
        strikes = saved.strikes or d.strikes,
        window = d.window,
    }
end

--- Register net events for names on the "Blocked events" list (a name stays registered until the resource restarts).
local function registerBlockedEvents()
    for _, name in ipairs(Shield.settings.lists.events) do
        if not Shield.registeredEvents[name] then
            Shield.registeredEvents[name] = true
            RegisterNetEvent(name, function()
                local src = source
                if src and src > 0 then Shield.report(src, 'blacklisted_event', { event = name }) end
            end)
        end
    end
end

function Shield.loadSettings()
    local rows = MySQL.query.await('SELECT skey, svalue FROM adminpanel_shield_settings') or {}
    local saved = {}
    for _, r in ipairs(rows) do saved[r.skey] = Utils.decode(r.svalue, nil) end
    Shield.settings.detections = type(saved.detections) == 'table' and saved.detections or {}
    local lists = type(saved.lists) == 'table' and saved.lists or {}
    Shield.settings.lists = {}
    for key, default in pairs(DEFAULT_LISTS) do
        Shield.settings.lists[key] = type(lists[key]) == 'table' and lists[key] or copyList(default)
    end
    rebuildLookups()
    registerBlockedEvents()
end

local function saveKey(key, value)
    MySQL.query.await('INSERT INTO adminpanel_shield_settings (skey, svalue) VALUES (?, ?) ON DUPLICATE KEY UPDATE svalue = VALUES(svalue)',
        { key, json.encode(value) })
end

--- Validate and store settings coming from the panel. Returns ok, errorMessage.
function Shield.saveSettings(input)
    if type(input) ~= 'table' then return false, 'Invalid settings' end
    if input.detections ~= nil then
        if type(input.detections) ~= 'table' then return false, 'Invalid detections' end
        local out = {}
        for id, v in pairs(input.detections) do
            if not defById[id] or type(v) ~= 'table' then return false, 'Unknown detection: ' .. tostring(id) end
            local action = tostring(v.action or '')
            if not Utils.contains(Shield.actions, action) then return false, 'Invalid action for ' .. id end
            out[id] = { enabled = v.enabled == true, action = action, strikes = Utils.clampInt(v.strikes, 1, 50, defById[id].strikes) }
        end
        Shield.settings.detections = out
        saveKey('detections', out)
    end
    if input.lists ~= nil then
        if type(input.lists) ~= 'table' then return false, 'Invalid lists' end
        local out = {}
        for key in pairs(DEFAULT_LISTS) do
            local src = input.lists[key]
            if type(src) ~= 'table' then return false, 'Missing list: ' .. key end
            if #src > 200 then return false, 'Too many entries in ' .. key end
            local clean, seen = {}, {}
            for _, item in ipairs(src) do
                item = Utils.trim(tostring(item))
                local valid
                if key == 'explosions' then valid = item:match('^%d+$') and tonumber(item) <= 80
                elseif key == 'events' then valid = item:match('^[%w_:%.%-]+$') and #item >= 3 and #item <= 100
                else valid = item:match('^[%w_]+$') and #item <= 60 end
                if not valid then return false, ('Invalid entry in %s: %s'):format(key, item:sub(1, 40)) end
                item = key == 'explosions' and tostring(tonumber(item)) or item
                if not seen[item] then seen[item] = true; clean[#clean + 1] = item end
            end
            out[key] = clean
        end
        Shield.settings.lists = out
        saveKey('lists', out)
    end
    rebuildLookups()
    registerBlockedEvents()
    return true
end

-- Players, bypass, grace -----------------------------------------------------------------------

local function licenseOf(src)
    return GetPlayerIdentifierByType(src, 'license')
end

--- Licenses of staff whose role is on Config.Shield.BypassRoles (cached for a minute).
local function staffLicenses()
    local c = Shield.bypassCache
    if os.time() - c.at < 60 then return c.licenses end
    local set = {}
    for _, lic in ipairs(cfg.BypassLicenses or {}) do set[lic] = true end
    local rows = MySQL.query.await("SELECT linked_license, role FROM adminpanel_staff WHERE disabled = 0 AND linked_license IS NOT NULL AND linked_license <> ''") or {}
    for _, r in ipairs(rows) do
        if Utils.contains(cfg.BypassRoles, r.role) then set[r.linked_license] = true end
    end
    c.at, c.licenses = os.time(), set
    return set
end

function Shield.bypassed(src)
    if IsPlayerAceAllowed(src, 'blade_hq.shield.bypass') then return true end
    local lic = licenseOf(src)
    return lic ~= nil and staffLicenses()[lic] == true
end

local function playerState(src)
    local s = Shield.state[src]
    if not s then
        s = { joined = os.time(), grace = os.time() + cfg.GraceSeconds, flagged = {}, sus = {}, lastHb = nil, heatTick = 0 }
        Shield.state[src] = s
    end
    return s
end

--- Pause movement checks for a player (spawns, respawns, admin teleports, revives).
function Shield.allow(src, seconds)
    src = tonumber(src)
    if not src then return end
    local s = playerState(src)
    s.grace = math.max(s.grace, os.time() + (seconds or cfg.GraceSeconds))
    s.last = nil
end

-- Reporting and punishment ---------------------------------------------------------------------

local function punish(src, def, action, details, character)
    if action == 'warn' then
        if Exec and Exec.notify then Exec.notify(src, 'Suspicious activity detected (' .. def.label .. ').', 'error') end
    elseif action == 'kick' then
        DropPlayer(src, 'Kicked by Shield: ' .. def.label)
    elseif action == 'ban' then
        local t = {
            citizenid = character and character.citizenid, license = licenseOf(src) or '', accountName = GetPlayerName(src) or 'unknown',
            online = true, src = src,
        }
        local hours = (cfg.BanHours and cfg.BanHours > 0) and cfg.BanHours or nil
        Exec.ban(t, 'Shield: ' .. def.label, hours, 'BladeHQ Shield')
    end
end

--- Report a detection for a connected player. Applies bypass, strikes and the configured punishment.
--- Returns true when the player was reported (strike threshold reached).
function Shield.report(src, id, details)
    src = tonumber(src)
    local def = defById[id]
    if not cfg.Enabled or not def or not src or src <= 0 or not GetPlayerName(src) then return false end
    local conf = Shield.detection(id)
    if not conf.enabled or Shield.bypassed(src) then return false end

    -- strikes: N reports inside the window
    local key = src .. ':' .. id
    local now = os.time()
    local list = Shield.strikes[key] or {}
    local fresh = {}
    for _, t in ipairs(list) do if now - t <= conf.window then fresh[#fresh + 1] = t end end
    fresh[#fresh + 1] = now
    if #fresh < conf.strikes then
        Shield.strikes[key] = fresh
        return false
    end
    Shield.strikes[key] = nil

    local character = Utils.getCharacter(src)
    local license = licenseOf(src)
    local name = GetPlayerName(src)
    details = details or {}
    local severity = (conf.action == 'ban' or conf.action == 'kick') and 3 or 2

    MySQL.insert('INSERT INTO adminpanel_shield_events (citizenid, license, name, type, severity, action, details) VALUES (?, ?, ?, ?, ?, ?, ?)',
        { character and character.citizenid, license, name, id, severity, conf.action, json.encode(details) })

    if conf.action ~= 'log' then
        if character then Flags.add(character.citizenid, 'shield_' .. id, severity, details, '_none', 30) end
        local fields = { { name = 'Player', value = tostring(name), inline = true }, { name = 'Action', value = conf.action, inline = true } }
        for k, v in pairs(details) do fields[#fields + 1] = { name = tostring(k), value = tostring(v):sub(1, 200), inline = true } end
        local hook = (Config.Discord.Webhooks.shield and Config.Discord.Webhooks.shield ~= '') and 'shield' or 'flags'
        Discord.send(hook, 'Shield: ' .. def.label, fields, 15158332)
        Feed.push('flag', ('Shield: %s on %s'):format(def.label, tostring(name)),
            { citizenid = character and character.citizenid, shield = id, shieldSource = src })
    end
    punish(src, def, conf.action, details, character)
    return true
end

-- Sampler: position, health and heatmap -----------------------------------------------------------

local heat = {}  -- "cx:cy" -> samples since last flush

local function sample(src, s, now)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then s.last = nil; return end
    local c = GetEntityCoords(ped)
    local health = GetEntityHealth(ped)
    local inVehicle = (GetVehiclePedIsIn(ped, false) or 0) ~= 0
    local dead = health <= 100

    -- respawns and revives teleport people legitimately
    if s.wasDead and not dead then s.grace = math.max(s.grace, now + 20) end
    s.wasDead = dead

    -- heatmap: one sample per player every 10 seconds, in 100 m cells (no identity stored)
    if cfg.Heatmap and now >= s.heatTick and not dead then
        s.heatTick = now + 10
        local key = math.floor(c.x / 100) .. ':' .. math.floor(c.y / 100)
        heat[key] = (heat[key] or 0) + 1
    end

    if now < s.grace or Shield.bypassed(src) then
        s.last, s.sus = { x = c.x, y = c.y, z = c.z, t = now, veh = inVehicle }, {}
        return
    end

    local last = s.last
    s.last = { x = c.x, y = c.y, z = c.z, t = now, veh = inVehicle }

    if last and now > last.t and not dead then
        local dt = now - last.t
        local dx, dy, dz = c.x - last.x, c.y - last.y, c.z - last.z
        local flat = math.sqrt(dx * dx + dy * dy)
        local fast = inVehicle or last.veh
        local limit = fast and cfg.TeleportDistanceVehicle or cfg.TeleportDistanceFoot
        if dt <= 3 and flat >= limit then
            Shield.report(src, 'teleport', { distance = math.floor(flat), seconds = dt, x = math.floor(c.x), y = math.floor(c.y) })
        elseif not fast and dt <= 3 then
            -- sustained on-foot speed, ignoring falls/climbs (large vertical change)
            local speed = flat / dt
            if speed > cfg.MaxFootSpeed and math.abs(dz) < 4.0 then
                s.sus.speed = (s.sus.speed or 0) + 1
                if s.sus.speed >= 3 then
                    s.sus.speed = 0
                    Shield.report(src, 'speed', { metersPerSecond = ('%.1f'):format(speed) })
                end
            else
                s.sus.speed = 0
            end
        end
    end

    -- health / armor sanity
    if health > cfg.MaxHealth or GetPedArmour(ped) > cfg.MaxArmor then
        s.sus.health = (s.sus.health or 0) + 1
        if s.sus.health >= 2 then
            s.sus.health = 0
            Shield.report(src, 'health', { health = health, armor = GetPedArmour(ped) })
        end
    else
        s.sus.health = 0
    end

    -- godmode: the server's invincibility flag for the player, several checks in a row
    local ok, invincible = pcall(GetPlayerInvincible, src)
    if ok and invincible and not dead then
        s.sus.god = (s.sus.god or 0) + 1
        if s.sus.god >= 5 then
            s.sus.god = 0
            Shield.report(src, 'godmode', {})
        end
    else
        s.sus.god = 0
    end

    -- heartbeat from client/shield.lua
    if s.lastHb then
        if now - s.lastHb > cfg.HeartbeatSeconds and not s.silentReported then
            s.silentReported = true
            Shield.report(src, 'client_silent', { silentSeconds = now - s.lastHb })
        end
    elseif now - s.joined > cfg.HeartbeatSeconds + 60 and not s.silentReported then
        s.silentReported = true
        Shield.report(src, 'client_silent', { never = true })
    end
end

Shield._sample = sample -- exposed for tests

local function flushHeat()
    if next(heat) == nil then return end
    local bucket = math.floor(os.time() / 3600)
    local values, params = {}, {}
    for key, n in pairs(heat) do
        local cx, cy = key:match('^(-?%d+):(-?%d+)$')
        values[#values + 1] = '(?, ?, ?, ?)'
        params[#params + 1], params[#params + 2], params[#params + 3], params[#params + 4] = tonumber(cx), tonumber(cy), bucket, n
    end
    heat = {}
    MySQL.query('INSERT INTO adminpanel_heatmap (cell_x, cell_y, bucket, n) VALUES ' .. table.concat(values, ',')
        .. ' ON DUPLICATE KEY UPDATE n = n + VALUES(n)', params)
end
Shield.flushHeat = flushHeat

-- Game events --------------------------------------------------------------------------------------

AddEventHandler('playerJoining', function()
    Shield.state[tonumber(source)] = nil
    playerState(tonumber(source))
end)

AddEventHandler('playerDropped', function()
    local src = tonumber(source)
    Shield.state[src] = nil
    for key in pairs(Shield.strikes) do
        if key:match('^' .. src .. ':') then Shield.strikes[key] = nil end
    end
end)

AddEventHandler('QBCore:Server:PlayerLoaded', function(player)
    local src = player and player.PlayerData and player.PlayerData.source
    if src then Shield.allow(src, cfg.GraceSeconds) end
end)

AddEventHandler('onResourceStop', function(name)
    Shield.recentStops[name] = os.time()
    if name == GetCurrentResourceName() then flushHeat() end
end)

--- Entity creation: block listed models, and flag players who create entities at an abnormal rate.
local created = {} -- owner -> { start, count }
AddEventHandler('entityCreating', function(entity)
    if not cfg.Enabled then return end
    local model = u32(GetEntityModel(entity))
    local owner = NetworkGetEntityOwner(entity)

    local blockConf = Shield.detection('blacklisted_entity')
    if blockConf.enabled and Shield.sets.entities[model] then
        local ownerBypass = owner and owner > 0 and Shield.bypassed(owner)
        if not ownerBypass then
            CancelEvent()
            if owner and owner > 0 then Shield.report(owner, 'blacklisted_entity', { model = Shield.sets.entities[model] }) end
            return
        end
    end

    if owner and owner > 0 and Shield.detection('entity_spam').enabled then
        local now = os.time()
        local c = created[owner]
        if not c or now - c.start > 10 then c = { start = now, count = 0 }; created[owner] = c end
        c.count = c.count + 1
        if c.count == cfg.EntitySpamPer10s then Shield.report(owner, 'entity_spam', { entities = c.count, seconds = 10 }) end
    end
end)

--- Explosions: cancel listed types, flag bursts.
local blasts = {} -- sender -> { start, count }
AddEventHandler('explosionEvent', function(sender, ev)
    sender = tonumber(sender)  -- some server builds pass the sender as a string
    if not cfg.Enabled then return end
    local conf = Shield.detection('explosion')
    if not conf.enabled or not sender or sender <= 0 or Shield.bypassed(sender) then return end
    if Shield.sets.explosions[ev.explosionType] then
        CancelEvent()
        Shield.report(sender, 'explosion', { explosionType = ev.explosionType, blocked = true })
        return
    end
    local now = os.time()
    local b = blasts[sender]
    if not b or now - b.start > 5 then b = { start = now, count = 0 }; blasts[sender] = b end
    b.count = b.count + 1
    if b.count == cfg.ExplosionsPer5s then Shield.report(sender, 'explosion', { count = b.count, seconds = 5 }) end
end)

--- Damage with listed weapons is cancelled.
AddEventHandler('weaponDamageEvent', function(sender, data)
    sender = tonumber(sender)  -- some server builds pass the sender as a string
    if not cfg.Enabled or not data or not sender or sender <= 0 then return end
    local conf = Shield.detection('blacklisted_weapon')
    if not conf.enabled then return end
    local name = Shield.sets.weapons[u32(data.weaponType)]
    if name and not Shield.bypassed(sender) then
        CancelEvent()
        Shield.report(sender, 'blacklisted_weapon', { weapon = name })
    end
end)

-- Client script ------------------------------------------------------------------------------------

local clientRate = {} -- src -> { start, count }
local function clientAllowed(src)
    local now = os.time()
    local r = clientRate[src]
    if not r or now - r.start > 60 then r = { start = now, count = 0 }; clientRate[src] = r end
    r.count = r.count + 1
    return r.count <= 40
end

RegisterNetEvent('blade_hq:shield:hb', function()
    local src = source
    local s = playerState(src)
    s.lastHb, s.silentReported = os.time(), false
end)

--- The client asks once for the list of resources it should watch.
RegisterNetEvent('blade_hq:shield:hello', function()
    local src = source
    if not clientAllowed(src) then return end
    local s = playerState(src)
    s.lastHb, s.silentReported = os.time(), false
    TriggerClientEvent('blade_hq:shield:config', src, { watched = cfg.WatchedResources })
end)

RegisterNetEvent('blade_hq:shield:client', function(kind, data)
    local src = source
    if not clientAllowed(src) or type(kind) ~= 'string' then return end
    if kind == 'noclip' or kind == 'invisible' then
        local s = playerState(src)
        if os.time() < s.grace then return end
        Shield.report(src, kind, {})
    elseif kind == 'stopped' and type(data) == 'string' then
        if not Utils.contains(cfg.WatchedResources, data) then return end
        -- a server-side stop/restart makes every client report it: ignore those
        if Shield.recentStops[data] and os.time() - Shield.recentStops[data] < 20 then return end
        Shield.report(src, 'resource_stopped', { resource = data })
    elseif kind == 'resources' and type(data) == 'table' and #data <= 2000 then
        local known = {}
        for i = 0, GetNumResources() - 1 do known[GetResourceByFindIndex(i)] = true end
        for _, name in ipairs(data) do
            if type(name) == 'string' and #name <= 100 and not name:match('^_') and not known[name] then
                Shield.report(src, 'unknown_resource', { resource = name })
                break
            end
        end
    end
end)

-- Start ----------------------------------------------------------------------------------------------

function Shield.init()
    Shield.loadSettings()
    for _, id in ipairs(GetPlayers()) do playerState(tonumber(id)) end

    CreateThread(function()
        while true do
            Wait(cfg.SampleMs)
            if cfg.Enabled then
                local now = os.time()
                for _, id in ipairs(GetPlayers()) do
                    local src = tonumber(id)
                    local ok, err = pcall(sample, src, playerState(src), now)
                    if not ok then Utils.debug('shield sample failed', err) end
                end
            end
        end
    end)

    -- write the heatmap every 5 minutes; purge old data hourly
    CreateThread(function()
        local ticks = 0
        while true do
            Wait(5 * 60 * 1000)
            flushHeat()
            ticks = ticks + 1
            if ticks % 12 == 0 and cfg.HeatmapRetentionDays and cfg.HeatmapRetentionDays > 0 then
                MySQL.update('DELETE FROM adminpanel_heatmap WHERE bucket < ?', { math.floor(os.time() / 3600) - cfg.HeatmapRetentionDays * 24 })
            end
            local days = Config.LogRetentionDays.shield
            if ticks % 12 == 0 and days and days > 0 then
                MySQL.update('DELETE FROM adminpanel_shield_events WHERE created_at < DATE_SUB(NOW(), INTERVAL ? DAY)', { days })
            end
        end
    end)
end
