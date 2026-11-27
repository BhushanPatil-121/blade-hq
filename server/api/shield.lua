-- Shield: detections log, settings and the position heatmap.

Http.route('GET', '/api/shield/overview', { perm = 'shield.view' }, function()
    local byType = MySQL.query.await([[
        SELECT type, COUNT(*) AS n FROM adminpanel_shield_events
        WHERE created_at >= DATE_SUB(NOW(), INTERVAL 24 HOUR) GROUP BY type ORDER BY n DESC
    ]]) or {}
    local total24 = MySQL.scalar.await('SELECT COUNT(*) FROM adminpanel_shield_events WHERE created_at >= DATE_SUB(NOW(), INTERVAL 24 HOUR)') or 0
    local total7 = MySQL.scalar.await('SELECT COUNT(*) FROM adminpanel_shield_events WHERE created_at >= DATE_SUB(NOW(), INTERVAL 7 DAY)') or 0
    local punished = MySQL.scalar.await([[
        SELECT COUNT(*) FROM adminpanel_shield_events
        WHERE created_at >= DATE_SUB(NOW(), INTERVAL 7 DAY) AND action IN ('kick', 'ban')
    ]]) or 0
    local top = MySQL.query.await([[
        SELECT MAX(name) AS name, license, MAX(citizenid) AS citizenid, COUNT(*) AS n
        FROM adminpanel_shield_events WHERE created_at >= DATE_SUB(NOW(), INTERVAL 7 DAY) AND license IS NOT NULL
        GROUP BY license ORDER BY n DESC LIMIT 8
    ]]) or {}
    local perDay = MySQL.query.await([[
        SELECT DATE_FORMAT(created_at, '%Y-%m-%d') AS day, COUNT(*) AS n FROM adminpanel_shield_events
        WHERE created_at >= DATE_SUB(NOW(), INTERVAL 14 DAY) GROUP BY day ORDER BY day
    ]]) or {}

    local online, reporting = 0, 0
    for _, id in ipairs(GetPlayers()) do
        online = online + 1
        local s = Shield.state[tonumber(id)]
        if s and s.lastHb and os.time() - s.lastHb <= Config.Shield.HeartbeatSeconds then reporting = reporting + 1 end
    end

    local enabledCount = 0
    for _, d in ipairs(Shield.defs) do
        if Shield.detection(d.id).enabled then enabledCount = enabledCount + 1 end
    end
    return {
        enabled = Config.Shield.Enabled, detectionsEnabled = enabledCount, detectionsTotal = #Shield.defs,
        total24h = total24, total7d = total7, punished7d = punished,
        byType = byType, top = top, perDay = perDay,
        players = { online = online, clientReporting = reporting },
        heatmap = Config.Shield.Heatmap,
    }
end)

Http.route('GET', '/api/shield/events', { perm = 'shield.view' }, function(ctx)
    local q = ctx.query
    local paging = Utils.paging(q, { id = 'e.id', created_at = 'e.created_at', severity = 'e.severity', type = 'e.type' }, 'id')
    local where, params = { '1=1' }, {}
    if q.type and q.type:match('^[%w_]+$') then
        where[#where + 1] = 'e.type = ?'
        params[#params + 1] = q.type
    end
    if q.action and Utils.contains(Shield.actions, q.action) then
        where[#where + 1] = 'e.action = ?'
        params[#params + 1] = q.action
    end
    if q.q and q.q ~= '' then
        local like = Utils.like(q.q)
        where[#where + 1] = '(e.name LIKE ? OR e.license LIKE ? OR e.citizenid LIKE ?)'
        params[#params + 1], params[#params + 2], params[#params + 3] = like, like, like
    end
    local from, to = Utils.date(q.from), Utils.date(q.to)
    if from then where[#where + 1] = 'e.created_at >= ?'; params[#params + 1] = from end
    if to then where[#where + 1] = 'e.created_at < DATE_ADD(?, INTERVAL 1 DAY)'; params[#params + 1] = to end
    local whereSql = table.concat(where, ' AND ')

    local total = MySQL.scalar.await(('SELECT COUNT(*) FROM adminpanel_shield_events e WHERE %s'):format(whereSql), params) or 0
    local listParams = { table.unpack(params) }
    listParams[#listParams + 1], listParams[#listParams + 2] = paging.limit, paging.offset
    local rows = MySQL.query.await(([[
        SELECT e.id, e.citizenid, e.license, e.name, e.type, e.severity, e.action, e.details, UNIX_TIMESTAMP(e.created_at) AS created_at
        FROM adminpanel_shield_events e WHERE %s ORDER BY %s LIMIT ? OFFSET ?
    ]]):format(whereSql, paging.order), listParams) or {}
    for _, r in ipairs(rows) do r.details = Utils.decode(r.details, {}) end
    return { rows = rows, total = total, page = paging.page, limit = paging.limit }
end)

local function settingsPayload()
    local defs = {}
    for _, d in ipairs(Shield.defs) do
        local c = Shield.detection(d.id)
        defs[#defs + 1] = {
            id = d.id, label = d.label, description = d.description, where = d.where,
            enabled = c.enabled, action = c.action, strikes = c.strikes, window = c.window,
        }
    end
    local cfg = Config.Shield
    return {
        defs = defs, lists = Shield.settings.lists, actions = Shield.actions,
        general = {
            enabled = cfg.Enabled, sampleMs = cfg.SampleMs, graceSeconds = cfg.GraceSeconds, banHours = cfg.BanHours,
            bypassRoles = cfg.BypassRoles, heatmap = cfg.Heatmap, heatmapRetentionDays = cfg.HeatmapRetentionDays,
            watchedResources = cfg.WatchedResources,
        },
    }
end

Http.route('GET', '/api/shield/settings', { perm = 'shield.view' }, function()
    return settingsPayload()
end)

Http.route('POST', '/api/shield/settings', { perm = 'shield.manage' }, function(ctx)
    local ok, err = Shield.saveSettings(ctx.body)
    if not ok then return nil, err, 400, 'invalid_settings' end
    Audit.log(ctx.staff, 'shield_settings', {}, { detections = ctx.body.detections ~= nil, lists = ctx.body.lists ~= nil }, ctx.ip)
    return settingsPayload()
end)

--- Where players spent time in the last N hours: cells of 100 game units with a minute count.
Http.route('GET', '/api/shield/heatmap', { perm = 'live.view' }, function(ctx)
    local hours = Utils.clampInt(ctx.query.hours, 1, 24 * 30, 24)
    if Shield.flushHeat then Shield.flushHeat() end
    local since = math.floor(os.time() / 3600) - hours
    local rows = MySQL.query.await([[
        SELECT cell_x AS cx, cell_y AS cy, SUM(n) AS n FROM adminpanel_heatmap
        WHERE bucket >= ? GROUP BY cell_x, cell_y ORDER BY n DESC LIMIT 4000
    ]], { since }) or {}
    -- each sample stands for 10 seconds
    local peak = 0
    for _, r in ipairs(rows) do
        r.minutes = math.floor(r.n * 10 / 60 + 0.5)
        if r.n > peak then peak = r.n end
    end
    return { cellSize = 100, hours = hours, peak = peak, cells = rows, enabled = Config.Shield.Heatmap }
end)
