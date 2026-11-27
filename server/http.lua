Http = {
    routes = {},   -- key: "METHOD /api/path" -> { handler, public, perm, allowMustChange }
    buckets = {},  -- rate limit buckets
}

local RES = GetCurrentResourceName()
local MAX_BODY = 64 * 1024

local MIME = {
    html = 'text/html; charset=utf-8',
    css = 'text/css; charset=utf-8',
    js = 'application/javascript; charset=utf-8',
    json = 'application/json; charset=utf-8',
    png = 'image/png',
    jpg = 'image/jpeg',
    jpeg = 'image/jpeg',
    webp = 'image/webp',
    svg = 'image/svg+xml',
    ico = 'image/x-icon',
    woff2 = 'font/woff2',
}

local SECURITY_HEADERS = {
    ['X-Frame-Options'] = 'DENY',
    ['X-Content-Type-Options'] = 'nosniff',
    ['Referrer-Policy'] = 'no-referrer',
    ['Content-Security-Policy'] = "default-src 'self'; img-src 'self' data: blob:; style-src 'self'; script-src 'self'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'",
}

-- Helpers --------------------------------------------------------------------

--- Resolve the client IP. Forwarded headers are trusted only when Config.TrustProxy is true.
local function getIp(req)
    local ip = tostring(req.address or 'unknown')
    if Config.TrustProxy and req.headers['x-forwarded-for'] then
        ip = req.headers['x-forwarded-for']:match('^%s*([^,%s]+)') or ip
    end
    -- strip a ":port" suffix from IPv4 addresses
    return ip:match('^(%d+%.%d+%.%d+%.%d+):%d+$') or ip
end

--- Write a response with the security headers applied.
local function send(res, code, body, contentType, extra)
    local h = { ['Content-Type'] = contentType, ['Cache-Control'] = 'no-store' }
    for k, v in pairs(SECURITY_HEADERS) do h[k] = v end
    for k, v in pairs(extra or {}) do h[k] = v end
    res.writeHead(code, h)
    res.send(body or '')
end

-- Default machine-readable code per HTTP status (handlers may supply a more specific one).
local STATUS_CODES = {
    [400] = 'bad_request', [401] = 'unauthorized', [403] = 'forbidden', [404] = 'not_found', [405] = 'method_not_allowed',
    [409] = 'conflict', [413] = 'too_large', [429] = 'rate_limited', [500] = 'internal',
}

--- Send a JSON error envelope: { ok = false, error = <English text>, code = <machine code>, field = <form field or nil> }.
local function sendError(res, status, message, errorCode, field)
    send(res, status, json.encode({ ok = false, error = message, code = errorCode or STATUS_CODES[status], field = field }), MIME.json)
end

--- Parse the Cookie header into a table.
local function parseCookies(header)
    local out = {}
    for k, v in tostring(header or ''):gmatch('([^=;%s]+)=([^;]*)') do out[k] = v end
    return out
end

-- Rate limiting ----------------------------------------------------------------

--- Count a hit for `key`; returns false when the limit is exceeded in the window.
function Http.rateLimit(key, limit, seconds)
    local now = GetGameTimer()
    local b = Http.buckets[key]
    if not b or now - b.start > seconds * 1000 then
        b = { start = now, count = 0 }
        Http.buckets[key] = b
    end
    b.count = b.count + 1
    return b.count <= limit
end

CreateThread(function()
    while true do
        Wait(60000)
        local now = GetGameTimer()
        for k, b in pairs(Http.buckets) do
            if now - b.start > 120000 then Http.buckets[k] = nil end
        end
    end
end)

-- Routing ------------------------------------------------------------------------

--- Register an API route.
--- opts: public (no session), perm (permission key), allowMustChange (usable while a password change is pending)
--- handler(ctx) returns data, or nil + errorMessage + httpStatus.
function Http.route(method, path, opts, handler)
    Http.routes[method .. ' ' .. path] = {
        handler = handler,
        public = opts.public == true,
        perm = opts.perm,
        allowMustChange = opts.allowMustChange == true,
        rate = opts.rate, -- optional { limit, seconds } overriding the default API limit for this route
    }
end

--- Serve a static file from web/ with path traversal protection.
local function serveStatic(req, res, path)
    if req.method ~= 'GET' and req.method ~= 'HEAD' then
        return sendError(res, 405, L('err_bad_request'))
    end
    if path == '/' or path == '' then path = '/index.html' end

    -- whitelist characters, reject traversal and hidden files
    if not path:match('^/[%w_%-%./]+$') or path:find('..', 1, true) or path:find('/.', 1, true) or path:find('//', 1, true) then
        return sendError(res, 404, L('err_not_found'))
    end

    -- single-page app: any extension-less path (/players, /staff, ...) returns index.html and the router takes over
    if not path:match('%.%w+$') then path = '/index.html' end

    local ext = path:match('%.(%w+)$')
    local mime = ext and MIME[ext:lower()]
    if not mime then return sendError(res, 404, L('err_not_found')) end

    local content = LoadResourceFile(RES, 'web' .. path)
    if not content then return sendError(res, 404, L('err_not_found')) end

    local extra = {}
    if ext == 'html' then
        -- <base href> makes relative URLs work with or without a trailing slash and when the folder is renamed
        local root = Config.BasePath or ('/' .. RES .. '/')
        local dir = path:match('^(.*/)[^/]*$') or '/'
        local base = root .. dir:sub(2)
        content = content:gsub('{{BASE}}', function() return base end)

        -- per-request nonce so the page's own runtime <style> tags (UI libraries) are allowed without 'unsafe-inline'
        local nonce = Crypto.randomToken(16)
        content = content:gsub('{{NONCE}}', function() return nonce end)
        extra['Content-Security-Policy'] = SECURITY_HEADERS['Content-Security-Policy']:gsub(
            "style%-src 'self'", function() return "style-src 'self' 'nonce-" .. nonce .. "'" end)
    end

    -- html is always revalidated; hashed build assets never change; legacy js/css revalidate; libraries are cached
    local cache = 'public, max-age=300'
    if ext == 'html' then cache = 'no-cache'
    elseif path:find('^/assets/') then cache = 'public, max-age=31536000, immutable'
    elseif ext == 'js' or ext == 'css' then cache = 'no-cache'
    end
    if path:find('^/vendor/') then cache = 'public, max-age=86400' end
    extra['Cache-Control'] = cache
    send(res, 200, content, mime, extra)
