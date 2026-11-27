-- Staff account management (owner-level: permission staff.manage).

--- Count enabled owners, optionally excluding one account id.
local function ownerCount(exceptId)
    return MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_staff WHERE role = 'owner' AND disabled = 0 AND id <> ?",
        { exceptId or 0 }) or 0
end

--- Load a staff row by id.
local function getStaff(id)
    return MySQL.single.await('SELECT id, username, role, disabled FROM adminpanel_staff WHERE id = ?', { id })
end

--- Only an owner may change owner accounts or hand out the owner role.
local function mayTouch(actor, targetRole, newRole)
    if actor.role == 'owner' then return true end
    return targetRole ~= 'owner' and newRole ~= 'owner'
end

Http.route('GET', '/api/staff', { perm = 'staff.manage' }, function()
    local rows = MySQL.query.await([[
        SELECT s.id, s.username, s.role, s.linked_license, s.totp_enabled, s.disabled,
               UNIX_TIMESTAMP(s.last_login) AS last_login, UNIX_TIMESTAMP(s.created_at) AS created_at,
               (SELECT COUNT(*) FROM adminpanel_sessions x WHERE x.staff_id = s.id AND x.expires_at > NOW()) AS sessions,
               (SELECT COUNT(*) FROM adminpanel_admin_logs a WHERE a.staff_id = s.id) AS actions,
               (SELECT COALESCE(SUM(total_seconds), 0) FROM adminpanel_playtime pt WHERE pt.license = s.linked_license) AS playtime
        FROM adminpanel_staff s ORDER BY s.id
    ]]) or {}
    local roles = {}
    for name in pairs(Config.Roles) do roles[#roles + 1] = name end
    table.sort(roles)
    return { rows = rows, roles = roles }
end)

Http.route('POST', '/api/staff/create', { perm = 'staff.manage' }, function(ctx)
    local b = ctx.body or {}
    if not Config.Roles[b.role] then return nil, 'Unknown role', 400 end
    if not mayTouch(ctx.staff, nil, b.role) then return nil, L('err_forbidden'), 403 end
    local password = Crypto.randomPassword(16)
    local ok, id, err = pcall(Auth.createStaff, b.username, password, b.role, true)
    if not ok then return nil, 'That username is already taken', 400 end
    if not id then return nil, err, 400 end
    Audit.log(ctx.staff, 'staff_create', nil, { username = Auth.cleanUsername(b.username), role = b.role }, ctx.ip)
    return { id = id, password = password }
end)

Http.route('POST', '/api/staff/update', { perm = 'staff.manage' }, function(ctx)
    local b = ctx.body or {}
    local target = getStaff(tonumber(b.id))
    if not target then return nil, L('err_not_found'), 404 end
    local newRole = b.role or target.role
    if not Config.Roles[newRole] then return nil, 'Unknown role', 400 end
    if not mayTouch(ctx.staff, target.role, newRole) then return nil, L('err_forbidden'), 403 end

    local disabled = (b.disabled == true) and 1 or ((b.disabled == false) and 0 or target.disabled)
    if target.id == ctx.staff.staff_id and (disabled == 1 or newRole ~= target.role) then
        return nil, 'You cannot change your own role or disable yourself', 400
    end
    if target.role == 'owner' and (newRole ~= 'owner' or disabled == 1) and ownerCount(target.id) == 0 then
        return nil, 'At least one active owner is required', 400
    end

    MySQL.update.await('UPDATE adminpanel_staff SET role = ?, disabled = ? WHERE id = ?', { newRole, disabled, target.id })
    if b.reset2fa then
        MySQL.update.await('UPDATE adminpanel_staff SET totp_enabled = 0, totp_secret = NULL WHERE id = ?', { target.id })
    end
    if disabled == 1 or newRole ~= target.role or b.reset2fa then
        MySQL.update.await('DELETE FROM adminpanel_sessions WHERE staff_id = ?', { target.id })
    end
    Audit.log(ctx.staff, 'staff_update', nil, { username = target.username, role = newRole, disabled = disabled, reset2fa = b.reset2fa == true }, ctx.ip)
    return { done = true }
end)

Http.route('POST', '/api/staff/reset-password', { perm = 'staff.manage' }, function(ctx)
    local target = getStaff(tonumber((ctx.body or {}).id))
    if not target then return nil, L('err_not_found'), 404 end
    if not mayTouch(ctx.staff, target.role, target.role) then return nil, L('err_forbidden'), 403 end
    local password = Crypto.randomPassword(16)
    MySQL.update.await('UPDATE adminpanel_staff SET password_hash = ?, must_change_password = 1 WHERE id = ?',
        { Crypto.hashPassword(password), target.id })
    MySQL.update.await('DELETE FROM adminpanel_sessions WHERE staff_id = ?', { target.id })
    Audit.log(ctx.staff, 'staff_reset_password', nil, { username = target.username }, ctx.ip)
    return { password = password }
end)

Http.route('POST', '/api/staff/delete', { perm = 'staff.manage' }, function(ctx)
    local target = getStaff(tonumber((ctx.body or {}).id))
    if not target then return nil, L('err_not_found'), 404 end
    if target.id == ctx.staff.staff_id then return nil, 'You cannot delete yourself', 400 end
    if not mayTouch(ctx.staff, target.role, target.role) then return nil, L('err_forbidden'), 403 end
    if target.role == 'owner' and ownerCount(target.id) == 0 then return nil, 'At least one active owner is required', 400 end
    MySQL.update.await('DELETE FROM adminpanel_sessions WHERE staff_id = ?', { target.id })
    MySQL.update.await('DELETE FROM adminpanel_staff WHERE id = ?', { target.id })
    Audit.log(ctx.staff, 'staff_delete', nil, { username = target.username }, ctx.ip)
    return { done = true }
end)

-- Self-service linking: the panel shows a short-lived code, the staff member types /panellink CODE in game.
-- Only the person who is logged in to the panel can create a code, so nobody can link someone else's character.
local linkCodes = {}   -- code -> { staffId, username, expires }
local linkTries = {}   -- source -> { sec, count }

Http.route('POST', '/api/link-code', {}, function(ctx)
    for code, entry in pairs(linkCodes) do
        if entry.staffId == ctx.staff.staff_id or entry.expires < os.time() then linkCodes[code] = nil end
    end
    local code = Crypto.randomPassword(6):upper()
    linkCodes[code] = { staffId = ctx.staff.staff_id, username = ctx.staff.username, expires = os.time() + 300 }
    return { code = code, command = '/panellink ' .. code, seconds = 300 }
end)

Http.route('POST', '/api/unlink', {}, function(ctx)
    MySQL.update.await('UPDATE adminpanel_staff SET linked_license = NULL WHERE id = ?', { ctx.staff.staff_id })
    return { linked = false }
end)

RegisterCommand('panellink', function(src, args)
    if src == 0 then return end
    local now = os.time()
    local t = linkTries[src]
    if not t or t.sec ~= now // 60 then t = { sec = now // 60, count = 0 }; linkTries[src] = t end
    t.count = t.count + 1
    if t.count > 5 then return Exec.notify(src, 'Too many attempts, wait a minute.', 'error') end

    local code = tostring(args[1] or ''):upper()
    local entry = linkCodes[code]
    if not entry or entry.expires < now then
        return Exec.notify(src, 'Invalid or expired code. Create a new one in the panel (Settings).', 'error')
    end
    local ch = Utils.getCharacter(src)
    local license = ch and ch.license or GetPlayerIdentifierByType(src, 'license2') or GetPlayerIdentifierByType(src, 'license')
    if not license then return Exec.notify(src, 'Could not read your license.', 'error') end

    linkCodes[code] = nil
    MySQL.update.await('UPDATE adminpanel_staff SET linked_license = ? WHERE id = ?', { license, entry.staffId })
    Audit.log({ staff_id = entry.staffId, username = entry.username }, 'staff_link', { license = license }, { via = 'panellink' })
    Exec.notify(src, ('Linked to panel account "%s".'):format(entry.username), 'success')
end, false)

--- Link a staff account to the in-game player with the given server id (or unlink when source is empty).
Http.route('POST', '/api/staff/link', { perm = 'staff.manage' }, function(ctx)
    local b = ctx.body or {}
    local target = getStaff(tonumber(b.id))
    if not target then return nil, L('err_not_found'), 404 end
    if not mayTouch(ctx.staff, target.role, target.role) then return nil, L('err_forbidden'), 403 end

    local license
    if b.source ~= nil and b.source ~= '' then
        local src = tonumber(b.source)
        for _, p in ipairs(Utils.onlinePlayers()) do
            if p.source == src then license = p.license end
        end
        if not license then return nil, L('err_target'), 404 end
    end
    MySQL.update.await('UPDATE adminpanel_staff SET linked_license = ? WHERE id = ?', { license, target.id })
    Audit.log(ctx.staff, 'staff_link', { license = license }, { username = target.username }, ctx.ip)
    return { linked = license ~= nil }
end)
