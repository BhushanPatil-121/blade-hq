-- Game-side executors for player actions. Each returns (ok, message, details).
-- `t` is a target from Exec.target(): { citizenid, license, online, src, player }.

Exec = {}

local PERMANENT = 2147483647 -- Qbox "never expires" ban value

--- Look up a character and its online state. Returns nil when the citizenid does not exist.
function Exec.target(citizenid)
    local row = MySQL.single.await('SELECT citizenid, license, name, charinfo FROM players WHERE citizenid = ?', { citizenid })
    if not row then return nil end
    local player = Utils.onlineByCitizenId(citizenid)
    return {
        citizenid = row.citizenid, license = row.license, accountName = row.name,
        charname = Utils.charName(row.charinfo), online = player ~= nil,
        src = player and player.PlayerData.source or nil, player = player,
    }
end

--- Server id of the in-game player linked to the logged-in staff account, or nil + error.
function Exec.admin(staff)
    if not staff.linked_license or staff.linked_license == '' then return nil, L('err_admin_link') end
    for _, p in ipairs(Utils.onlinePlayers()) do
        if p.license == staff.linked_license then return p.source end
    end
    return nil, 'Your linked in-game player is not online'
end

--- Position of a player's ped (server side), or nil.
local function coordsOf(src)
    local ped = GetPlayerPed(src)
    if not ped or ped == 0 then return nil end
    local c = GetEntityCoords(ped)
    return { x = c.x, y = c.y, z = c.z }
end

--- Show an ox_lib notification to one player.
function Exec.notify(src, text, kind)
    TriggerClientEvent('ox_lib:notify', src, { description = text, type = kind or 'inform', duration = 8000 })
end

-- Moderation ---------------------------------------------------------------------------

function Exec.kick(t, reason)
    DropPlayer(t.src, 'You were kicked: ' .. reason)
    return true, 'Player kicked', { reason = reason }
end

function Exec.warn(t, reason)
    if t.online then Exec.notify(t.src, 'Warning from staff: ' .. reason, 'error') end
    return true, t.online and 'Warning sent' or 'Warning recorded (player offline)', { reason = reason }
end

--- Ban in Qbox's own `bans` table so qbx_core enforces it on connect. hours = nil means permanent.
function Exec.ban(t, reason, hours, staffName)
    local expire = hours and (os.time() + hours * 3600) or PERMANENT
    local discord, ip
    if t.online then
        discord = GetPlayerIdentifierByType(t.src, 'discord')
        ip = GetPlayerIdentifierByType(t.src, 'ip')
    else
        local d = MySQL.scalar.await("SELECT value FROM adminpanel_identifiers WHERE license = ? AND kind = 'discord' ORDER BY last_seen DESC LIMIT 1", { t.license })
        discord = d and ('discord:' .. d) or nil
    end
    MySQL.insert.await('INSERT INTO bans (name, license, discord, ip, reason, expire, bannedby) VALUES (?, ?, ?, ?, ?, ?, ?)',
        { (t.accountName or ''):sub(1, 50), t.license, discord, ip, reason, expire, (staffName or 'panel'):sub(1, 255) })
    if t.online then
        DropPlayer(t.src, ('You have been banned: %s'):format(reason))
    end
    return true, hours and ('Banned for %d hour(s)'):format(hours) or 'Banned permanently', { reason = reason, hours = hours }
end

function Exec.unban(t)
    local n = MySQL.update.await('DELETE FROM bans WHERE license = ?', { t.license })
    if n == 0 then return false, 'No active ban found for this account' end
    return true, 'Ban removed', { removed = n }
end

-- Health / state ---------------------------------------------------------------------------

function Exec.kill(t)
    TriggerClientEvent('blade_hq:client:kill', t.src)
    return true, 'Player killed'
end

--- Revive through qbx_medical (which also clears last stand).
function Exec.revive(t)
    if Shield then Shield.allow(t.src, 20) end
    TriggerClientEvent('qbx_medical:client:playerRevived', t.src)
    return true, 'Player revived'
end

function Exec.heal(t)
    TriggerClientEvent('qbx_medical:client:heal', t.src, 'full')
    TriggerClientEvent('blade_hq:client:heal', t.src)
    return true, 'Player healed'
end

function Exec.armor(t, amount)
    TriggerClientEvent('blade_hq:client:armor', t.src, amount)
    return true, ('Armor set to %d'):format(amount), { amount = amount }
end

function Exec.freeze(t, state)
    TriggerClientEvent('blade_hq:client:freeze', t.src, state)
    return true, state and 'Player frozen' or 'Player unfrozen', { frozen = state }
end

function Exec.message(t, text)
    Exec.notify(t.src, text, 'inform')
    return true, 'Message sent', { message = text }
end

-- Teleport ------------------------------------------------------------------------------------

