-- Players list, account profile, character profile, staff notes.

Players = {}

--- Shape a `players` row into the structure the web UI uses.
---@param row table
---@param canMoney boolean include cash/bank
local function shapeCharacter(row, canMoney)
    local ci = Utils.decode(row.charinfo, {})
    local job = Utils.decode(row.job, {})
    local gang = Utils.decode(row.gang, {})
    local money = Utils.decode(row.money, {})
    return {
        citizenid = row.citizenid,
        cid = row.cid,
        license = row.license,
        accountName = row.name,
        firstname = ci.firstname, lastname = ci.lastname, birthdate = ci.birthdate,
        gender = ci.gender, nationality = ci.nationality,
        phone = row.phone_number or ci.phone,
        job = job.name and { name = job.name, label = job.label, grade = job.grade and job.grade.level,
            gradeName = job.grade and job.grade.name, onduty = job.onduty } or nil,
        gang = (gang.name and gang.name ~= 'none') and { name = gang.name, label = gang.label,
            grade = gang.grade and gang.grade.level } or nil,
        cash = canMoney and money.cash or nil,
        bank = canMoney and money.bank or nil,
        crypto = canMoney and money.crypto or nil,
        lastUpdated = row.last_updated,
    }
end
Players.shapeCharacter = shapeCharacter

