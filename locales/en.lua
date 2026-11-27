Locales = Locales or {}

Locales['en'] = {
    -- generic
    err_not_found = 'Not found',
    err_forbidden = 'You do not have permission to do this',
    err_unauthorized = 'Please log in',
    err_rate_limited = 'Too many requests, slow down',
    err_bad_request = 'Invalid request',
    err_internal = 'Internal server error',
    err_csrf = 'Invalid CSRF token',
    err_ip_blocked = 'Access denied',
    err_too_large = 'Request too large',
    err_must_change_password = 'Finish the required account setup first (password change or 2FA)',
    err_offline = 'This action needs the player to be online',
    err_target = 'Player not found',
    err_admin_link = 'Your account is not linked to an in-game player. Ask the owner to link it.',
    totp_invalid = 'Invalid authentication code',
    totp_required = 'Authentication code required',

    -- auth
    login_invalid = 'Invalid username or password',
    login_locked = 'Too many failed attempts. Try again later.',
    pw_too_short = 'Password must be at least %d characters',
    pw_wrong_current = 'Current password is incorrect',
    pw_same = 'New password must differ from the current one',
    pw_changed = 'Password changed',

    -- console
    console_ready = 'Panel ready. Open http://SERVER_IP:123123/%s/',
    console_owner_created = 'First owner account created',
}

--- Translate a key using the configured locale, with optional string.format args.
---@param key string
---@return string
function L(key, ...)
    local set = Locales[Config.Locale] or Locales['en']
    local str = set[key] or key
    if select('#', ...) > 0 then
        return string.format(str, ...)
    end
    return str
end
