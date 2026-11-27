-- Admin actions. Every route: permission check -> input validation -> limits -> executor -> audit log.
-- Target players are always addressed by citizenid; online players are changed through exports only.

local function reasonOf(b, minLen)
    local r = Utils.trim(b.reason or '')
    if #r < (minLen or 3) or #r > 200 then return nil end
    return r
end

local function numberIn(v, min, max)
    v = tonumber(v)
    if not v or v ~= v or v < min or v > max then return nil end
    return v
end

--- Maximum money / item amount the role may hand out.
local function limitFor(role, kind)
    local l = Config.MaxGiveAmounts[role]
    return l and l[kind] or 0
end

-- name -> { perm, online (target must be online), run(ctx, t, b) -> ok, msg, details }
local ACTIONS = {}

ACTIONS.kick = { perm = 'action.kick', online = true, run = function(ctx, t, b)
    local reason = reasonOf(b)
    if not reason then return false, 'A reason (3-200 chars) is required' end
    return Exec.kick(t, reason)
end }

ACTIONS.warn = { perm = 'action.kick', run = function(ctx, t, b)
    local reason = reasonOf(b)
    if not reason then return false, 'A reason (3-200 chars) is required' end
    return Exec.warn(t, reason)
end }

ACTIONS.ban = { perm = 'action.ban', run = function(ctx, t, b)
    local reason = reasonOf(b)
    if not reason then return false, 'A reason (3-200 chars) is required' end
    local hours
    if b.hours ~= nil and b.hours ~= '' and tonumber(b.hours) ~= 0 then
        hours = numberIn(b.hours, 1, 24 * 365 * 10)
        if not hours then return false, 'Invalid ban duration' end
        hours = math.floor(hours)
    end
    return Exec.ban(t, reason, hours, ctx.staff.username)
end }

ACTIONS.unban = { perm = 'action.ban', run = function(ctx, t) return Exec.unban(t) end }
ACTIONS.kill = { perm = 'action.kill', online = true, run = function(ctx, t) return Exec.kill(t) end }
ACTIONS.revive = { perm = 'action.heal', online = true, run = function(ctx, t) return Exec.revive(t) end }
ACTIONS.heal = { perm = 'action.heal', online = true, run = function(ctx, t) return Exec.heal(t) end }

ACTIONS.armor = { perm = 'action.heal', online = true, run = function(ctx, t, b)
    local amount = numberIn(b.amount, 0, 100)
    if not amount then return false, 'Armor must be 0-100' end
    return Exec.armor(t, math.floor(amount))
end }

ACTIONS.freeze = { perm = 'action.freeze', online = true, run = function(ctx, t, b)
    return Exec.freeze(t, b.state ~= false)
end }

ACTIONS.message = { perm = 'action.announce', online = true, run = function(ctx, t, b)
    local text = Utils.trim(b.message or '')
    if #text < 1 or #text > 300 then return false, 'Message must be 1-300 characters' end
    return Exec.message(t, text)
end }

ACTIONS.teleport = { perm = 'action.teleport', online = true, run = function(ctx, t, b)
    local x, y, z
    if b.location then
        for _, loc in ipairs(Config.SavedLocations) do
            if loc.name == b.location then x, y, z = loc.x, loc.y, loc.z end
        end
        if not x then return false, 'Unknown saved location' end
    else
        x, y, z = numberIn(b.x, -10000, 10000), numberIn(b.y, -10000, 10000), numberIn(b.z, -1000, 3000)
        if not (x and y and z) then return false, 'Invalid coordinates' end
    end
    return Exec.teleportTo(t, x, y, z)
end }

ACTIONS['goto'] = { perm = 'action.teleport', online = true, run = function(ctx, t)
    local admin, err = Exec.admin(ctx.staff)
    if not admin then return false, err end
    return Exec.gotoPlayer(admin, t)
end }

ACTIONS.bring = { perm = 'action.teleport', online = true, run = function(ctx, t)
    local admin, err = Exec.admin(ctx.staff)
    if not admin then return false, err end
    return Exec.bring(admin, t)
end }