Http.route('GET', '/api/players', { perm = 'players.view' }, function(ctx)
    local q = ctx.query
    local paging = Utils.paging(q, { name = 'name', last_seen = 'last_seen', characters = 'characters' }, 'last_seen')
    local where, params = { '1=1' }, {}

    local online = Utils.onlinePlayers()
    local onlineByLicense = {}
    for _, p in ipairs(online) do onlineByLicense[p.license] = p end

    local search = Utils.trim(q.q or '')
    if search ~= '' then
        local like = Utils.like(search)
        where[#where + 1] = [[(p.license LIKE ? OR p.name LIKE ? OR p.citizenid LIKE ? OR p.charinfo LIKE ?
            OR p.license IN (SELECT license FROM adminpanel_identifiers
                WHERE (kind IN ('discord','steam','fivem') AND value LIKE ?) OR (kind = 'ip' AND value = ?)))]]
        for _ = 1, 5 do params[#params + 1] = like end
        params[#params + 1] = Utils.storeIp(search)
    end
    if q.online == '1' then
        local licenses = {}
        for lic in pairs(onlineByLicense) do licenses[#licenses + 1] = lic end
        if #licenses == 0 then
            where[#where + 1] = '1=0'
        else
            where[#where + 1] = ('p.license IN (%s)'):format(Utils.placeholders(#licenses))
            for _, l in ipairs(licenses) do params[#params + 1] = l end
        end
    end
    if q.banned == '1' then
        where[#where + 1] = 'p.license IN (SELECT license FROM bans WHERE license IS NOT NULL AND expire > UNIX_TIMESTAMP())'
    end
    if q.flagged == '1' then
        where[#where + 1] = 'p.citizenid IN (SELECT citizenid FROM adminpanel_flags WHERE resolved = 0 AND citizenid IS NOT NULL)'
    end

    local whereSql = table.concat(where, ' AND ')
    local total = MySQL.scalar.await(('SELECT COUNT(*) FROM (SELECT p.license FROM players p WHERE %s GROUP BY p.license) t')
        :format(whereSql), params) or 0

    local listParams = { table.unpack(params) }
    listParams[#listParams + 1] = paging.limit
    listParams[#listParams + 1] = paging.offset
    local rows = MySQL.query.await(([[
        SELECT p.license, MAX(p.name) AS name, COUNT(*) AS characters, UNIX_TIMESTAMP(MAX(p.last_updated)) AS last_seen
        FROM players p WHERE %s GROUP BY p.license ORDER BY %s LIMIT ? OFFSET ?
    ]]):format(whereSql, paging.order), listParams) or {}

    -- ban and flag state for the licenses on this page
    local licenses = {}
    for _, r in ipairs(rows) do licenses[#licenses + 1] = r.license end
    local banned, flagged = {}, {}
    if #licenses > 0 then
        local ph = Utils.placeholders(#licenses)
        for _, b in ipairs(MySQL.query.await(('SELECT DISTINCT license FROM bans WHERE license IN (%s) AND expire > UNIX_TIMESTAMP()')
            :format(ph), licenses) or {}) do banned[b.license] = true end
        for _, f in ipairs(MySQL.query.await(([[SELECT DISTINCT p.license FROM adminpanel_flags f
            JOIN players p ON p.citizenid = f.citizenid WHERE f.resolved = 0 AND p.license IN (%s)]]):format(ph), licenses) or {}) do
            flagged[f.license] = true
        end
    end
    for _, r in ipairs(rows) do
        local on = onlineByLicense[r.license]
        r.online = on ~= nil
        r.source = on and on.source or nil
        r.banned = banned[r.license] == true
        r.flagged = flagged[r.license] == true
    end
    return { rows = rows, total = total, page = paging.page, limit = paging.limit }
end)

Http.route('GET', '/api/player', { perm = 'players.view' }, function(ctx)
    local license = Utils.ident(ctx.query.license)
    if not license then return nil, L('err_bad_request'), 400 end
    local canMoney = Auth.hasPermission(ctx.staff.role, 'money.view')

    local chars = MySQL.query.await([[
        SELECT citizenid, cid, license, name, charinfo, job, gang, money, phone_number, UNIX_TIMESTAMP(last_updated) AS last_updated
        FROM players WHERE license = ? ORDER BY cid, id LIMIT ?
    ]], { license, Config.MaxCharacters }) or {}
    if #chars == 0 then return nil, L('err_target'), 404 end

    local online
    for _, p in ipairs(Utils.onlinePlayers()) do
        if p.license == license then online = p end
    end

    local characters = {}
    for _, row in ipairs(chars) do
        local c = shapeCharacter(row, canMoney)
        c.online = online ~= nil and online.citizenid == row.citizenid
        characters[#characters + 1] = c
    end

    local ids = MySQL.query.await("SELECT kind, value, UNIX_TIMESTAMP(last_seen) AS last_seen FROM adminpanel_identifiers WHERE license = ? AND kind <> 'token'", { license }) or {}
    local bans = MySQL.query.await('SELECT id, name, reason, expire, bannedby FROM bans WHERE license = ? ORDER BY id DESC LIMIT 20', { license }) or {}
    local history = MySQL.query.await([[
        SELECT action, staff_name, details, UNIX_TIMESTAMP(created_at) AS created_at FROM adminpanel_admin_logs
        WHERE target_license = ? AND action IN ('kick','ban','unban','warn') ORDER BY id DESC LIMIT 50
    ]], { license }) or {}
    for _, h in ipairs(history) do h.details = Utils.decode(h.details, {}) end

    local notes = MySQL.query.await([[
        SELECT n.id, n.note, n.citizenid, s.username AS staff, UNIX_TIMESTAMP(n.created_at) AS created_at
        FROM adminpanel_notes n LEFT JOIN adminpanel_staff s ON s.id = n.staff_id
        WHERE n.license = ? ORDER BY n.id DESC LIMIT 100
    ]], { license }) or {}

    -- alt detection: other accounts sharing IP / hardware tokens / discord / steam
    local altRows = MySQL.query.await([[
        SELECT DISTINCT b.license, a.kind FROM adminpanel_identifiers a
        JOIN adminpanel_identifiers b ON a.kind = b.kind AND a.value = b.value AND a.license <> b.license
        WHERE a.license = ? AND a.kind IN ('ip','token','discord','steam','fivem') LIMIT 50
    ]], { license }) or {}
    local alts, altIdx = {}, {}
    for _, r in ipairs(altRows) do
        if not altIdx[r.license] then
            altIdx[r.license] = { license = r.license, shared = {} }
            alts[#alts + 1] = altIdx[r.license]
        end
        table.insert(altIdx[r.license].shared, r.kind)
    end
    if #alts > 0 then
        local lic = {}
        for _, a in ipairs(alts) do lic[#lic + 1] = a.license end
        for _, n in ipairs(MySQL.query.await(('SELECT license, MAX(name) AS name FROM players WHERE license IN (%s) GROUP BY license')
            :format(Utils.placeholders(#lic)), lic) or {}) do
            altIdx[n.license].name = n.name
        end
    end

    local activity = MySQL.query.await([[
        SELECT citizenid, category, details, UNIX_TIMESTAMP(created_at) AS created_at FROM adminpanel_activity_logs
        WHERE license = ? ORDER BY id DESC LIMIT 40
    ]], { license }) or {}
    for _, a in ipairs(activity) do a.details = Utils.decode(a.details, {}) end

    local playtime = MySQL.scalar.await('SELECT COALESCE(SUM(total_seconds), 0) FROM adminpanel_playtime WHERE license = ?', { license }) or 0

    return {
        license = license,
        accountName = chars[1].name,
        online = online ~= nil,
        source = online and online.source or nil,
        identifiers = ids,
        characters = characters,
        bans = bans,
        history = history,
        notes = notes,
        alts = alts,
        activity = activity,
        playtimeSeconds = playtime,
    }
end)

Http.route('GET', '/api/character', { perm = 'characters.view' }, function(ctx)
    local cid = Utils.ident(ctx.query.citizenid, 50)
    if not cid then return nil, L('err_bad_request'), 400 end
    local role = ctx.staff.role
    local canMoney = Auth.hasPermission(role, 'money.view')

    local row = MySQL.single.await([[
        SELECT citizenid, cid, license, name, charinfo, job, gang, money, metadata, position, phone_number,
               UNIX_TIMESTAMP(last_updated) AS last_updated
        FROM players WHERE citizenid = ?
    ]], { cid })
    if not row then return nil, L('err_target'), 404 end

    local c = shapeCharacter(row, canMoney)
    local meta = Utils.decode(row.metadata, {})
    c.metadata = { hunger = meta.hunger, thirst = meta.thirst, stress = meta.stress, injail = meta.injail,
        bloodtype = meta.bloodtype }
    c.position = Utils.decode(row.position, nil)

    local online = Utils.onlineByCitizenId(cid)
    c.online = online ~= nil
    c.source = online and online.PlayerData.source or nil
    c.ping = online and GetPlayerPing(online.PlayerData.source) or nil

    -- playtime
    local summary = MySQL.single.await([[
        SELECT total_seconds, sessions_count, UNIX_TIMESTAMP(first_seen) AS first_seen, UNIX_TIMESTAMP(last_seen) AS last_seen
        FROM adminpanel_playtime WHERE citizenid = ?
    ]], { cid }) or { total_seconds = 0, sessions_count = 0 }
    local sessions = MySQL.query.await([[
        SELECT UNIX_TIMESTAMP(joined_at) AS joined_at, UNIX_TIMESTAMP(left_at) AS left_at
        FROM adminpanel_sessions_play WHERE citizenid = ? ORDER BY id DESC LIMIT 15
    ]], { cid }) or {}
    local chart = MySQL.query.await([[
        SELECT DATE_FORMAT(joined_at, '%Y-%m-%d') AS day,
               SUM(TIMESTAMPDIFF(SECOND, joined_at, COALESCE(left_at, NOW()))) AS seconds
        FROM adminpanel_sessions_play
        WHERE citizenid = ? AND joined_at >= DATE_SUB(CURDATE(), INTERVAL 30 DAY)
        GROUP BY day ORDER BY day
    ]], { cid }) or {}
    local avg = (summary.sessions_count or 0) > 0 and math.floor((summary.total_seconds or 0) / summary.sessions_count) or 0
    c.playtime = { total = summary.total_seconds or 0, sessions = summary.sessions_count or 0, average = avg,
        firstSeen = summary.first_seen, lastSeen = summary.last_seen, list = sessions, chart = chart }

    if canMoney then
        c.moneyLog = MySQL.query.await([[
            SELECT account, action, amount, balance_after, reason, UNIX_TIMESTAMP(created_at) AS created_at
            FROM adminpanel_money_logs WHERE citizenid = ? ORDER BY id DESC LIMIT 25
        ]], { cid }) or {}
    end

    if Auth.hasPermission(role, 'combat.view') then
        local kills = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_combat_logs WHERE killer_cid = ? AND event_type = 'kill'", { cid }) or 0
        local deaths = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_combat_logs WHERE victim_cid = ? AND event_type IN ('kill','death')", { cid }) or 0
        c.combat = { kills = kills, deaths = deaths, kd = deaths > 0 and (kills / deaths) or kills }
    end

    if Auth.hasPermission(role, 'vehicles.view') then
        c.vehicles = MySQL.query.await('SELECT id, vehicle, plate, garage, state FROM player_vehicles WHERE citizenid = ? ORDER BY id LIMIT 100', { cid }) or {}
        if Utils.hasColumn('properties') then
            c.properties = MySQL.query.await('SELECT id, property_name, price FROM properties WHERE owner = ? LIMIT 50', { cid }) or {}
        end
    end

    if Auth.hasPermission(role, 'inventory.view') then
        c.inventory = Inventory.get(cid)
    end
    return c
end)

-- Notes ---------------------------------------------------------------------------------------

Http.route('POST', '/api/notes', { perm = 'players.notes' }, function(ctx)
    local b = ctx.body or {}
    local license = Utils.ident(b.license)
    local cid = b.citizenid and Utils.ident(b.citizenid, 50) or nil
    local note = Utils.trim(b.note or '')
    if not license or #note < 1 or #note > 1000 then return nil, L('err_bad_request'), 400 end
    local id = MySQL.insert.await('INSERT INTO adminpanel_notes (license, citizenid, staff_id, note) VALUES (?, ?, ?, ?)',
        { license, cid, ctx.staff.staff_id, note })
    Audit.log(ctx.staff, 'note_add', { license = license, citizenid = cid }, { note = note:sub(1, 100) }, ctx.ip)
    return { id = id }
end)

Http.route('POST', '/api/notes/delete', { perm = 'players.notes' }, function(ctx)
    local id = tonumber((ctx.body or {}).id)
    if not id then return nil, L('err_bad_request'), 400 end
    local note = MySQL.single.await('SELECT staff_id, license FROM adminpanel_notes WHERE id = ?', { id })
    if not note then return nil, L('err_not_found'), 404 end
    if note.staff_id ~= ctx.staff.staff_id and not Auth.hasPermission(ctx.staff.role, 'staff.manage') then
        return nil, L('err_forbidden'), 403
    end
    MySQL.update.await('DELETE FROM adminpanel_notes WHERE id = ?', { id })
    Audit.log(ctx.staff, 'note_delete', { license = note.license }, { id = id }, ctx.ip)
    return { deleted = true }
end)
