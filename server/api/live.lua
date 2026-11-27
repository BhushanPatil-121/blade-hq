-- Live map data, live player view and the live event feed.

--- Snapshot of one online player (coords, vehicle, health...) from server-side entity state.
local function snapshot(p)
    local src = p.source
    local ped = GetPlayerPed(src)
    local data = {
        id = src, name = p.name, charname = p.charname, citizenid = p.citizenid, license = p.license,
        job = p.job, jobLabel = p.jobLabel, gang = p.gang, ping = GetPlayerPing(src),
    }
    if ped and ped ~= 0 then
        local c = GetEntityCoords(ped)
        data.x, data.y, data.z = c.x, c.y, c.z
        data.heading = GetEntityHeading(ped)
        data.health = math.max(0, math.min(100, GetEntityHealth(ped) - 100))
        data.armor = GetPedArmour(ped)
        data.dead = GetEntityHealth(ped) <= 100
        -- native voice flag: true whenever the client is sending voice, independent of which voice resource is installed
        local ok, talking = pcall(NetworkIsPlayerTalking, src)
        data.talking = ok and talking or false
        local veh = GetVehiclePedIsIn(ped, false)
        if veh and veh ~= 0 then
            data.vehicle = Utils.vehicleName(GetEntityModel(veh))
            data.inVehicle = true
        else
            data.inVehicle = false
        end
    end
    return data
end

Http.route('GET', '/api/live/config', { perm = 'live.view' }, function()
    return { map = Config.Map, jobColors = Config.JobColors, refreshMs = Config.LiveRefreshMs,
        locations = Config.SavedLocations }
end)

Http.route('GET', '/api/live/players', { perm = 'live.view' }, function()
    local out = {}
    for _, p in ipairs(Utils.onlinePlayers()) do out[#out + 1] = snapshot(p) end
    return { players = out, t = os.time() }
end)

Http.route('GET', '/api/live/player', { perm = 'live.view' }, function(ctx)
    local id = tonumber(ctx.query.id)
    if not id then return nil, L('err_bad_request'), 400 end
    local target
    for _, p in ipairs(Utils.onlinePlayers()) do
        if p.source == id then target = p end
    end
    if not target then return nil, L('err_target'), 404 end

    local data = snapshot(target)
    local player = Utils.getPlayer(id)
    local meta = player and player.PlayerData.metadata or {}
    local state = Player(id).state
    data.hunger = state.hunger or meta.hunger
    data.thirst = state.thirst or meta.thirst
    data.stress = state.stress or meta.stress
    if Auth.hasPermission(ctx.staff.role, 'money.view') and player then
        local m = player.PlayerData.money or {}
        data.cash, data.bank, data.crypto = m.cash, m.bank, m.crypto
    end
    if Auth.hasPermission(ctx.staff.role, 'inventory.view') then
        data.inventory = Inventory.get(target.citizenid)
    end
    return data
end)

Http.route('GET', '/api/live/feed', { perm = 'live.view' }, function(ctx)
    local since = tonumber(ctx.query.since) or 0
    local entries = Feed.since(since)
    if since == 0 then
        while #entries > 60 do table.remove(entries, 1) end
    end
    return { entries = entries, lastId = Feed.nextId - 1 }
end)
