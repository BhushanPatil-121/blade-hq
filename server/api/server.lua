-- Server page: dashboard stats, online players, resources, announcements, safe config view.

Server = {}

--- Send an announcement to every player (ox_lib notification + chat message).
---@param message string
---@param title string|nil
function Server.announce(message, title)
    TriggerClientEvent('ox_lib:notify', -1, {
        title = title or 'Announcement', description = message, type = 'inform', duration = 12000,
    })
    TriggerClientEvent('chat:addMessage', -1, { color = { 255, 200, 0 }, args = { title or 'Announcement', message } })
end

-- range -> { hours of history, bucket seconds for downsampling }
local RANGES = {
    ['24h'] = { hours = 24, bucket = 600, economyBucket = 3600 },
    ['7d'] = { hours = 168, bucket = 3600, economyBucket = 3600 },
    ['30d'] = { hours = 720, bucket = 14400, economyBucket = 21600 },
}

Http.route('GET', '/api/dashboard', { perm = 'players.view' }, function(ctx)
    local role = ctx.staff.role
    local rangeKey = RANGES[ctx.query.range or ''] and ctx.query.range or '24h'
    local range = RANGES[rangeKey]
    local online = #Utils.onlinePlayers()
    local newToday = MySQL.scalar.await('SELECT COUNT(*) FROM adminpanel_playtime WHERE first_seen >= CURDATE()') or 0
    local peak = MySQL.scalar.await('SELECT COALESCE(MAX(peak), 0) FROM adminpanel_stats_history WHERE created_at >= CURDATE()') or 0
    peak = math.max(peak, online)

    local data = {
        online = online,
        maxClients = GetConvarInt('sv_maxclients', 48),
        peakToday = peak,
        newToday = newToday,
        uptime = Utils.uptime(),
        resources = GetNumResources(),
        range = rangeKey,
        playerHistory = MySQL.query.await([[
            SELECT MIN(UNIX_TIMESTAMP(created_at)) AS t, MAX(players_online) AS n FROM adminpanel_stats_history
            WHERE created_at >= DATE_SUB(NOW(), INTERVAL ? HOUR)
            GROUP BY FLOOR(UNIX_TIMESTAMP(created_at) / ?) ORDER BY t
        ]], { range.hours, range.bucket }) or {},
        yesterday = {
            newPlayers = MySQL.scalar.await([[SELECT COUNT(*) FROM adminpanel_playtime
                WHERE first_seen >= DATE_SUB(CURDATE(), INTERVAL 1 DAY) AND first_seen < CURDATE()]]) or 0,
            peak = MySQL.scalar.await([[SELECT COALESCE(MAX(peak), 0) FROM adminpanel_stats_history
                WHERE created_at >= DATE_SUB(CURDATE(), INTERVAL 1 DAY) AND created_at < CURDATE()]]) or 0,
        },
        recentActions = MySQL.query.await([[
            SELECT staff_name, action, target_cid, UNIX_TIMESTAMP(created_at) AS created_at
            FROM adminpanel_admin_logs ORDER BY id DESC LIMIT 8
        ]]) or {},
        openFlags = MySQL.scalar.await('SELECT COUNT(*) FROM adminpanel_flags WHERE resolved = 0') or 0,
        openReports = MySQL.scalar.await("SELECT COUNT(*) FROM adminpanel_reports WHERE status = 'open'") or 0,
    }
    data.recentFlags = MySQL.query.await([[
        SELECT id, citizenid, type, severity, UNIX_TIMESTAMP(created_at) AS created_at
        FROM adminpanel_flags WHERE resolved = 0 ORDER BY id DESC LIMIT 6
    ]]) or {}

    if Auth.hasPermission(role, 'money.view') then
        data.economy = MySQL.single.await('SELECT total_cash, total_bank FROM adminpanel_economy_snapshots ORDER BY id DESC LIMIT 1')
        data.economyHistory = MySQL.query.await([[
            SELECT MIN(UNIX_TIMESTAMP(created_at)) AS t, MAX(total_cash) AS cash, MAX(total_bank) AS bank
            FROM adminpanel_economy_snapshots WHERE created_at >= DATE_SUB(NOW(), INTERVAL ? HOUR)
            GROUP BY FLOOR(UNIX_TIMESTAMP(created_at) / ?) ORDER BY t
        ]], { range.hours, range.economyBucket }) or {}
        -- snapshot closest to 24 hours ago, to show a day-over-day change
        data.economyPrev = MySQL.single.await([[
            SELECT total_cash, total_bank FROM adminpanel_economy_snapshots
            WHERE created_at <= DATE_SUB(NOW(), INTERVAL 24 HOUR) ORDER BY id DESC LIMIT 1
        ]])
    end
    return data
end)

