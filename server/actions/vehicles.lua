-- Game-side executors for vehicles.

--- Validate a vehicle model name against Config.VehicleBlacklist and qbx_core's vehicle list.
local function checkModel(model)
    if type(model) ~= 'string' or not model:match('^[%w_]+$') or #model > 40 then return false, 'Invalid model name' end
    model = model:lower()
    if Utils.contains(Config.VehicleBlacklist, model) then return false, 'This vehicle is blacklisted' end
    local ok, list = pcall(function() return exports.qbx_core:GetVehiclesByName() end)
    if ok and type(list) == 'table' and next(list) ~= nil and not list[model] then
        return false, 'Unknown vehicle model (not in qbx_core vehicles)'
    end
    return true, model
end

--- Generate a plate that is not in player_vehicles yet (8 chars A-Z0-9).
local function uniquePlate()
    local chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'
    for _ = 1, 20 do
        local plate = ''
        for _ = 1, 8 do
            local i = math.random(1, #chars)
            plate = plate .. chars:sub(i, i)
        end
        if not MySQL.scalar.await('SELECT 1 FROM player_vehicles WHERE plate = ?', { plate }) then return plate end
    end
    return nil
end

--- Spawn a vehicle in the world next to `forSrc` and put them in the driver seat (qbx.spawnVehicle).
function Exec.spawnCar(forSrc, model)
    local ok, result = checkModel(model)
    if not ok then return false, result end
    model = result

    local spawned, netId, vehicle = pcall(function()
        return qbx.spawnVehicle({ model = model, spawnSource = GetPlayerPed(forSrc), warp = true })
    end)
    if not spawned then return false, 'Could not spawn the vehicle: ' .. tostring(netId) end
    if GetResourceState('qbx_vehiclekeys') == 'started' and vehicle then
        pcall(function() exports.qbx_vehiclekeys:GiveKeys(forSrc, vehicle) end)
    end
    return true, ('Spawned %s'):format(model), { model = model }
end

--- Give a vehicle to a character by inserting a row in player_vehicles (works offline too).
function Exec.giveCar(t, model, plate)
    local ok, result = checkModel(model)
    if not ok then return false, result end
    model = result

    if plate then
        plate = plate:upper()
        if not plate:match('^[A-Z0-9 ]+$') or #plate > 8 then return false, 'Invalid plate (max 8 letters/digits)' end
        if MySQL.scalar.await('SELECT 1 FROM player_vehicles WHERE plate = ?', { plate }) then
            return false, 'That plate is already in use'
        end
    else
        plate = uniquePlate()
        if not plate then return false, 'Could not generate a unique plate' end
    end

    MySQL.insert.await([[
        INSERT INTO player_vehicles (license, citizenid, vehicle, hash, mods, plate, garage, state, fuel, engine, body)
        VALUES (?, ?, ?, ?, '{}', ?, ?, 1, 100, 1000, 1000)
    ]], { t.license, t.citizenid, model, tostring(GetHashKey(model)), plate, Config.DefaultGarage })
    Activity.log(t.citizenid, t.license, 'vehicle_spawn', { model = model, plate = plate, via = 'panel:give' })
    return true, ('Gave %s (plate %s) to the garage "%s"'):format(model, plate, Config.DefaultGarage),
        { model = model, plate = plate }
end

--- Remove a vehicle from a player's ownership (deletes the player_vehicles row).
function Exec.deleteOwned(vehicleId)
    local row = MySQL.single.await('SELECT citizenid, license, plate, vehicle FROM player_vehicles WHERE id = ?', { vehicleId })
    if not row then return false, 'Vehicle not found' end
    MySQL.update.await('DELETE FROM player_vehicles WHERE id = ?', { vehicleId })
    return true, ('Removed %s (%s) from ownership'):format(row.vehicle, row.plate), row
end

--- Delete the vehicle the target is currently in (or driving) from the world.
function Exec.deleteWorld(t)
    local ped = GetPlayerPed(t.src)
    local veh = (ped and ped ~= 0) and GetVehiclePedIsIn(ped, false) or 0
    if not veh or veh == 0 then return false, 'The player is not in a vehicle' end
    DeleteEntity(veh)
    return true, 'Vehicle deleted from the world'
end