ACTIONS.spectate = { perm = 'live.spectate', online = true, run = function(ctx, t, b)
    local admin, err = Exec.admin(ctx.staff)
    if not admin then return false, err end
    return Exec.spectate(admin, t)
end }

ACTIONS.openinventory = { perm = 'inventory.edit', online = true, run = function(ctx, t)
    local admin, err = Exec.admin(ctx.staff)
    if not admin then return false, err end
    return Exec.openInventory(admin, t)
end }

-- Items --------------------------------------------------------------------------------------

--- Validate and clamp an item count against the role limit.
local function itemCount(ctx, b)
    local n = numberIn(b.count, 1, 1000000)
    if not n then return nil, 'Invalid amount' end
    n = math.floor(n)
    if n > limitFor(ctx.staff.role, 'item') then
        return nil, ('Your role may handle at most %d items at once'):format(limitFor(ctx.staff.role, 'item'))
    end
    return n
end

ACTIONS.giveitem = { perm = 'action.giveitem', run = function(ctx, t, b)
    local count, err = itemCount(ctx, b)
    if not count then return false, err end
    local metadata
    if type(b.metadata) == 'table' then
        if #json.encode(b.metadata) > 2000 then return false, 'Metadata too large' end
        metadata = b.metadata
    end
    return Exec.giveItem(t, b.item, count, metadata, ctx.staff.username)
end }

ACTIONS.removeitem = { perm = 'action.removeitem', run = function(ctx, t, b)
    local n = numberIn(b.count, 1, 1000000)
    if not n then return false, 'Invalid amount' end
    return Exec.removeItem(t, b.item, math.floor(n), tonumber(b.slot), ctx.staff.username)
end }

--- Change the amount in one slot to a new value (removes or adds the difference).
ACTIONS.edititem = { perm = 'inventory.edit', run = function(ctx, t, b)
    local newCount, slot = numberIn(b.newCount, 0, 1000000), tonumber(b.slot)
    local inv = Inventory.get(t.citizenid)
    local current
    for _, i in ipairs(inv.items) do
        if i.slot == slot and i.name == b.item then current = i end
    end
    if not newCount or not current then return false, 'Item/slot not found' end
    newCount = math.floor(newCount)
    local diff = newCount - current.count
    if diff == 0 then return true, 'No change' end
    if diff > 0 then
        if not Auth.hasPermission(ctx.staff.role, 'action.giveitem') then return false, L('err_forbidden') end
        if diff > limitFor(ctx.staff.role, 'item') then return false, 'Above your role limit' end
        return Exec.giveItem(t, current.name, diff, current.metadata, ctx.staff.username)
    end
    if not Auth.hasPermission(ctx.staff.role, 'action.removeitem') then return false, L('err_forbidden') end
    return Exec.removeItem(t, current.name, -diff, slot, ctx.staff.username)
end }

ACTIONS.clearinventory = { perm = 'action.removeitem', run = function(ctx, t, b)
    if b.confirm ~= t.citizenid then return false, 'Type the citizenid to confirm' end
    return Exec.clearInventory(t, ctx.staff.username)
end }

-- Money / jobs ------------------------------------------------------------------------------------

ACTIONS.setmoney = { perm = 'action.setmoney', run = function(ctx, t, b)
    local amount = numberIn(b.amount, 0, 2000000000)
    if not amount then return false, 'Invalid amount' end
    amount = math.floor(amount)
    local reason = reasonOf(b)
    if not reason then return false, 'A reason (3-200 chars) is required' end
    if amount > limitFor(ctx.staff.role, 'money') then
        return false, ('Your role may handle at most $%d'):format(limitFor(ctx.staff.role, 'money'))
    end
    return Exec.money(t, b.op, b.account, amount, ('panel:%s: %s'):format(ctx.staff.username, reason))
end }

ACTIONS.setjob = { perm = 'action.setjob', online = true, run = function(ctx, t, b)
    local kind = b.kind == 'gang' and 'gang' or 'job'
    local name = Utils.ident(b.name, 50)
    local grade = numberIn(b.grade, 0, 100)
    if not name or not grade then return false, 'Invalid name or grade' end
    return Exec.setGroup(t, kind, name, math.floor(grade))
end }

