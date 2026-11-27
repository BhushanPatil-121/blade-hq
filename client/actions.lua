-- Client side of panel actions. These events are only ever triggered by the server, after the
-- server has checked the staff member's permission. Values are clamped here as a second guard.

RegisterNetEvent('blade_hq:client:kill', function()
    SetEntityHealth(PlayerPedId(), 0)
end)

RegisterNetEvent('blade_hq:client:heal', function()
    local ped = PlayerPedId()
    SetEntityHealth(ped, GetEntityMaxHealth(ped))
    ClearPedBloodDamage(ped)
end)

RegisterNetEvent('blade_hq:client:armor', function(amount)
    amount = tonumber(amount) or 0
    SetPedArmour(PlayerPedId(), math.max(0, math.min(100, math.floor(amount))))
end)

RegisterNetEvent('blade_hq:client:freeze', function(state)
    local ped = PlayerPedId()
    local frozen = state == true
    FreezeEntityPosition(ped, frozen)
    local veh = GetVehiclePedIsIn(ped, false)
    if veh ~= 0 then FreezeEntityPosition(veh, frozen) end
end)

RegisterNetEvent('blade_hq:client:teleport', function(x, y, z)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y and z) then return end
    local ped = PlayerPedId()
    local entity = ped
    local veh = GetVehiclePedIsIn(ped, false)
    if veh ~= 0 and GetPedInVehicleSeat(veh, -1) == ped then entity = veh end
    DoScreenFadeOut(200)
    Wait(250)
    RequestCollisionAtCoord(x, y, z)
    SetEntityCoords(entity, x, y, z, false, false, false, false)
    local waited = 0
    while not HasCollisionLoadedAroundEntity(entity) and waited < 3000 do
        Wait(50)
        waited = waited + 50
    end
    DoScreenFadeIn(300)
end)

-- Spectate -----------------------------------------------------------------------------------------

local spectating = false
local savedCoords

--- Leave spectator mode and return to where the admin was.
local function stopSpectate()
    if not spectating then return end
    spectating = false
    local ped = PlayerPedId()
    NetworkSetInSpectatorMode(false, ped)
    SetEntityVisible(ped, true, false)
    SetEntityCollision(ped, true, true)
    FreezeEntityPosition(ped, false)
    if savedCoords then
        SetEntityCoords(ped, savedCoords.x, savedCoords.y, savedCoords.z, false, false, false, false)
    end
end

RegisterNetEvent('blade_hq:client:spectate', function(targetSrc, coords)
    if targetSrc == nil then return stopSpectate() end
    targetSrc = tonumber(targetSrc)
    if not targetSrc or type(coords) ~= 'table' then return end
    if spectating then stopSpectate() end

    local ped = PlayerPedId()
    savedCoords = GetEntityCoords(ped)
    spectating = true
    SetEntityVisible(ped, false, false)
    SetEntityCollision(ped, false, false)
    FreezeEntityPosition(ped, true)
    -- move next to the target so the game streams them in
    SetEntityCoords(ped, coords.x + 0.0, coords.y + 0.0, coords.z - 5.0, false, false, false, false)

    CreateThread(function()
        local waited = 0
        local targetPed = 0
        while spectating and waited < 6000 do
            local idx = GetPlayerFromServerId(targetSrc)
            if idx ~= -1 then
                targetPed = GetPlayerPed(idx)
                if targetPed ~= 0 and DoesEntityExist(targetPed) then break end
            end
            Wait(100)
            waited = waited + 100
        end
        if not spectating then return end
        if targetPed == 0 then return stopSpectate() end

        NetworkSetInSpectatorMode(true, targetPed)
        while spectating do
            Wait(0)
            local idx = GetPlayerFromServerId(targetSrc)
            if idx == -1 or not DoesEntityExist(GetPlayerPed(idx)) then break end
            SetTextFont(4)
            SetTextScale(0.0, 0.4)
            SetTextOutline()
            BeginTextCommandDisplayText('STRING')
            AddTextComponentSubstringPlayerName('Spectating - press BACKSPACE to stop')
            EndTextCommandDisplayText(0.5, 0.92)
            if IsControlJustPressed(0, 177) then break end
        end
        stopSpectate()
    end)
end)

AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then stopSpectate() end
end)
