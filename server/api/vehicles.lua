-- Vehicles viewer (player_vehicles) with trunk and glovebox contents.

-- qbx_garages state values (OUT / GARAGED / IMPOUNDED)
local STATE = { [0] = 'out', [1] = 'garaged', [2] = 'impounded' }

Http.route('GET', '/api/vehicles', { perm = 'vehicles.view' }, function(ctx)
    local q = ctx.query
    local paging = Utils.paging(q, { id = 'v.id', plate = 'v.plate', vehicle = 'v.vehicle', state = 'v.state' }, 'id')
    local where, params = { '1=1' }, {}

    local search = Utils.trim(q.q or '')
    if search ~= '' then
        where[#where + 1] = '(v.plate LIKE ? OR v.vehicle LIKE ? OR v.citizenid LIKE ?)'
        local like = Utils.like(search)
        params[#params + 1], params[#params + 2], params[#params + 3] = like, like, like
    end
    local cid = q.citizenid and Utils.ident(q.citizenid, 50)
    if cid then
        where[#where + 1] = 'v.citizenid = ?'
        params[#params + 1] = cid
    end
    local whereSql = table.concat(where, ' AND ')

    local total = MySQL.scalar.await(('SELECT COUNT(*) FROM player_vehicles v WHERE %s'):format(whereSql), params) or 0
    local listParams = { table.unpack(params) }
    listParams[#listParams + 1], listParams[#listParams + 2] = paging.limit, paging.offset
    local rows = MySQL.query.await(([[
        SELECT v.id, v.citizenid, v.vehicle, v.plate, v.fakeplate, v.garage, v.state, v.fuel, v.engine, v.body
        FROM player_vehicles v WHERE %s ORDER BY %s LIMIT ? OFFSET ?
    ]]):format(whereSql, paging.order), listParams) or {}

    local cids = {}
    for _, r in ipairs(rows) do cids[#cids + 1] = r.citizenid; r.stateLabel = STATE[r.state] or tostring(r.state) end
    local names = Utils.charNames(cids)
    for _, r in ipairs(rows) do r.owner = names[r.citizenid] end
    return { rows = rows, total = total, page = paging.page, limit = paging.limit }
end)

--- Decode an ox_inventory stash column into decorated items.
local function stashItems(raw)
    local defs = Utils.items()
    local out = {}
    for _, item in ipairs(Utils.decode(raw, {})) do
        if type(item) == 'table' and item.name then
            local def = defs[item.name] or {}
            out[#out + 1] = { slot = item.slot, name = item.name, label = def.label or item.name,
                count = item.count or 1, metadata = item.metadata }
        end
    end
    return out
end

Http.route('GET', '/api/vehicle', { perm = 'vehicles.view' }, function(ctx)
    local id = tonumber(ctx.query.id)
    if not id then return nil, L('err_bad_request'), 400 end

    local cols = 'id, citizenid, license, vehicle, hash, mods, plate, fakeplate, garage, fuel, engine, body, state, depotprice, drivingdistance, status, coords'
    local hasTrunk = Utils.hasColumn('player_vehicles', 'trunk')
    local hasGlove = Utils.hasColumn('player_vehicles', 'glovebox')
    if hasTrunk then cols = cols .. ', trunk' end
    if hasGlove then cols = cols .. ', glovebox' end

    local v = MySQL.single.await(('SELECT %s FROM player_vehicles WHERE id = ?'):format(cols), { id })
    if not v then return nil, L('err_not_found'), 404 end

    v.mods = Utils.decode(v.mods, {})
    v.status = Utils.decode(v.status, nil)
    v.coords = Utils.decode(v.coords, nil)
    v.stateLabel = STATE[v.state] or tostring(v.state)
    v.owner = Utils.charNames({ v.citizenid })[v.citizenid]
    v.trunkItems = hasTrunk and stashItems(v.trunk) or nil
    v.gloveboxItems = hasGlove and stashItems(v.glovebox) or nil
    v.trunk, v.glovebox = nil, nil
    v.stashSupported = hasTrunk or hasGlove
    return v
end)
