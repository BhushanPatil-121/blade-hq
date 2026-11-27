-- Shield client script: heartbeat plus a few cheap checks that only report facts about the local player.
-- The server decides what to do with them (strikes, bypass for staff, punishment).
-- A cheater can block this script; the server notices the missing heartbeat.

local watched = {}
local counters = { noclip = 0, invisible = 0 }

local function report(kind, data)
    TriggerServerEvent('blade_hq:shield:client', kind, data)
end

-- Ask the server which resources to watch, then keep the heartbeat going.
CreateThread(function()
    while not NetworkIsPlayerActive(PlayerId()) do Wait(500) end
    TriggerServerEvent('blade_hq:shield:hello')
    while true do
        TriggerServerEvent('blade_hq:shield:hb')
        Wait(10000)
    end
end)

RegisterNetEvent('blade_hq:shield:config', function(cfg)
    watched = {}
    if type(cfg) == 'table' and type(cfg.watched) == 'table' then
        for _, name in ipairs(cfg.watched) do watched[name] = true end
    end
end)

AddEventHandler('onClientResourceStop', function(name)
    if watched[name] then report('stopped', name) end
end)

--- True while the ped is doing something that legitimately keeps it off the ground or out of sight.
local function exempt(ped)
    return IsPedInAnyVehicle(ped, true) or IsEntityDead(ped) or IsPedRagdoll(ped) or IsPedFalling(ped)
        or IsPedJumping(ped) or IsPedClimbing(ped) or IsPedSwimming(ped) or IsPedSwimmingUnderWater(ped)
        or IsPedInParachuteFreeFall(ped) or GetPedParachuteState(ped) > 0 or IsEntityAttached(ped)
        or IsCutsceneActive() or IsPlayerSwitchInProgress() or IsPedGettingUp(ped)
end

-- Noclip / flying on foot and invisibility, checked once a second.
CreateThread(function()
    while true do
        Wait(1000)
        local ped = PlayerPedId()
        if exempt(ped) then
            counters.noclip, counters.invisible = 0, 0
        else
            if GetEntityHeightAboveGround(ped) > 4.0 then
                counters.noclip = counters.noclip + 1
                if counters.noclip % 5 == 0 then report('noclip') end
            else
                counters.noclip = 0
            end

            if not IsEntityVisible(ped) then
                counters.invisible = counters.invisible + 1
                if counters.invisible % 8 == 0 then report('invisible') end
            else
                counters.invisible = 0
            end
        end
    end
end)

-- Resources this client knows about; the server reports names it does not have itself.
CreateThread(function()
    Wait(30000)
    while true do
        local names = {}
        for i = 0, GetNumResources() - 1 do
            local name = GetResourceByFindIndex(i)
            if name then names[#names + 1] = name end
        end
        report('resources', names)
        Wait(120000)
    end
end)