-- Vehicles ----------------------------------------------------------------------------------------

ACTIONS.givecar = { perm = 'action.givecar', run = function(ctx, t, b)
    return Exec.giveCar(t, b.model, b.plate and Utils.trim(b.plate) or nil)
end }

ACTIONS.spawncar = { perm = 'action.spawncar', online = true, run = function(ctx, t, b)
    -- spawns the car next to the target player (use /api/action/spawnself for the admin's own car)
    local ok, msg, details = Exec.spawnCar(t.src, b.model)
    if ok then
        Activity.log(t.citizenid, t.license, 'vehicle_spawn', { model = details.model, via = 'panel:' .. ctx.staff.username })
    end
    return ok, msg, details
end }

ACTIONS.deleteworldcar = { perm = 'action.spawncar', online = true, run = function(ctx, t) return Exec.deleteWorld(t) end }

ACTIONS.deleteownedcar = { perm = 'action.givecar', run = function(ctx, t, b)
    local id = tonumber(b.vehicleId)
    if not id then return false, 'Invalid vehicle' end
    local owner = MySQL.scalar.await('SELECT citizenid FROM player_vehicles WHERE id = ?', { id })
    if owner ~= t.citizenid then return false, 'That vehicle does not belong to this character' end
    return Exec.deleteOwned(id)
end }

-- Wipe (owner only) -----------------------------------------------------------------------------------

ACTIONS.wipe = { perm = 'staff.manage', run = function(ctx, t, b)
    if ctx.staff.role ~= 'owner' then return false, 'Only an owner can wipe a character' end
    if b.confirm ~= t.citizenid then return false, 'Type the citizenid to confirm' end
    return Exec.wipe(t)
end }

-- Registration ------------------------------------------------------------------------------------------

for name, def in pairs(ACTIONS) do
    Http.route('POST', '/api/action/' .. name, { perm = def.perm }, function(ctx)
        if not Http.rateLimit('act:' .. ctx.staff.staff_id, 60, 60) then return nil, L('err_rate_limited'), 429 end

        local b = ctx.body or {}
        local cid = Utils.ident(b.citizenid, 50)
        if not cid then return nil, L('err_bad_request'), 400 end
        local t = Exec.target(cid)
        if not t then return nil, L('err_target'), 404, 'target_not_found' end
        if def.online and not t.online then return nil, L('err_offline'), 409, 'offline_target' end

        local ok, msg, details = def.run(ctx, t, b)
        if not ok then return nil, msg, 400, 'action_failed' end

        Audit.log(ctx.staff, name, { citizenid = t.citizenid, license = t.license }, details, ctx.ip)
        return { message = msg }
    end)
end

-- Server-wide spawn for the admin (no target player needed)
Http.route('POST', '/api/action/spawnself', { perm = 'action.spawncar' }, function(ctx)
    if not Http.rateLimit('act:' .. ctx.staff.staff_id, 60, 60) then return nil, L('err_rate_limited'), 429 end
    local admin, err = Exec.admin(ctx.staff)
    if not admin then return nil, err, 400 end
    local ok, msg, details = Exec.spawnCar(admin, (ctx.body or {}).model)
    if not ok then return nil, msg, 400 end
    Audit.log(ctx.staff, 'spawncar_self', nil, details, ctx.ip)
    Activity.log(nil, ctx.staff.linked_license, 'vehicle_spawn', { model = details.model, via = 'panel:' .. ctx.staff.username })
    return { message = msg }
end)

-- Stop spectating (admin only, no target)
Http.route('POST', '/api/action/stopspectate', { perm = 'live.spectate' }, function(ctx)
    local admin, err = Exec.admin(ctx.staff)
    if not admin then return nil, err, 400 end
    Exec.spectate(admin, nil)
    return { message = 'Stopped spectating' }
end)

-- Web watch sessions: who is watching whom from the Live/Watch wall pages right now (not persisted,
-- only used to show "N staff are watching" and to close out the audit log row when a session ends).
Watch = { active = {} } -- key: staffId .. ':' .. citizenid -> { logId, staffId, citizenid, license, startedAt, lastSeen }

local function watchKey(staffId, citizenid) return staffId .. ':' .. citizenid end

--- End one watch session: writes the duration onto its existing audit log row.
local function endWatch(key)
    local w = Watch.active[key]
    if not w then return end
    Watch.active[key] = nil
    local seconds = os.time() - w.startedAt
    MySQL.update('UPDATE adminpanel_admin_logs SET details = JSON_SET(COALESCE(details, "{}"), "$.seconds", ?) WHERE id = ?', { seconds, w.logId })
end

-- Sessions idle for longer than this (no new frame requested) are considered ended, in case the
-- browser tab was closed without a clean "stop" call.
local WATCH_IDLE_SECONDS = 20
CreateThread(function()
    while true do
        Wait(10000)
        local now = os.time()
        for key, w in pairs(Watch.active) do
            if now - w.lastSeen > WATCH_IDLE_SECONDS then endWatch(key) end
        end
    end
end)

AddEventHandler('onResourceStop', function(name)
    if name ~= GetCurrentResourceName() then return end
    for key in pairs(Watch.active) do endWatch(key) end
end)

-- Web spectate: the browser asks for one frame at a time (smaller and faster than a screenshot).
-- The first frame opens a watch session (one audit log row); every frame after that just keeps it alive.
-- A dedicated "stop" call (or the idle timeout above) closes it and records how long it lasted.
Http.route('POST', '/api/action/watchframe', { perm = 'live.spectate', rate = { limit = 1500, seconds = 60 } }, function(ctx)
    if not Http.rateLimit('watch:' .. ctx.staff.staff_id, 1500, 60) then return nil, L('err_rate_limited'), 429 end
    local b = ctx.body or {}
    local cid = Utils.ident(b.citizenid, 50)
    local t = cid and Exec.target(cid)
    if not t then return nil, L('err_target'), 404 end
    if not t.online then return nil, L('err_offline'), 409 end
    local PRESETS = {
        smooth = { maxWidth = 640, maxHeight = 360, quality = 0.4 },
        balanced = { maxWidth = 960, maxHeight = 540, quality = 0.5 },
        hd = { maxWidth = 1280, maxHeight = 720, quality = 0.65 },
    }
    local ok, msg, data = Exec.screenshot(t, PRESETS[b.q] or PRESETS.balanced)
    if not ok then return nil, msg, 400 end

    local key = watchKey(ctx.staff.staff_id, t.citizenid)
    local w = Watch.active[key]
    if w then
        w.lastSeen = os.time()
    else
        local logId = Audit.log(ctx.staff, 'web_spectate', { citizenid = t.citizenid, license = t.license }, { seconds = 0 }, ctx.ip)
        Watch.active[key] = { logId = logId, staffId = ctx.staff.staff_id, citizenid = t.citizenid, startedAt = os.time(), lastSeen = os.time() }
    end
    return { image = data }
end)

--- Explicit "stop watching" from the Watch wall / Live view (closing a tile, leaving the page cleanly).
Http.route('POST', '/api/action/stopwatchframe', { perm = 'live.spectate' }, function(ctx)
    local cid = Utils.ident((ctx.body or {}).citizenid, 50)
    if not cid then return nil, L('err_bad_request'), 400 end
    endWatch(watchKey(ctx.staff.staff_id, cid))
    return { done = true }
end)

-- Screenshot returns image data, so it has its own route
Http.route('POST', '/api/action/screenshot', { perm = 'live.spectate' }, function(ctx)
    if not Http.rateLimit('shot:' .. ctx.staff.staff_id, 10, 60) then return nil, L('err_rate_limited'), 429 end
    local cid = Utils.ident((ctx.body or {}).citizenid, 50)
    local t = cid and Exec.target(cid)
    if not t then return nil, L('err_target'), 404 end
    if not t.online then return nil, L('err_offline'), 409 end
    local ok, msg, data = Exec.screenshot(t)
    if not ok then return nil, msg, 400 end
    Audit.log(ctx.staff, 'screenshot', { citizenid = t.citizenid, license = t.license }, nil, ctx.ip)
    return { message = msg, image = data }
end)
