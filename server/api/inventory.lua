-- Inventory viewer helpers (online via ox_inventory exports, offline via the players table).

Inventory = {}

--- Decorate a raw item with label and weight from ox_inventory's item list.
local function decorate(item, defs)
    local def = defs[item.name] or {}
    return {
        slot = item.slot,
        name = item.name,
        label = def.label or item.label or item.name,
        count = item.count or 1,
        weight = item.weight or ((def.weight or 0) * (item.count or 1)),
        metadata = item.metadata,
    }
end

--- Return { online, items = {...}, weight, maxWeight } for a citizenid.
---@param citizenid string
function Inventory.get(citizenid)
    local defs = Utils.items()
    local player = Utils.onlineByCitizenId(citizenid)
    local items, weight, maxWeight = {}, 0, nil

    if player then
        local src = player.PlayerData.source
        local ok, raw = pcall(function() return exports.ox_inventory:GetInventoryItems(src) end)
        if ok and type(raw) == 'table' then
            for _, item in pairs(raw) do
                if type(item) == 'table' and item.name then items[#items + 1] = decorate(item, defs) end
            end
        end
        local okInv, inv = pcall(function() return exports.ox_inventory:GetInventory(src) end)
        if okInv and type(inv) == 'table' then
            weight, maxWeight = inv.weight, inv.maxWeight
        end
    else
        local raw = MySQL.scalar.await('SELECT inventory FROM players WHERE citizenid = ?', { citizenid })
        for _, item in ipairs(Utils.decode(raw, {})) do
            if type(item) == 'table' and item.name then items[#items + 1] = decorate(item, defs) end
        end
    end

    table.sort(items, function(a, b) return (a.slot or 0) < (b.slot or 0) end)
    if not player then
        weight = 0
        for _, i in ipairs(items) do weight = weight + (i.weight or 0) end
    end
    return { online = player ~= nil, items = items, weight = weight, maxWeight = maxWeight }
end

Http.route('GET', '/api/inventory', { perm = 'inventory.view' }, function(ctx)
    local cid = Utils.ident(ctx.query.citizenid, 50)
    if not cid then return nil, L('err_bad_request'), 400 end
    local exists = MySQL.scalar.await('SELECT 1 FROM players WHERE citizenid = ?', { cid })
    if not exists then return nil, L('err_target'), 404 end
    return Inventory.get(cid)
end)

--- Item catalog for the filterable "give item" list. Returns { rows = { {value, text} }, total }.
Http.route('GET', '/api/items', {}, function(ctx)
    local role = ctx.staff.role
    if not (Auth.hasPermission(role, 'action.giveitem') or Auth.hasPermission(role, 'inventory.view')) then
        return nil, L('err_forbidden'), 403
    end
    local q = Utils.trim(ctx.query.q or ''):lower()
    local out = {}
    for name, def in pairs(Utils.items()) do
        if type(def) == 'table' and not Utils.contains(Config.ItemBlacklist, name) then
            local label = tostring(def.label or name)
            if q == '' or name:lower():find(q, 1, true) or label:lower():find(q, 1, true) then
                out[#out + 1] = { value = name, text = ('%s (%s)'):format(label, name) }
            end
        end
    end
    table.sort(out, function(a, b) return a.text:lower() < b.text:lower() end)
    local total = #out
    while #out > 300 do table.remove(out) end
    return { rows = out, total = total }
end)

--- Vehicle model catalog (qbx_core vehicles) for the give/spawn car lists.
Http.route('GET', '/api/models', {}, function(ctx)
    local role = ctx.staff.role
    if not (Auth.hasPermission(role, 'action.givecar') or Auth.hasPermission(role, 'action.spawncar')) then
        return nil, L('err_forbidden'), 403
    end
    local q = Utils.trim(ctx.query.q or ''):lower()
    local ok, list = pcall(function() return exports.qbx_core:GetVehiclesByName() end)
    local out = {}
    if ok and type(list) == 'table' then
        for model, def in pairs(list) do
            model = tostring(model)
            if not Utils.contains(Config.VehicleBlacklist, model) then
                local name = type(def) == 'table' and def.name or model
                local brand = type(def) == 'table' and def.brand or ''
                local category = type(def) == 'table' and def.category or ''
                local text = ('%s %s (%s)%s'):format(brand or '', name or model, model, category ~= '' and (' - ' .. category) or '')
                text = text:gsub('^%s+', '')
                if q == '' or text:lower():find(q, 1, true) then
                    out[#out + 1] = { value = model, text = text }
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.text:lower() < b.text:lower() end)
    local total = #out
    while #out > 300 do table.remove(out) end
    return { rows = out, total = total }
end)
