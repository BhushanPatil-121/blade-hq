-- Diagnostics: browser error reports, system health, ox_inventory item images.

local RES = GetCurrentResourceName()

--- Browser error reports. Rate limited and size capped; stored in memory only.
Http.route('POST', '/api/client-error', { allowMustChange = true }, function(ctx)
    if not Http.rateLimit('cerr:' .. ctx.staff.staff_id, 30, 60) then return nil, L('err_rate_limited'), 429 end
    local b = ctx.body or {}
    local kind = (b.kind == 'unhandledrejection' or b.kind == 'render') and b.kind or 'error'
    Diag.clientError({
        t = os.time(), staff = ctx.staff.username, kind = kind,
        message = tostring(b.message or ''):sub(1, 500), stack = tostring(b.stack or ''):sub(1, 2000), url = tostring(b.url or ''):sub(1, 300),
    })
    return { logged = true }
end)

--- Health overview for the Diagnostics page.
Http.route('GET', '/api/diagnostics', { perm = 'config.view' }, function()
    local started = GetGameTimer()
    local dbOk = MySQL.scalar.await('SELECT 1') == 1
    local latency = GetGameTimer() - started

    local tables = MySQL.query.await([[
        SELECT TABLE_NAME AS name, TABLE_ROWS AS approx_rows FROM information_schema.TABLES
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME LIKE 'adminpanel\_%' ORDER BY TABLE_NAME
    ]]) or {}

    local deps = {}
    for _, name in ipairs({ 'oxmysql', 'ox_lib', 'qbx_core', 'ox_inventory', 'qbx_medical', 'qbx_vehiclekeys', 'screencapture', 'screenshot-basic' }) do
        deps[#deps + 1] = { name = name, state = GetResourceState(name) }
    end

    return {
        resource = { name = RES, version = GetResourceMetadata(RES, 'version', 0), uptime = os.time() - Diag.startedAt },
        db = { ok = dbOk, latencyMs = latency, schemaVersion = MySQL.scalar.await('SELECT MAX(version) FROM adminpanel_schema_version') },
        dependencies = deps,
        tables = tables,
        sessions = MySQL.scalar.await('SELECT COUNT(*) FROM adminpanel_sessions WHERE expires_at > NOW()') or 0,
        onlinePlayers = #Utils.onlinePlayers(),
        clientErrors = Diag.clientErrors,
        serverErrors = Diag.serverErrors,
    }
end)

--- ox_inventory item image (PNG) served through the panel so the browser never leaves our origin.
--- Falls back to 404; the UI shows a generic icon.
Http.route('GET', '/api/item-image', { rate = { limit = 3000, seconds = 60 } }, function(ctx)
    local name = tostring(ctx.query.name or '')
    if not name:match('^[%w_%-]+$') or #name > 64 then return nil, L('err_bad_request'), 400 end
    local data = LoadResourceFile('ox_inventory', 'web/images/' .. name .. '.png')
    if not data then return nil, L('err_not_found'), 404 end
    return { __raw = true, body = data, contentType = 'image/png', headers = { ['Cache-Control'] = 'private, max-age=86400' } }
end)
