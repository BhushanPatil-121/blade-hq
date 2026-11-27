-- Flags review queue and the in-game report (ticket) system.

Reports = {}

-- Flags ------------------------------------------------------------------------------------

Http.route('GET', '/api/flags', { perm = 'flags.manage' }, function(ctx)
    local q = ctx.query
    local paging = Utils.paging(q, { id = 'f.id', severity = 'f.severity', created_at = 'f.created_at' }, 'id')
    local where, params = { '1=1' }, {}
    if q.resolved == '1' then where[#where + 1] = 'f.resolved = 1' else where[#where + 1] = 'f.resolved = 0' end
    if q.type and q.type:match('^[%w_]+$') then
        where[#where + 1] = 'f.type = ?'
        params[#params + 1] = q.type
    end
    local whereSql = table.concat(where, ' AND ')
    local total = MySQL.scalar.await(('SELECT COUNT(*) FROM adminpanel_flags f WHERE %s'):format(whereSql), params) or 0
    local listParams = { table.unpack(params) }
    listParams[#listParams + 1], listParams[#listParams + 2] = paging.limit, paging.offset
    local rows = MySQL.query.await(([[
        SELECT f.id, f.citizenid, f.type, f.severity, f.details, f.resolved, f.assigned_staff, s.username AS assigned,
               UNIX_TIMESTAMP(f.created_at) AS created_at
        FROM adminpanel_flags f LEFT JOIN adminpanel_staff s ON s.id = f.assigned_staff
        WHERE %s ORDER BY %s LIMIT ? OFFSET ?
    ]]):format(whereSql, paging.order), listParams) or {}
    local cids = {}
    for _, r in ipairs(rows) do r.details = Utils.decode(r.details, {}); cids[#cids + 1] = r.citizenid end
    return { rows = rows, total = total, page = paging.page, limit = paging.limit, names = Utils.charNames(cids) }
end)

Http.route('POST', '/api/flags/resolve', { perm = 'flags.manage' }, function(ctx)
    local b = ctx.body or {}
    local id = tonumber(b.id)
    if not id then return nil, L('err_bad_request'), 400 end
    local flag = MySQL.single.await('SELECT citizenid, type FROM adminpanel_flags WHERE id = ?', { id })
    if not flag then return nil, L('err_not_found'), 404 end
    MySQL.update.await('UPDATE adminpanel_flags SET resolved = ? WHERE id = ?', { b.reopen and 0 or 1, id })

    local note = Utils.trim(b.note or '')
    if note ~= '' and flag.citizenid then
        local license = MySQL.scalar.await('SELECT license FROM players WHERE citizenid = ?', { flag.citizenid })
        MySQL.insert('INSERT INTO adminpanel_notes (license, citizenid, staff_id, note) VALUES (?, ?, ?, ?)',
            { license, flag.citizenid, ctx.staff.staff_id, ('[flag %s] %s'):format(flag.type, note:sub(1, 900)) })
    end
    Audit.log(ctx.staff, b.reopen and 'flag_reopen' or 'flag_resolve', { citizenid = flag.citizenid }, { id = id, type = flag.type }, ctx.ip)
    return { done = true }
end)

--- Staff members that flags/reports can be assigned to (id + username only).
Http.route('GET', '/api/staff/options', {}, function(ctx)
    local role = ctx.staff.role
    if not (Auth.hasPermission(role, 'flags.manage') or Auth.hasPermission(role, 'reports.manage')) then
        return nil, L('err_forbidden'), 403
    end
    return { rows = MySQL.query.await('SELECT id, username FROM adminpanel_staff WHERE disabled = 0 ORDER BY username') or {} }
end)

--- Validate an assignee id (nil = unassign). Returns id|nil, ok.
local function assignee(value)
    if value == nil or value == false then return nil, true end
    local id = tonumber(value)
    if not id then return nil, false end
    local exists = MySQL.scalar.await('SELECT 1 FROM adminpanel_staff WHERE id = ? AND disabled = 0', { id })
    return id, exists ~= nil
end

Http.route('POST', '/api/flags/assign', { perm = 'flags.manage' }, function(ctx)
    local b = ctx.body or {}
    local id = tonumber(b.id)
    local staffId, ok = assignee(b.staffId)
    if not id or not ok then return nil, L('err_bad_request'), 400 end
    local flag = MySQL.single.await('SELECT citizenid, type FROM adminpanel_flags WHERE id = ?', { id })
    if not flag then return nil, L('err_not_found'), 404 end
    -- (never put a nil in a parameter list: Lua arrays cannot hold holes)
    if staffId then
        MySQL.update.await('UPDATE adminpanel_flags SET assigned_staff = ? WHERE id = ?', { staffId, id })
    else
        MySQL.update.await('UPDATE adminpanel_flags SET assigned_staff = NULL WHERE id = ?', { id })
    end
    Audit.log(ctx.staff, 'flag_assign', { citizenid = flag.citizenid }, { id = id, staffId = staffId }, ctx.ip)
    return { done = true }
end)

Http.route('POST', '/api/reports/assign', { perm = 'reports.manage' }, function(ctx)
    local b = ctx.body or {}
    local id = tonumber(b.id)
    local staffId, ok = assignee(b.staffId)
    if not id or not ok then return nil, L('err_bad_request'), 400 end
    local report = MySQL.single.await('SELECT reporter_cid FROM adminpanel_reports WHERE id = ?', { id })
    if not report then return nil, L('err_not_found'), 404 end
    if staffId then
        MySQL.update.await("UPDATE adminpanel_reports SET assigned_staff = ?, status = IF(status = 'closed', 'closed', 'claimed') WHERE id = ?",
            { staffId, id })
    else
        MySQL.update.await("UPDATE adminpanel_reports SET assigned_staff = NULL, status = IF(status = 'closed', 'closed', 'open') WHERE id = ?", { id })
    end
    Audit.log(ctx.staff, 'report_assign', { citizenid = report.reporter_cid }, { id = id, staffId = staffId }, ctx.ip)
    return { done = true }
end)

-- Reports ----------------------------------------------------------------------------------

Http.route('GET', '/api/reports', { perm = 'reports.manage' }, function(ctx)
    local q = ctx.query
    local paging = Utils.paging(q, { id = 'r.id', created_at = 'r.created_at' }, 'id')
    local where, params = { '1=1' }, {}
    local status = q.status
    if status == 'open' or status == 'claimed' or status == 'closed' then
        where[#where + 1] = 'r.status = ?'
        params[#params + 1] = status
    end
    local whereSql = table.concat(where, ' AND ')
    local total = MySQL.scalar.await(('SELECT COUNT(*) FROM adminpanel_reports r WHERE %s'):format(whereSql), params) or 0
    local listParams = { table.unpack(params) }
    listParams[#listParams + 1], listParams[#listParams + 2] = paging.limit, paging.offset
    local rows = MySQL.query.await(([[
        SELECT r.id, r.reporter_cid, r.message, r.status, r.assigned_staff, s.username AS assigned,
               UNIX_TIMESTAMP(r.created_at) AS created_at
        FROM adminpanel_reports r LEFT JOIN adminpanel_staff s ON s.id = r.assigned_staff
        WHERE %s ORDER BY %s LIMIT ? OFFSET ?
    ]]):format(whereSql, paging.order), listParams) or {}
    local cids = {}
    for _, r in ipairs(rows) do cids[#cids + 1] = r.reporter_cid end
    return { rows = rows, total = total, page = paging.page, limit = paging.limit, names = Utils.charNames(cids) }
end)

Http.route('POST', '/api/reports/update', { perm = 'reports.manage' }, function(ctx)
    local b = ctx.body or {}
    local id = tonumber(b.id)
    if not id or (b.status ~= 'open' and b.status ~= 'claimed' and b.status ~= 'closed') then
        return nil, L('err_bad_request'), 400
    end
    local assigned = (b.status == 'claimed') and ctx.staff.staff_id or nil
    if b.status == 'open' then assigned = nil end
    local report = MySQL.single.await('SELECT reporter_cid, assigned_staff FROM adminpanel_reports WHERE id = ?', { id })
    if not report then return nil, L('err_not_found'), 404 end
    if b.status == 'closed' then assigned = report.assigned_staff end
    MySQL.update.await('UPDATE adminpanel_reports SET status = ?, assigned_staff = ? WHERE id = ?', { b.status, assigned, id })
    Audit.log(ctx.staff, 'report_' .. b.status, { citizenid = report.reporter_cid }, { id = id }, ctx.ip)
    return { done = true }
end)

--- Register the in-game /report command.
function Reports.init()
    local cooldown = {}
    RegisterCommand(Config.Reports.Command, function(src, args)
        if src == 0 then return end
        local ch = Utils.getCharacter(src)
        if not ch then return end
        local now = os.time()
        if cooldown[src] and now - cooldown[src] < Config.Reports.CooldownSeconds then
            TriggerClientEvent('ox_lib:notify', src, { description = 'Please wait before sending another report.', type = 'error' })
            return
        end
        local message = Utils.trim(table.concat(args, ' ')):sub(1, Config.Reports.MaxLength)
        if message == '' then
            TriggerClientEvent('ox_lib:notify', src, { description = ('Usage: /%s <message>'):format(Config.Reports.Command), type = 'error' })
            return
        end
        cooldown[src] = now
        local id = MySQL.insert.await('INSERT INTO adminpanel_reports (reporter_cid, message) VALUES (?, ?)', { ch.citizenid, message })
        TriggerClientEvent('ox_lib:notify', src, { description = ('Report #%d sent to staff.'):format(id or 0), type = 'success' })
        Feed.push('report', ('Report #%s from %s: %s'):format(tostring(id), ch.citizenid, message:sub(1, 100)), { citizenid = ch.citizenid })
    end, false)

    AddEventHandler('playerDropped', function() cooldown[tonumber(source)] = nil end)
end
