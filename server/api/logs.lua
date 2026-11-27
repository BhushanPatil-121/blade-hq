-- Logs (money, combat, activity, admin, chat, commands, items, vehicles) with filters and CSV export.

-- Each log type: table, permission, selected columns, citizen columns to search, sortable columns, extra condition.
local TYPES = {
    money = {
        tbl = 'adminpanel_money_logs', perm = 'money.view',
        cols = "id, citizenid, account, action, amount, balance_after, reason, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'citizenid' }, amount = 'amount',
        sort = { id = 'id', created_at = 'created_at', amount = 'amount' },
    },
    combat = {
        tbl = 'adminpanel_combat_logs', perm = 'combat.view',
        cols = "id, event_type, killer_cid, victim_cid, weapon, distance, headshot, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'killer_cid', 'victim_cid', 'killer_license', 'victim_license' },
        sort = { id = 'id', created_at = 'created_at', distance = 'distance' },
    },
    activity = {
        tbl = 'adminpanel_activity_logs', perm = 'logs.view',
        cols = "id, citizenid, license, category, details, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'citizenid', 'license' }, sort = { id = 'id', created_at = 'created_at' },
    },
    chat = {
        tbl = 'adminpanel_activity_logs', perm = 'logs.view', cond = "category = 'chat'",
        cols = "id, citizenid, license, category, details, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'citizenid', 'license' }, sort = { id = 'id', created_at = 'created_at' },
    },
    commands = {
        tbl = 'adminpanel_activity_logs', perm = 'logs.view', cond = "category = 'command'",
        cols = "id, citizenid, license, category, details, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'citizenid', 'license' }, sort = { id = 'id', created_at = 'created_at' },
    },
    items = {
        tbl = 'adminpanel_activity_logs', perm = 'logs.view', cond = "category IN ('item_add','item_remove','item_transfer')",
        cols = "id, citizenid, license, category, details, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'citizenid', 'license' }, sort = { id = 'id', created_at = 'created_at' },
    },
    vehicles = {
        tbl = 'adminpanel_activity_logs', perm = 'logs.view', cond = "category = 'vehicle_spawn'",
        cols = "id, citizenid, license, category, details, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'citizenid', 'license' }, sort = { id = 'id', created_at = 'created_at' },
    },
    admin = {
        tbl = 'adminpanel_admin_logs', perm = 'logs.view',
        cols = "id, staff_name, action, target_cid, target_license, details, UNIX_TIMESTAMP(created_at) AS created_at",
        cid = { 'target_cid', 'target_license', 'staff_name' }, sort = { id = 'id', created_at = 'created_at' },
    },
}

