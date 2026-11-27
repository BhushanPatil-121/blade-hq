-- Combat page: global kill feed, per-player stats, top killers / most hunted.

Http.route('GET', '/api/combat/feed', { perm = 'combat.view' }, function(ctx)
    local paging = Utils.paging(ctx.query, { id = 'id', created_at = 'created_at', distance = 'distance' }, 'id')
    local total = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_combat_logs WHERE event_type = 'kill'") or 0
    local rows = MySQL.query.await(([[
        SELECT id, killer_cid, victim_cid, weapon, distance, headshot, UNIX_TIMESTAMP(created_at) AS created_at
        FROM adminpanel_combat_logs WHERE event_type = 'kill' ORDER BY %s LIMIT ? OFFSET ?
    ]]):format(paging.order), { paging.limit, paging.offset }) or {}
    local cids = {}
    for _, r in ipairs(rows) do cids[#cids + 1] = r.killer_cid; cids[#cids + 1] = r.victim_cid end
    return { rows = rows, total = total, page = paging.page, limit = paging.limit, names = Utils.charNames(cids) }
end)

Http.route('GET', '/api/combat/top', { perm = 'combat.view' }, function()
    local cached = Cache.get('combat:top')
    if cached then return cached end
    local killers = MySQL.query.await("SELECT killer_cid AS citizenid, COUNT(*) AS n FROM adminpanel_combat_logs WHERE event_type = 'kill' AND killer_cid IS NOT NULL GROUP BY killer_cid ORDER BY n DESC LIMIT 10") or {}
    local hunted = MySQL.query.await("SELECT victim_cid AS citizenid, COUNT(*) AS n FROM adminpanel_combat_logs WHERE event_type IN ('kill','death') AND victim_cid IS NOT NULL GROUP BY victim_cid ORDER BY n DESC LIMIT 10") or {}
    local cids = {}
    for _, r in ipairs(killers) do cids[#cids + 1] = r.citizenid end
    for _, r in ipairs(hunted) do cids[#cids + 1] = r.citizenid end
    local names = Utils.charNames(cids)
    for _, r in ipairs(killers) do r.name = names[r.citizenid] or r.citizenid end
    for _, r in ipairs(hunted) do r.name = names[r.citizenid] or r.citizenid end
    return Cache.set('combat:top', { killers = killers, hunted = hunted }, Config.LeaderboardCacheSeconds)
end)

Http.route('GET', '/api/combat/player', { perm = 'combat.view' }, function(ctx)
    local cid = Utils.ident(ctx.query.citizenid, 50)
    if not cid then return nil, L('err_bad_request'), 400 end

    local kills = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_combat_logs WHERE killer_cid = ? AND event_type = 'kill'", { cid }) or 0
    local deaths = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_combat_logs WHERE victim_cid = ? AND event_type IN ('kill','death')", { cid }) or 0
    local headshots = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_combat_logs WHERE killer_cid = ? AND event_type = 'kill' AND headshot = 1", { cid }) or 0
    local favorite = MySQL.single.await("SELECT weapon, COUNT(*) AS n FROM adminpanel_combat_logs WHERE killer_cid = ? AND event_type = 'kill' AND weapon IS NOT NULL GROUP BY weapon ORDER BY n DESC LIMIT 1", { cid })
    local mostKilled = MySQL.single.await("SELECT victim_cid AS citizenid, COUNT(*) AS n FROM adminpanel_combat_logs WHERE killer_cid = ? AND event_type = 'kill' GROUP BY victim_cid ORDER BY n DESC LIMIT 1", { cid })
    local mostKilledBy = MySQL.single.await("SELECT killer_cid AS citizenid, COUNT(*) AS n FROM adminpanel_combat_logs WHERE victim_cid = ? AND event_type = 'kill' GROUP BY killer_cid ORDER BY n DESC LIMIT 1", { cid })
    local perDay = MySQL.query.await([[
        SELECT DATE_FORMAT(created_at, '%Y-%m-%d') AS day, COUNT(*) AS n FROM adminpanel_combat_logs
        WHERE killer_cid = ? AND event_type = 'kill' AND created_at >= DATE_SUB(CURDATE(), INTERVAL 14 DAY)
        GROUP BY day ORDER BY day
    ]], { cid }) or {}

    local killList = MySQL.query.await([[
        SELECT victim_cid AS other, weapon, distance, headshot, UNIX_TIMESTAMP(created_at) AS created_at
        FROM adminpanel_combat_logs WHERE killer_cid = ? AND event_type = 'kill' ORDER BY id DESC LIMIT 50
    ]], { cid }) or {}
    local deathList = MySQL.query.await([[
        SELECT killer_cid AS other, weapon, distance, headshot, event_type, UNIX_TIMESTAMP(created_at) AS created_at
        FROM adminpanel_combat_logs WHERE victim_cid = ? AND event_type IN ('kill','death') ORDER BY id DESC LIMIT 50
    ]], { cid }) or {}

    local cids = { cid }
    for _, r in ipairs(killList) do cids[#cids + 1] = r.other end
    for _, r in ipairs(deathList) do cids[#cids + 1] = r.other end
    if mostKilled then cids[#cids + 1] = mostKilled.citizenid end
    if mostKilledBy then cids[#cids + 1] = mostKilledBy.citizenid end

    return {
        citizenid = cid,
        kills = kills, deaths = deaths, kd = deaths > 0 and (math.floor(kills / deaths * 100) / 100) or kills,
        headshotRatio = kills > 0 and (math.floor(headshots / kills * 1000) / 10) or 0,
        favoriteWeapon = favorite and favorite.weapon or nil,
        mostKilled = mostKilled, mostKilledBy = mostKilledBy, perDay = perDay,
        killList = killList, deathList = deathList, names = Utils.charNames(cids),
    }
end)
