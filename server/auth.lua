Auth = { COOKIE_NAME = 'qap_session', lastTotp = {} }

-- A fixed hash used to equalize timing when the username does not exist.
local dummyHash

-- Permissions ------------------------------------------------------------------

--- True when `role` grants `perm` ('*' grants everything).
function Auth.hasPermission(role, perm)
    local list = Config.Roles[role]
    if not list then return false end
    for _, p in ipairs(list) do
        if p == '*' or p == perm then return true end
    end
    return false
end

--- Full list of permission keys for a role (expands '*').
function Auth.permissionsFor(role)
    local list = Config.Roles[role]
    if not list then return {} end
    if Utils.contains(list, '*') then return Config.AllPermissions end
    return list
end

-- Staff accounts -------------------------------------------------------------------

--- Normalize and validate a username. Returns nil when invalid.
function Auth.cleanUsername(u)
    u = Utils.trim(u):lower()
    if not u:match('^[%w_%.%-]+$') or #u < 3 or #u > 32 then return nil end
    return u
end

--- Create a staff account. Returns the new id or nil + error.
function Auth.createStaff(username, password, role, mustChange)
    username = Auth.cleanUsername(username)
    if not username then return nil, 'Invalid username (3-32 chars: letters, digits, _ . -)' end
    if not Config.Roles[role] then return nil, 'Unknown role' end
    local id = MySQL.insert.await(
        'INSERT INTO adminpanel_staff (username, password_hash, role, must_change_password) VALUES (?, ?, ?, ?)',
        { username, Crypto.hashPassword(password), role, mustChange and 1 or 0 })
    return id
end

--- Create the first owner when no staff exist and print the one-time password.
function Auth.bootstrapOwner()
    local count = MySQL.scalar.await('SELECT COUNT(*) FROM adminpanel_staff') or 0
    if count > 0 then return end

    local password = Crypto.randomPassword(16)
    local id, err = Auth.createStaff(Config.FirstOwner.Username, password, 'owner', true)
    if not id then
        print('^1[BladeHQ] could not create first owner: ' .. tostring(err) .. '^7')
        return
    end
    print('^3==================================================================^7')
    print('^2[BladeHQ] ' .. L('console_owner_created') .. '^7')
    print(('  Username : %s'):format(Config.FirstOwner.Username))
    print(('  Password : %s   (one-time, you must change it at first login)'):format(password))
    print('^3==================================================================^7')
end

-- Login / sessions ---------------------------------------------------------------------

--- True when this IP or username has too many recent failed attempts.
local function isLockedOut(ipStored, username)
    local fails = MySQL.scalar.await([[
        SELECT COUNT(*) FROM adminpanel_login_attempts
        WHERE success = 0 AND created_at > DATE_SUB(NOW(), INTERVAL ? MINUTE)
          AND (ip = ? OR username = ?)
    ]], { Config.LockoutMinutes, ipStored, username }) or 0
    return fails >= Config.MaxLoginAttempts
end

--- Record a login attempt.
local function recordAttempt(ipStored, username, success)
    MySQL.insert('INSERT INTO adminpanel_login_attempts (ip, username, success) VALUES (?, ?, ?)',
        { ipStored, username:sub(1, 64), success and 1 or 0 })
end

--- Notify Discord about a failed login.
local function failedAlert(username, ip, why)
    Discord.send('logins', 'Failed panel login', {
        { name = 'Username', value = username, inline = true },
        { name = 'Reason', value = why, inline = true },
        { name = 'IP', value = Config.PrivacyMode and '(hidden)' or ip, inline = true },
    }, 15158332)
end

