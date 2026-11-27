-- Reports damage taken and the local player's own death to the server.
-- The server validates everything; this script only supplies raw facts.

local HEAD_BONE = 31086
local lastHit = nil          -- { attacker, weapon, vehicle, bone, t }
local lastDamageSent = 0
local downed = false

--- Resolve a damaging entity to (server id, ped, isVehicle). Returns nil when not another player.
local function resolveAttacker(entity)
    if not entity or entity == 0 or not DoesEntityExist(entity) then return nil end
    local ped, isVehicle = entity, false
    if IsEntityAVehicle(entity) then
        ped = GetPedInVehicleSeat(entity, -1)
        isVehicle = true
    end
    if not ped or ped == 0 or not IsPedAPlayer(ped) then return nil end
    local index = NetworkGetPlayerIndexFromPed(ped)
    if index == -1 or index == PlayerId() then return nil end
    return GetPlayerServerId(index), ped, isVehicle
end

AddEventHandler('gameEventTriggered', function(name, args)
    if name ~= 'CEventNetworkEntityDamage' then return end
    local victim = args[1]
    if victim ~= PlayerPedId() then return end

    local serverId, attackerPed, isVehicle = resolveAttacker(args[2])
    if not serverId then
        lastHit = nil
        return
    end

    local hasBone, bone = GetPedLastDamageBone(victim)
    lastHit = {
        attacker = serverId,
        weapon = (not isVehicle) and GetSelectedPedWeapon(attackerPed) or nil,
        vehicle = isVehicle,
        bone = hasBone and bone or nil,
        t = GetGameTimer(),
    }

    -- throttle damage reports to 4 per second
    local now = GetGameTimer()
    if now - lastDamageSent >= 250 then
        lastDamageSent = now
        TriggerServerEvent('blade_hq:combat:report', {
            type = 'damage', attacker = lastHit.attacker, weapon = lastHit.weapon,
            vehicle = lastHit.vehicle, bone = lastHit.bone,
        })
    end
end)

--- True when qbx_medical says dead/last stand, or the ped is fatally injured.
local function isDown(ped)
    if IsPedFatallyInjured(ped) then return true end
    if GetResourceState('qbx_medical') == 'started' then
        local ok, result = pcall(function()
            return exports.qbx_medical:IsDead() or exports.qbx_medical:IsLaststand()
        end)
        if ok and result then return true end
    end
    return false
end

-- Report once per transition into the downed/dead state.
CreateThread(function()
    while true do
        Wait(500)
        local down = isDown(PlayerPedId())
        if down and not downed then
            downed = true
            local hit = lastHit
            if hit and GetGameTimer() - hit.t > 10000 then hit = nil end
            TriggerServerEvent('blade_hq:combat:report', {
                type = 'death',
                attacker = hit and hit.attacker or nil,
                weapon = hit and hit.weapon or nil,
                vehicle = hit and hit.vehicle or false,
                bone = hit and hit.bone or nil,
            })
            lastHit = nil
        elseif not down and downed then
            downed = false
        end
    end
end)