Http.route('GET', '/api/server/online', { perm = 'players.view' }, function()
    local list = Utils.onlinePlayers()
    for _, p in ipairs(list) do p.ping = GetPlayerPing(p.source) end
    table.sort(list, function(a, b) return a.source < b.source end)
    return { players = list }
end)

Http.route('GET', '/api/server/resources', { perm = 'server.resources' }, function()
    local list = {}
    for i = 0, GetNumResources() - 1 do
        local name = GetResourceByFindIndex(i)
        if name then
            list[#list + 1] = {
                name = name, state = GetResourceState(name),
                protected = Utils.contains(Config.ProtectedResources, name),
                version = GetResourceMetadata(name, 'version', 0),
            }
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return { resources = list }
end)

Http.route('POST', '/api/server/resource', { perm = 'server.resources' }, function(ctx)
    local b = ctx.body or {}
    local name, action = Utils.ident(b.name, 100), b.action
    if not name or (action ~= 'start' and action ~= 'stop' and action ~= 'restart') then
        return nil, L('err_bad_request'), 400
    end
    if GetResourceState(name) == 'missing' then return nil, L('err_not_found'), 404 end
    if action ~= 'start' and Utils.contains(Config.ProtectedResources, name) then
        return nil, 'This resource is protected and cannot be stopped from the panel', 403
    end
    Audit.log(ctx.staff, 'resource_' .. action, nil, { resource = name }, ctx.ip)
    -- run on the next tick so the HTTP reply is sent first
    SetTimeout(200, function()
        if action == 'start' then
            StartResource(name)
        elseif action == 'stop' then
            StopResource(name)
        else
            StopResource(name)
            Wait(500)
            StartResource(name)
        end
    end)
    return { done = true }
end)

Http.route('POST', '/api/server/announce', { perm = 'action.announce' }, function(ctx)
    local message = Utils.trim((ctx.body or {}).message or '')
    if #message < 1 or #message > 300 then return nil, L('err_bad_request'), 400 end
    Server.announce(message)
    Audit.log(ctx.staff, 'announce', nil, { message = message }, ctx.ip)
    return { sent = true }
end)

-- Scheduled restart notice: announces now and counts down. It does NOT restart the server itself
-- (use txAdmin for the actual restart); it only warns players.
Http.route('POST', '/api/server/restart-notice', { perm = 'action.announce' }, function(ctx)
    local minutes = Utils.clampInt((ctx.body or {}).minutes, 1, 60, 5)
    Server.announce(('Server restart in %d minute(s). Please finish what you are doing.'):format(minutes), 'Restart')
    Audit.log(ctx.staff, 'restart_notice', nil, { minutes = minutes }, ctx.ip)
    CreateThread(function()
        for left = minutes - 1, 1, -1 do
            Wait(60000)
            Server.announce(('Server restart in %d minute(s).'):format(left), 'Restart')
        end
        Wait(60000)
        Server.announce('Server restarting now.', 'Restart')
    end)
    return { scheduled = minutes }
end)

--- Safe, read-only copy of the config (no webhooks, salts or secrets).
Http.route('GET', '/api/config', { perm = 'config.view' }, function()
    local webhooks = {}
    for k, v in pairs(Config.Discord.Webhooks) do webhooks[k] = (v ~= '') end
    return {
        roles = Config.Roles, allPermissions = Config.AllPermissions, require2fa = Config.Require2FA,
        session = { hours = Config.SessionHours, maxAttempts = Config.MaxLoginAttempts, lockoutMinutes = Config.LockoutMinutes },
        retention = Config.LogRetentionDays, privacyMode = Config.PrivacyMode, trustProxy = Config.TrustProxy,
        allowedIps = #Config.AllowedIPs, webhooksConfigured = webhooks,
        money = { threshold = Config.MoneyAlertThreshold, rapidCount = Config.RapidTransferCount, rapidSeconds = Config.RapidTransferSeconds },
        combat = Config.Combat, maxGive = Config.MaxGiveAmounts, locale = Config.Locale,
        maxCharacters = Config.MaxCharacters, liveRefreshMs = Config.LiveRefreshMs,
        optional = {
            screenshot = Exec.screenshotAvailable(),
            qbx_vehiclekeys = GetResourceState('qbx_vehiclekeys') == 'started',
        },
    }
end)