--- Attempt a login. Returns:
---   session { token, csrf, staff }            on success
---   { needs2fa = true }                       when a TOTP code is required
---   nil, error, status                        on failure
function Auth.login(username, password, code, ip, userAgent)
    username = Auth.cleanUsername(username)
    if type(password) ~= 'string' or #password > 128 then username = nil end
    if not username then return nil, L('login_invalid'), 401, 'login_invalid' end

    local ipStored = Utils.storeIp(ip)
    if isLockedOut(ipStored, username) then return nil, L('login_locked'), 429, 'locked' end

    local staff = MySQL.single.await([[
        SELECT id, username, password_hash, role, must_change_password, totp_secret, totp_enabled
        FROM adminpanel_staff WHERE username = ? AND disabled = 0
    ]], { username })

    local valid
    if staff then
        valid = Crypto.verifyPassword(password, staff.password_hash)
    else
        dummyHash = dummyHash or Crypto.hashPassword('dummy-password')
        Crypto.verifyPassword(password, dummyHash)
        valid = false
    end

    if not valid then
        recordAttempt(ipStored, username, false)
        failedAlert(username, ip, 'bad password')
        return nil, L('login_invalid'), 401, 'login_invalid'
    end

    -- second factor
    if staff.totp_enabled == 1 or staff.totp_enabled == true then
        if type(code) ~= 'string' or code == '' then return { needs2fa = true } end
        local counter = Crypto.totpVerify(staff.totp_secret, code)
        if counter < 0 or (Auth.lastTotp[staff.id] and counter <= Auth.lastTotp[staff.id]) then
            recordAttempt(ipStored, username, false)
            failedAlert(username, ip, 'bad 2FA code')
            return nil, L('totp_invalid'), 401, 'totp_invalid'
        end
        Auth.lastTotp[staff.id] = counter
    end

    recordAttempt(ipStored, username, true)
    -- a successful login clears earlier failures for this account
    MySQL.query('DELETE FROM adminpanel_login_attempts WHERE success = 0 AND username = ?', { username })

    local token = Crypto.randomToken(32)
    local csrf = Crypto.randomToken(24)
    MySQL.insert.await([[
        INSERT INTO adminpanel_sessions (token_hash, csrf_token, staff_id, ip, user_agent, expires_at)
        VALUES (?, ?, ?, ?, ?, DATE_ADD(NOW(), INTERVAL ? HOUR))
    ]], { Crypto.sha256(token), csrf, staff.id, ipStored, tostring(userAgent or ''):sub(1, 255), Config.SessionHours })
    MySQL.update('UPDATE adminpanel_staff SET last_login = NOW() WHERE id = ?', { staff.id })

    Discord.send('logins', 'Panel login', {
        { name = 'Staff', value = staff.username, inline = true },
        { name = 'Role', value = staff.role, inline = true },
    }, 3066993)

    return { token = token, csrf = csrf, staff = staff }
end

--- Look up a session by raw cookie token. Returns the staff/session row or nil.
function Auth.validateSession(token)
    if type(token) ~= 'string' or #token < 20 or #token > 128 then return nil end
    local row = MySQL.single.await([[
        SELECT s.id AS session_id, s.csrf_token, st.id AS staff_id, st.username, st.role,
               st.must_change_password, st.totp_enabled, st.linked_license
        FROM adminpanel_sessions s
        JOIN adminpanel_staff st ON st.id = s.staff_id
        WHERE s.token_hash = ? AND s.expires_at > NOW() AND st.disabled = 0
    ]], { Crypto.sha256(token) })
    if not row then return nil end
    row.must_change_password = (row.must_change_password == 1 or row.must_change_password == true)
    row.totp_enabled = (row.totp_enabled == 1 or row.totp_enabled == true)
    row.need2fa_setup = (Config.Require2FA[row.role] == true) and not row.totp_enabled
    row.restricted = row.must_change_password or row.need2fa_setup
    return row
end

--- Delete a session by id.
function Auth.revokeSession(sessionId)
    MySQL.update.await('DELETE FROM adminpanel_sessions WHERE id = ?', { sessionId })
end

--- Change a staff password. Other sessions of that account are revoked.
function Auth.changePassword(staff, current, new)
    if type(current) ~= 'string' or type(new) ~= 'string' or #new > 128 then
        return nil, L('err_bad_request'), 400, 'bad_request'
    end
    if #new < Config.MinPasswordLength then
        return nil, L('pw_too_short', Config.MinPasswordLength), 400, 'password_too_short', 'new'
    end
    local row = MySQL.single.await('SELECT password_hash FROM adminpanel_staff WHERE id = ?', { staff.staff_id })
    if not row or not Crypto.verifyPassword(current, row.password_hash) then
        return nil, L('pw_wrong_current'), 403, 'password_wrong', 'current'
    end
    if current == new then return nil, L('pw_same'), 400, 'password_same', 'new' end

    MySQL.update.await('UPDATE adminpanel_staff SET password_hash = ?, must_change_password = 0 WHERE id = ?',
        { Crypto.hashPassword(new), staff.staff_id })
    MySQL.update.await('DELETE FROM adminpanel_sessions WHERE staff_id = ? AND id <> ?',
        { staff.staff_id, staff.session_id })
    return true
end

-- Routes ---------------------------------------------------------------------------------

--- Public description of the logged-in staff member.
local function meData(s)
    return {
        username = s.username,
        role = s.role,
        csrf = s.csrf_token,
        mustChangePassword = s.must_change_password,
        need2faSetup = s.need2fa_setup,
        totpEnabled = s.totp_enabled,
        require2fa = Config.Require2FA[s.role] == true,
        linked = s.linked_license ~= nil and s.linked_license ~= '',
        permissions = Auth.permissionsFor(s.role),
    }
end

Http.route('POST', '/api/login', { public = true }, function(ctx)
    local b = ctx.body or {}
    local session, err, status, code = Auth.login(b.username, b.password, b.code, ctx.ip, ctx.headers['user-agent'])
    if not session then return nil, err, status, code end
    if session.needs2fa then return { needs2fa = true } end

    local cookie = ('%s=%s; Path=/; HttpOnly; SameSite=Strict; Max-Age=%d')
        :format(Auth.COOKIE_NAME, session.token, Config.SessionHours * 3600)
    if ctx.secure then cookie = cookie .. '; Secure' end
    ctx.responseHeaders['Set-Cookie'] = cookie

    return {
        csrf = session.csrf,
        username = session.staff.username,
        role = session.staff.role,
        mustChangePassword = session.staff.must_change_password == 1 or session.staff.must_change_password == true,
    }
end)

