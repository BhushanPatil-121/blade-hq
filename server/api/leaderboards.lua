-- Leaderboards (cached for Config.LeaderboardCacheSeconds).

local MONEY_JSON = "CAST(JSON_UNQUOTE(JSON_EXTRACT(money, '$.%s')) AS SIGNED)"

--- Names, online flags and character names for a list of { citizenid, value } rows.
local function decorate(rows, onlineSet)
    local cids = {}
    for _, r in ipairs(rows) do cids[#cids + 1] = r.citizenid end
    local names = Utils.charNames(cids)
    for _, r in ipairs(rows) do
        r.name = names[r.citizenid] or r.citizenid
        r.online = onlineSet[r.citizenid] == true
    end
    return rows
end

--- Fetch a ranking by key. onlineOnly restricts to currently online characters.
local function compute(board, onlineSet, onlineList)
    local inList, params = '', {}
    if onlineList then
        if #onlineList == 0 then return {} end
        inList = ('WHERE citizenid IN (%s)'):format(Utils.placeholders(#onlineList))
        params = onlineList
    end

    if board == 'bank' or board == 'cash' then
        return decorate(MySQL.query.await(('SELECT citizenid, %s AS value FROM players %s ORDER BY value DESC LIMIT 50')
            :format(MONEY_JSON:format(board), inList), params) or {}, onlineSet)
    elseif board == 'networth' then
        return decorate(MySQL.query.await(('SELECT citizenid, (%s + %s) AS value FROM players %s ORDER BY value DESC LIMIT 50')
            :format(MONEY_JSON:format('cash'), MONEY_JSON:format('bank'), inList), params) or {}, onlineSet)
    elseif board == 'playtime' then
        local where = onlineList and ('WHERE citizenid IN (%s)'):format(Utils.placeholders(#onlineList)) or ''
        return decorate(MySQL.query.await(('SELECT citizenid, total_seconds AS value FROM adminpanel_playtime %s ORDER BY value DESC LIMIT 50')
            :format(where), params) or {}, onlineSet)
    end

    -- combat boards
    local kills, deaths = {}, {}
    for _, r in ipairs(MySQL.query.await("SELECT killer_cid AS cid, COUNT(*) AS n FROM adminpanel_combat_logs WHERE event_type = 'kill' AND killer_cid IS NOT NULL GROUP BY killer_cid") or {}) do
        kills[r.cid] = r.n
    end
    for _, r in ipairs(MySQL.query.await("SELECT victim_cid AS cid, COUNT(*) AS n FROM adminpanel_combat_logs WHERE event_type IN ('kill','death') AND victim_cid IS NOT NULL GROUP BY victim_cid") or {}) do
        deaths[r.cid] = r.n
    end
    local all = {}
    for cid in pairs(kills) do all[cid] = true end
    for cid in pairs(deaths) do all[cid] = true end
    local out = {}
    for cid in pairs(all) do
        if not onlineList or onlineSet[cid] then
            local k, d = kills[cid] or 0, deaths[cid] or 0
            local value
            if board == 'kills' then value = k
            elseif board == 'deaths' then value = d
            else value = d > 0 and (math.floor(k / d * 100) / 100) or k end -- kd
            if board ~= 'kd' or (k + d) >= 5 then out[#out + 1] = { citizenid = cid, value = value, kills = k, deaths = d } end
        end
    end
    table.sort(out, function(a, b) return a.value > b.value end)
    while #out > 50 do table.remove(out) end
    return decorate(out, onlineSet)
end

local BOARDS = { bank = true, cash = true, networth = true, playtime = true, kills = true, deaths = true, kd = true }

Http.route('GET', '/api/leaderboards', { perm = 'leaderboards.view' }, function(ctx)
    local board = ctx.query.board or 'bank'
    if not BOARDS[board] then return nil, L('err_bad_request'), 400 end
    local onlineOnly = ctx.query.online == '1'

    -- money boards need money.view
    if (board == 'bank' or board == 'cash' or board == 'networth') and not Auth.hasPermission(ctx.staff.role, 'money.view') then
        return nil, L('err_forbidden'), 403
    end
    if (board == 'kills' or board == 'deaths' or board == 'kd') and not Auth.hasPermission(ctx.staff.role, 'combat.view') then
        return nil, L('err_forbidden'), 403
    end

    -- online set is always built (to show the online badge); it is only a filter when onlineOnly
    local onlineSet, onlineList = {}, {}
    for _, p in ipairs(Utils.onlinePlayers()) do
        onlineSet[p.citizenid] = true
        onlineList[#onlineList + 1] = p.citizenid
    end

    -- cache heavy all-time boards; online boards are cheap and always fresh
    local key = 'lb:' .. board
    if not onlineOnly then
        local cached = Cache.get(key)
        if cached then
            for _, r in ipairs(cached) do r.online = onlineSet[r.citizenid] == true end
            return { rows = cached, cached = true }
        end
    end
    local rows = compute(board, onlineSet, onlineOnly and onlineList or nil)
    if not onlineOnly then Cache.set(key, rows, Config.LeaderboardCacheSeconds) end
    return { rows = rows, cached = false }
end)
