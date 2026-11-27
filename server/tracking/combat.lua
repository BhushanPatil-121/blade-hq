Combat = {}

local cfg = Config.Combat
local HEAD_BONE = 31086 -- SKEL_Head

local batch = Batch.new('adminpanel_combat_logs', {
    { 'event_type', 'text' }, { 'killer_cid', 'text' }, { 'killer_license', 'text' }, { 'victim_cid', 'text' },
    { 'victim_license', 'text' }, { 'weapon', 'text' }, { 'distance', 'num' }, { 'headshot', 'num' },
    { 'killer_coords', 'text' }, { 'victim_coords', 'text' }, { 'created_at', 'ts' },
})

local rate = {}        -- src -> { sec, count }
local lastDeath = {}   -- src -> unix time of last accepted death report
local hits = {}        -- attacker src -> { start, count }
local killStats = {}   -- killer citizenid -> { kills, headshots, flaggedAt }
local weaponNames      -- hash -> name (built lazily from qbx_core weapons)

--- Normalize a hash to an unsigned 32-bit integer so signed/unsigned values compare equal.
local function u32(n) return math.floor(n) & 0xFFFFFFFF end

--- Resolve a weapon hash to a name using qbx_core's weapon list; falls back to the number.
local function weaponName(hash)
    if not hash then return nil end
    if not weaponNames then
        weaponNames = {}
        local ok, weapons = pcall(function() return exports.qbx_core:GetWeapons() end)
        if ok and type(weapons) == 'table' then
            for key, data in pairs(weapons) do
                weaponNames[u32(GetHashKey(tostring(key)))] = tostring(key)
                if type(data) == 'table' and type(data.name) == 'string' then
                    weaponNames[u32(GetHashKey(data.name))] = data.name
                end
            end
        end
    end
    return weaponNames[u32(hash)] or tostring(u32(hash))
end

--- Per-source rate limit. Returns false when the player is over Config.Combat.MaxReportsPerSecond.
local function allowed(src)
    local now = os.time()
    local r = rate[src]
    if not r or r.sec ~= now then r = { sec = now, count = 0 }; rate[src] = r end
    r.count = r.count + 1
    return r.count <= cfg.MaxReportsPerSecond
end

--- Server-side distance between two players' peds; nil if either ped is unavailable.
local function distanceBetween(a, b)
    local pa, pb = GetPlayerPed(a), GetPlayerPed(b)
    if not pa or pa == 0 or not pb or pb == 0 then return nil end
    return #(GetEntityCoords(pa) - GetEntityCoords(pb))
end

--- Count a PvP hit and flag an abnormal hit rate (kept in memory only).
local function countHit(attackerCid, attackerSrc)
    local now = os.time()
    local h = hits[attackerSrc]
    if not h or now - h.start > 10 then h = { start = now, count = 0 }; hits[attackerSrc] = h end
    h.count = h.count + 1
    if h.count >= cfg.DamageRateFlagHits then
        Flags.add(attackerCid, 'damage_rate', 2, { hits = h.count, seconds = 10 })
        hits[attackerSrc] = nil
    end
end

--- Update killer stats and raise soft cheat flags.
local function evaluateKill(killerCid, distance, headshot)
    local s = killStats[killerCid] or { kills = 0, headshots = 0, flaggedAt = 0 }
    killStats[killerCid] = s
    s.kills = s.kills + 1
    if headshot then s.headshots = s.headshots + 1 end

    if distance and distance >= cfg.KillDistanceFlag then
        Flags.add(killerCid, 'kill_distance', 2, { distance = ('%.0f'):format(distance) })
    end
    if s.kills >= cfg.HeadshotFlagMinKills and s.kills - s.flaggedAt >= cfg.HeadshotFlagMinKills
        and (s.headshots / s.kills) >= cfg.HeadshotFlagRatio then
        s.flaggedAt = s.kills
        Flags.add(killerCid, 'headshot_ratio', 2, { kills = s.kills, headshots = s.headshots })
    end
end

-- The victim's client reports damage taken and its own death. Nothing is trusted blindly:
-- the reporter must have a loaded character, the attacker must be a different online player,
-- distance comes from server-side ped coordinates, and impossible reports are dropped.
RegisterNetEvent('blade_hq:combat:report', function(data)
    local src = source
    if type(data) ~= 'table' or not allowed(src) then return end

    local kind = data.type
    if kind ~= 'damage' and kind ~= 'death' then return end

    local victim = Utils.getCharacter(src)
    if not victim then return end

    local attackerSrc = tonumber(data.attacker)
    local attacker
    if attackerSrc and attackerSrc ~= src and attackerSrc > 0 and GetPlayerName(attackerSrc) then
        attacker = Utils.getCharacter(attackerSrc)
    end

    local distance
    if attacker then
        distance = distanceBetween(src, attackerSrc)
        if distance and distance > cfg.MaxDistance then
            Utils.debug(('dropped combat report from %d: distance %.0f'):format(src, distance))
            return
        end
    end

    local weapon = tonumber(data.weapon)
    if weapon and (weapon ~= weapon or math.abs(weapon) > 4294967296) then weapon = nil end -- reject NaN / out of range
    local vehicle = data.vehicle == true
    local weaponLabel = vehicle and 'vehicle' or weaponName(weapon)

    if kind == 'damage' then
        if not attacker then return end
        countHit(attacker.citizenid, attackerSrc)
        if cfg.LogDamage then
            Batch.add(batch, {
                event_type = 'damage', killer_cid = attacker.citizenid, killer_license = attacker.license,
                victim_cid = victim.citizenid, victim_license = victim.license, weapon = weaponLabel,
                distance = distance or 0, killer_coords = Utils.coordString(attackerSrc),
                victim_coords = Utils.coordString(src), created_at = os.time(),
            })
        end
        return
    end

    -- death report: ignore repeats from the same victim within 5 seconds
    local now = os.time()
    if lastDeath[src] and now - lastDeath[src] < 5 then return end
    lastDeath[src] = now

    local headshot = tonumber(data.bone) == HEAD_BONE
    if attacker then
        Batch.add(batch, {
            event_type = 'kill', killer_cid = attacker.citizenid, killer_license = attacker.license,
            victim_cid = victim.citizenid, victim_license = victim.license, weapon = weaponLabel,
            distance = distance or 0, headshot = headshot, killer_coords = Utils.coordString(attackerSrc),
            victim_coords = Utils.coordString(src), created_at = now,
        })
        evaluateKill(attacker.citizenid, distance, headshot)
        Feed.push('kill', ('%s killed %s (%s, %dm)'):format(attacker.citizenid, victim.citizenid,
            tostring(weaponLabel), math.floor(distance or 0)),
            { coords = Utils.coordString(src), killer = attacker.citizenid, victim = victim.citizenid })
    else
        -- no player killer: NPC, suicide, fall, explosion, etc.
        Batch.add(batch, {
            event_type = 'death', victim_cid = victim.citizenid, victim_license = victim.license,
            victim_coords = Utils.coordString(src), created_at = now,
        })
    end
end)

AddEventHandler('playerDropped', function()
    local src = tonumber(source)
    rate[src], lastDeath[src], hits[src] = nil, nil, nil
end)

--- Nothing to start: handlers register at load. Kept for a uniform module interface.
function Combat.init() end