function Exec.teleportTo(t, x, y, z)
    if Shield then Shield.allow(t.src, 15) end
    TriggerClientEvent('blade_hq:client:teleport', t.src, x, y, z)
    return true, 'Player teleported', { x = x, y = y, z = z }
end

--- Teleport the admin to the target player.
function Exec.gotoPlayer(adminSrc, t)
    local c = coordsOf(t.src)
    if not c then return false, 'Could not read the target position' end
    if Shield then Shield.allow(adminSrc, 15) end
    TriggerClientEvent('blade_hq:client:teleport', adminSrc, c.x, c.y, c.z)
    return true, 'Teleported to player'
end

--- Bring the target to the admin.
function Exec.bring(adminSrc, t)
    local c = coordsOf(adminSrc)
    if not c then return false, 'Could not read your position' end
    if Shield then Shield.allow(t.src, 15) end
    TriggerClientEvent('blade_hq:client:teleport', t.src, c.x, c.y, c.z)
    return true, 'Player brought to you'
end

-- Spectate / inventory / screenshot --------------------------------------------------------------

--- Start (t given) or stop (t nil) spectating for the admin.
function Exec.spectate(adminSrc, t)
    if not t then
        TriggerClientEvent('blade_hq:client:spectate', adminSrc, nil)
        return true, 'Stopped spectating'
    end
    local c = coordsOf(t.src)
    if not c then return false, 'Could not read the target position' end
    if Shield then Shield.allow(adminSrc, 30) end
    TriggerClientEvent('blade_hq:client:spectate', adminSrc, t.src, c)
    return true, 'Spectating (press Backspace in game to stop)'
end

--- Open the target's inventory in the admin's own game view.
function Exec.openInventory(adminSrc, t)
    local ok, err = pcall(function() exports.ox_inventory:forceOpenInventory(adminSrc, 'player', t.src) end)
    if not ok then return false, 'Could not open the inventory: ' .. tostring(err) end
    return true, 'Inventory opened in your game'
end

--- True when a supported screenshot resource (screencapture or screenshot-basic) is running.
function Exec.screenshotAvailable()
    return GetResourceState('screencapture') == 'started' or GetResourceState('screenshot-basic') == 'started'
end

--- Capture one frame of the target's screen. Supports `screencapture` and `screenshot-basic`.
--- opts: { maxWidth, maxHeight, quality }. Returns ok, message, dataUri.
function Exec.screenshot(t, opts)
    if not Exec.screenshotAvailable() then
        return false, 'Install screencapture or screenshot-basic to use screenshots and live watching'
    end
    opts = opts or {}
    local options = { encoding = 'webp', quality = opts.quality or 0.6, maxWidth = opts.maxWidth or 1280, maxHeight = opts.maxHeight or 720 }

    local p = promise.new()
    SetTimeout(8000, function() p:resolve(nil) end)
    local ok, err = pcall(function()
        if GetResourceState('screencapture') == 'started' then
            exports.screencapture:serverCapture(t.src, options, function(data) p:resolve(data) end, 'base64')
        else
            options.encoding = 'jpg'
            exports['screenshot-basic']:requestClientScreenshot(t.src, options, function(e, data) p:resolve((not e) and data or nil) end)
        end
    end)
    if not ok then return false, 'Screenshot request failed: ' .. tostring(err) end

    local data = Citizen.Await(p)
    if type(data) ~= 'string' or data == '' then return false, 'No screenshot received (timeout or client error)' end
    if data:sub(1, 5) ~= 'data:' then data = 'data:image/' .. options.encoding .. ';base64,' .. data end
    return true, 'Screenshot received', data
end

-- Jobs / gangs ------------------------------------------------------------------------------------

--- Set job (kind = 'job') or gang (kind = 'gang') for an ONLINE player.
function Exec.setGroup(t, kind, name, grade)
    local getter = kind == 'job' and 'GetJob' or 'GetGang'
    local def = exports.qbx_core[getter](exports.qbx_core, name)
    if not def then return false, ('Unknown %s "%s"'):format(kind, name) end
    if not def.grades or not def.grades[grade] then return false, ('%s has no grade %d'):format(name, grade) end
    local setter = kind == 'job' and 'SetJob' or 'SetGang'
    local ok = exports.qbx_core[setter](exports.qbx_core, t.src, name, grade)
    if not ok then return false, ('Could not set %s'):format(kind) end
    return true, ('%s set to %s (grade %d)'):format(kind, name, grade), { name = name, grade = grade }
end

-- Character wipe ---------------------------------------------------------------------------------

--- Permanently delete a character (qbx_core DeleteCharacter). Callers must enforce owner-only.
function Exec.wipe(t)
    exports.qbx_core:DeleteCharacter(t.citizenid)
    return true, 'Character deleted', { citizenid = t.citizenid }
end
