-- Chart data: per-character money series and weapon breakdown.

--- Daily income / spending and end-of-day balances for one character (last N days).
Http.route('GET', '/api/character/money-series', { perm = 'money.view' }, function(ctx)
    local cid = Utils.ident(ctx.query.citizenid, 50)
    if not cid then return nil, L('err_bad_request'), 400 end
    local days = Utils.clampInt(ctx.query.days, 1, 90, 30)

    local logs = MySQL.query.await([[
        SELECT account, action, amount, balance_after, DATE_FORMAT(created_at, '%Y-%m-%d') AS day
        FROM adminpanel_money_logs WHERE citizenid = ? AND created_at >= DATE_SUB(CURDATE(), INTERVAL ? DAY)
        ORDER BY id LIMIT 5000
    ]], { cid, days }) or {}

    local byDay, order = {}, {}
    for _, row in ipairs(logs) do
        local d = byDay[row.day]
        if not d then d = { day = row.day, income = 0, spent = 0 }; byDay[row.day] = d; order[#order + 1] = d end
        if row.action == 'add' then d.income = d.income + row.amount
        elseif row.action == 'remove' then d.spent = d.spent + row.amount end
        if row.account == 'cash' then d.cash = row.balance_after elseif row.account == 'bank' then d.bank = row.balance_after end
    end
    return { rows = order }
end)

--- Kills per weapon (all players, or one character with ?citizenid=).
Http.route('GET', '/api/combat/weapons', { perm = 'combat.view' }, function(ctx)
    local cid = ctx.query.citizenid and Utils.ident(ctx.query.citizenid, 50)
    local sql = [[
        SELECT weapon, COUNT(*) AS kills, SUM(headshot) AS headshots FROM adminpanel_combat_logs
        WHERE event_type = 'kill' AND weapon IS NOT NULL %s GROUP BY weapon ORDER BY kills DESC LIMIT 15
    ]]
    if cid then
        return { rows = MySQL.query.await(sql:format('AND killer_cid = ?'), { cid }) or {} }
    end
    return { rows = MySQL.query.await(sql:format('')) or {} }
end)