end
--- Run a matched API route through the middleware chain (session, CSRF, permission).
local function runApi(req, res, ctx, body)
    local route = Http.routes[req.method .. ' ' .. ctx.path]
    if not route then return sendError(res, 404, L('err_not_found')) end

    local rl = route.rate or (route.public and Config.RateLimit.Login or Config.RateLimit.Api)
    local bucket = route.rate and ('route:' .. ctx.path .. ':') or (route.public and 'login:' or 'api:')
    if not Http.rateLimit(bucket .. ctx.ip, rl.limit, rl.seconds) then
        return sendError(res, 429, L('err_rate_limited'))
    end

    if not route.public then
        local cookies = parseCookies(req.headers['cookie'])
        local staff = Auth.validateSession(cookies[Auth.COOKIE_NAME])
        if not staff then return sendError(res, 401, L('err_unauthorized')) end
        ctx.staff = staff

        if req.method ~= 'GET' and req.headers['x-csrf-token'] ~= staff.csrf_token then
            return sendError(res, 403, L('err_csrf'), 'csrf')
        end
        if staff.restricted and not route.allowMustChange then
            return sendError(res, 403, L('err_must_change_password'), 'restricted')
        end
        if route.perm and not Auth.hasPermission(staff.role, route.perm) then
            return sendError(res, 403, L('err_forbidden'))
        end
    end

    if body and body ~= '' then
        local ok, parsed = pcall(json.decode, body)
        if not ok or type(parsed) ~= 'table' then return sendError(res, 400, L('err_bad_request')) end
        ctx.body = parsed
    end

    -- handlers return: data  |  nil, message, status, code, field
    local ok, data, err, status, code, field = pcall(route.handler, ctx)
    if not ok then
        print(('^1[BladeHQ] route error %s %s: %s^7'):format(req.method, ctx.path, tostring(data)))
        if Diag then Diag.serverError(req.method, ctx.path, tostring(data)) end
        return sendError(res, 500, L('err_internal'))
    end
    if data == nil and err then return sendError(res, status or 400, err, code, field) end
    if type(data) == 'table' and data.__raw then
        -- non-JSON response (CSV export, etc.)
        local headers = data.headers or {}
        for k, v in pairs(ctx.responseHeaders) do headers[k] = v end
        return send(res, 200, data.body, data.contentType or 'text/plain; charset=utf-8', headers)
    end
    send(res, 200, json.encode({ ok = true, data = data }), MIME.json, ctx.responseHeaders)
end

--- Entry point for every HTTP request to this resource.
local function handleRequest(req, res)
    local headers = {}
    for k, v in pairs(req.headers or {}) do headers[tostring(k):lower()] = v end
    req.headers = headers

    local ip = getIp(req)
    if #Config.AllowedIPs > 0 and not Utils.contains(Config.AllowedIPs, ip) then
        return sendError(res, 403, L('err_ip_blocked'), 'ip_blocked')
    end

    local rawPath, query = tostring(req.path or '/'):match('^([^?]*)%??(.*)$')
    local ctx = {
        ip = ip,
        method = req.method,
        path = rawPath,
        query = Utils.parseQuery(query),
        headers = headers,
        responseHeaders = {},
        secure = Config.TrustProxy and headers['x-forwarded-proto'] == 'https',
    }

    if not rawPath:match('^/api/') then
        if not Http.rateLimit('static:' .. ip, Config.RateLimit.Static.limit, Config.RateLimit.Static.seconds) then
            return sendError(res, 429, L('err_rate_limited'))
        end
        return serveStatic(req, res, rawPath)
    end

    if req.method == 'GET' then
        return runApi(req, res, ctx, nil)
    end

    -- Methods with a body: wait for the data handler, with a fallback for empty bodies.
    local done = false
    local function finish(body)
        if done then return end
        done = true
        if #body > MAX_BODY then return sendError(res, 413, L('err_too_large')) end
        runApi(req, res, ctx, body)
    end
    req.setDataHandler(function(body) finish(body or '') end)
    SetTimeout(2000, function() finish('') end)
end

--- Register the HTTP handler with FiveM.
function Http.start()
    SetHttpHandler(handleRequest)
end