Http.route('POST', '/api/logout', { allowMustChange = true }, function(ctx)
    Auth.revokeSession(ctx.staff.session_id)
    ctx.responseHeaders['Set-Cookie'] = Auth.COOKIE_NAME .. '=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0'
    return { loggedOut = true }
end)

Http.route('GET', '/api/me', { allowMustChange = true }, function(ctx)
    return meData(ctx.staff)
end)

Http.route('POST', '/api/change-password', { allowMustChange = true }, function(ctx)
    local b = ctx.body or {}
    local ok, err, status, code, field = Auth.changePassword(ctx.staff, b.current, b.new)
    if not ok then return nil, err, status, code, field end
    return { message = L('pw_changed') }
end)

-- Own sessions ------------------------------------------------------------------------------

Http.route('GET', '/api/sessions', { allowMustChange = true }, function(ctx)
    local rows = MySQL.query.await([[
        SELECT id, UNIX_TIMESTAMP(created_at) AS created_at, UNIX_TIMESTAMP(expires_at) AS expires_at, user_agent
        FROM adminpanel_sessions WHERE staff_id = ? AND expires_at > NOW() ORDER BY id DESC LIMIT 50
    ]], { ctx.staff.staff_id }) or {}
    for _, r in ipairs(rows) do r.current = (r.id == ctx.staff.session_id) end
    return { sessions = rows }
end)

Http.route('POST', '/api/sessions/revoke', { allowMustChange = true }, function(ctx)
    local id = tonumber((ctx.body or {}).id)
    if not id then return nil, L('err_bad_request'), 400 end
    -- only the owner of the session may revoke it
    MySQL.update.await('DELETE FROM adminpanel_sessions WHERE id = ? AND staff_id = ?', { id, ctx.staff.staff_id })
    return { revoked = true }
end)

-- 2FA setup ------------------------------------------------------------------------------------

--- Percent-encode a string for use inside a URL.
local function urlEncode(s)
    return (tostring(s):gsub('[^%w%-_%.~]', function(c) return ('%%%02X'):format(c:byte()) end))
end

Http.route('POST', '/api/2fa/setup', { allowMustChange = true }, function(ctx)
    if ctx.staff.totp_enabled then return nil, '2FA is already enabled', 400 end
    local secret = Crypto.totpSecret()
    MySQL.update.await('UPDATE adminpanel_staff SET totp_secret = ?, totp_enabled = 0 WHERE id = ?',
        { secret, ctx.staff.staff_id })
    local label = urlEncode(Config.TotpIssuer) .. ':' .. urlEncode(ctx.staff.username)
    local uri = ('otpauth://totp/%s?secret=%s&issuer=%s&algorithm=SHA1&digits=6&period=30')
        :format(label, secret, urlEncode(Config.TotpIssuer))
    return { secret = secret, uri = uri }
end)

Http.route('POST', '/api/2fa/enable', { allowMustChange = true }, function(ctx)
    local row = MySQL.single.await('SELECT totp_secret FROM adminpanel_staff WHERE id = ?', { ctx.staff.staff_id })
    if not row or not row.totp_secret then return nil, L('err_bad_request'), 400 end
    local counter = Crypto.totpVerify(row.totp_secret, tostring((ctx.body or {}).code or ''))
    if counter < 0 then return nil, L('totp_invalid'), 400, 'totp_invalid', 'code' end
    Auth.lastTotp[ctx.staff.staff_id] = counter
    MySQL.update.await('UPDATE adminpanel_staff SET totp_enabled = 1 WHERE id = ?', { ctx.staff.staff_id })
    Audit.log(ctx.staff, '2fa_enabled', nil, nil, ctx.ip)
    return { enabled = true }
end)

Http.route('POST', '/api/2fa/disable', { allowMustChange = true }, function(ctx)
    if Config.Require2FA[ctx.staff.role] then return nil, '2FA is required for your role', 403 end
    local b = ctx.body or {}
    local row = MySQL.single.await('SELECT password_hash, totp_secret FROM adminpanel_staff WHERE id = ?',
        { ctx.staff.staff_id })
    if not row or type(b.password) ~= 'string' or not Crypto.verifyPassword(b.password, row.password_hash) then
        return nil, L('pw_wrong_current'), 403, 'password_wrong', 'password'
    end
    if Crypto.totpVerify(row.totp_secret, tostring(b.code or '')) < 0 then
        return nil, L('totp_invalid'), 400, 'totp_invalid', 'code'
    end
    MySQL.update.await('UPDATE adminpanel_staff SET totp_enabled = 0, totp_secret = NULL WHERE id = ?',
        { ctx.staff.staff_id })
    Audit.log(ctx.staff, '2fa_disabled', nil, nil, ctx.ip)
    return { enabled = false }
end)