--- Build WHERE + params from the request filters.
local function buildWhere(def, q)
    local where, params = { '1=1' }, {}
    if def.cond then where[#where + 1] = def.cond end

    local search = Utils.trim(q.q or '')
    if search ~= '' then
        local ors = {}
        local like = Utils.like(search)
        for _, col in ipairs(def.cid) do
            ors[#ors + 1] = col .. ' LIKE ?'
            params[#params + 1] = like
        end
        where[#where + 1] = '(' .. table.concat(ors, ' OR ') .. ')'
    end

    local category = q.category
    if category and category ~= '' and def.tbl == 'adminpanel_activity_logs' and not def.cond then
        if category:match('^[%w_]+$') then
            where[#where + 1] = 'category = ?'
            params[#params + 1] = category
        end
    elseif category and category ~= '' and def.tbl == 'adminpanel_admin_logs' and category:match('^[%w_]+$') then
        where[#where + 1] = 'action = ?'
        params[#params + 1] = category
    elseif category and category ~= '' and def.tbl == 'adminpanel_money_logs' and category:match('^[%w_]+$') then
        where[#where + 1] = 'account = ?'
        params[#params + 1] = category
    elseif category and category ~= '' and def.tbl == 'adminpanel_combat_logs' and category:match('^[%w_]+$') then
        where[#where + 1] = 'event_type = ?'
        params[#params + 1] = category
    end

    -- live tail: only rows newer than the last one the client has seen
    local afterId = tonumber(q.after_id)
    if afterId then where[#where + 1] = 'id > ?'; params[#params + 1] = afterId end

    local from, to = Utils.date(q.from), Utils.date(q.to)
    if from then where[#where + 1] = 'created_at >= ?'; params[#params + 1] = from end
    if to then where[#where + 1] = 'created_at < DATE_ADD(?, INTERVAL 1 DAY)'; params[#params + 1] = to end

    if def.amount then
        local min, max = tonumber(q.min), tonumber(q.max)
        if min then where[#where + 1] = def.amount .. ' >= ?'; params[#params + 1] = min end
        if max then where[#where + 1] = def.amount .. ' <= ?'; params[#params + 1] = max end
    end
    return table.concat(where, ' AND '), params
end

--- Neutralize spreadsheet formulas and quote a CSV cell.
local function csvCell(v)
    if v == nil then return '' end
    if type(v) == 'table' then v = json.encode(v) end
    v = tostring(v)
    if v:match('^[=+@%-]') then v = "'" .. v end
    return '"' .. v:gsub('"', '""') .. '"'
end

--- Collect every citizenid mentioned in a set of rows.
local function collectCids(rows)
    local list = {}
    for _, r in ipairs(rows) do
        for _, k in ipairs({ 'citizenid', 'killer_cid', 'victim_cid', 'target_cid' }) do
            if r[k] and r[k] ~= '' then list[#list + 1] = r[k] end
        end
    end
    return list
end

Http.route('GET', '/api/logs', { perm = 'logs.view' }, function(ctx)
    local q = ctx.query
    local def = TYPES[q.type or 'activity']
    if not def then return nil, L('err_bad_request'), 400 end
    if not Auth.hasPermission(ctx.staff.role, def.perm) then return nil, L('err_forbidden'), 403 end

    local paging = Utils.paging(q, def.sort, 'id')
    local whereSql, params = buildWhere(def, q)
    local csv = q.format == 'csv'

    local limit, offset = paging.limit, paging.offset
    if csv then limit, offset = 5000, 0 end

    local listParams = { table.unpack(params) }
    listParams[#listParams + 1], listParams[#listParams + 2] = limit, offset
    local rows = MySQL.query.await(('SELECT %s FROM %s WHERE %s ORDER BY %s LIMIT ? OFFSET ?')
        :format(def.cols, def.tbl, whereSql, paging.order), listParams) or {}

    for _, r in ipairs(rows) do
        if r.details ~= nil then r.details = Utils.decode(r.details, {}) end
    end
    local names = Utils.charNames(collectCids(rows))

    if csv then
        local header, lines = {}, {}
        local keys = {}
        for k in pairs(rows[1] or {}) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do header[#header + 1] = csvCell(k) end
        lines[1] = table.concat(header, ',')
        for _, r in ipairs(rows) do
            local cells = {}
            for _, k in ipairs(keys) do
                local v = r[k]
                if k == 'created_at' and v then v = os.date('!%Y-%m-%d %H:%M:%S', v) end
                cells[#cells + 1] = csvCell(v)
            end
            lines[#lines + 1] = table.concat(cells, ',')
        end
        Audit.log(ctx.staff, 'export_logs', nil, { type = q.type, rows = #rows }, ctx.ip)
        return {
            __raw = true, body = table.concat(lines, '\r\n'), contentType = 'text/csv; charset=utf-8',
            headers = { ['Content-Disposition'] = ('attachment; filename="%s-logs.csv"'):format(q.type or 'activity') },
        }
    end

    local total = MySQL.scalar.await(('SELECT COUNT(*) FROM %s WHERE %s'):format(def.tbl, whereSql), params) or 0
    return { rows = rows, total = total, page = paging.page, limit = paging.limit, names = names }
end)
