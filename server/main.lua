local RES = GetCurrentResourceName()
local startedAt = os.time()

--- Add a column when it does not exist yet (works on MySQL and MariaDB).
local function addColumn(tbl, column, definition)
    local exists = MySQL.scalar.await([[
        SELECT COUNT(*) FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?
    ]], { tbl, column }) or 0
    if exists == 0 then
        MySQL.query.await(('ALTER TABLE `%s` ADD COLUMN `%s` %s'):format(tbl, column, definition))
    end
end

-- Shield tables (also present in install.sql).
local SHIELD_TABLES = {
    [[CREATE TABLE IF NOT EXISTS `adminpanel_shield_events` (
      `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
      `citizenid` VARCHAR(50) NULL,
      `license` VARCHAR(80) NULL,
      `name` VARCHAR(80) NULL,
      `type` VARCHAR(40) NOT NULL,
      `severity` TINYINT UNSIGNED NOT NULL DEFAULT 1,
      `action` VARCHAR(12) NOT NULL DEFAULT 'log',
      `details` TEXT NULL,
      `created_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
      PRIMARY KEY (`id`),
      KEY `idx_type` (`type`, `created_at`),
      KEY `idx_license` (`license`),
      KEY `idx_created` (`created_at`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci]],
    [[CREATE TABLE IF NOT EXISTS `adminpanel_shield_settings` (
      `skey` VARCHAR(64) NOT NULL,
      `svalue` MEDIUMTEXT NOT NULL,
      `updated_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
      PRIMARY KEY (`skey`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci]],
    [[CREATE TABLE IF NOT EXISTS `adminpanel_heatmap` (
      `cell_x` INT NOT NULL,
      `cell_y` INT NOT NULL,
      `bucket` INT UNSIGNED NOT NULL,
      `n` INT UNSIGNED NOT NULL DEFAULT 0,
      PRIMARY KEY (`cell_x`, `cell_y`, `bucket`),
      KEY `idx_bucket` (`bucket`)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci]],
}

-- Migrations: version -> function. Add new entries here for future updates. ------
local migrations = {
    -- v1: initial schema from install.sql
    [1] = function()
        local sql = LoadResourceFile(RES, 'install.sql')
        assert(sql, 'install.sql not found')
        sql = sql:gsub('%-%-[^\n]*', '') -- strip comments
        for raw in sql:gmatch('[^;]+') do
            local statement = Utils.trim(raw)
            if statement ~= '' then MySQL.query.await(statement) end
        end
    end,

    -- v2: heartbeat column so crashed play sessions can be closed at the real leave time
    [2] = function()
        addColumn('adminpanel_sessions_play', 'last_heartbeat', 'TIMESTAMP NULL DEFAULT NULL')
    end,

    -- v3: 2FA flag and the identifier table used for search and alt-account detection
    [3] = function()
        addColumn('adminpanel_staff', 'totp_enabled', 'TINYINT(1) NOT NULL DEFAULT 0')
        MySQL.query.await([[
            CREATE TABLE IF NOT EXISTS `adminpanel_identifiers` (
              `license` VARCHAR(80) NOT NULL,
              `kind` VARCHAR(16) NOT NULL,
              `value` VARCHAR(80) NOT NULL,
              `last_seen` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
              PRIMARY KEY (`license`, `kind`, `value`),
              KEY `idx_value` (`kind`, `value`)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
        ]])
    end,

    -- v5: flags can be assigned to a staff member
    [5] = function()
        addColumn('adminpanel_flags', 'assigned_staff', 'INT UNSIGNED NULL DEFAULT NULL')
    end,

    -- v6: Shield (detections, settings, heatmap)
    [6] = function()
        for _, statement in ipairs(SHIELD_TABLES) do MySQL.query.await(statement) end
    end,

    -- v4: use the same collation as Qbox's tables (utf8mb4_unicode_ci) so joins/compares never fail
    [4] = function()
        local tables = MySQL.query.await([[
            SELECT TABLE_NAME AS name FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME LIKE 'adminpanel\_%' AND TABLE_COLLATION <> 'utf8mb4_unicode_ci'
        ]]) or {}
        for _, t in ipairs(tables) do
            MySQL.query.await(('ALTER TABLE `%s` CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci'):format(t.name))
        end
    end,
}

--- Apply any migrations newer than the stored schema version.
local function migrate()
    MySQL.query.await([[
        CREATE TABLE IF NOT EXISTS `adminpanel_schema_version` (
          `version` INT NOT NULL,
          `applied_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
          PRIMARY KEY (`version`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    ]])
    local current = MySQL.scalar.await('SELECT MAX(version) FROM adminpanel_schema_version') or 0
    local target = #migrations
    for v = current + 1, target do
        Utils.info(('applying database migration %d'):format(v))
        migrations[v]()
        MySQL.insert.await('INSERT INTO adminpanel_schema_version (version) VALUES (?)', { v })
    end
end

--- Delete expired sessions and old login attempts.
local function cleanup()
    MySQL.update('DELETE FROM adminpanel_sessions WHERE expires_at < NOW()')
    local days = Config.LogRetentionDays.login_attempts
    if days and days > 0 then
        MySQL.update('DELETE FROM adminpanel_login_attempts WHERE created_at < DATE_SUB(NOW(), INTERVAL ? DAY)', { days })
    end
end

--- Seconds since this resource started (shown as panel uptime).
function Utils.uptime()
    return os.time() - startedAt
end

MySQL.ready(function()
    migrate()
    Auth.bootstrapOwner()
    cleanup()

    -- tracking modules (wait for qbx_core so already-connected players can be picked up)
    while GetResourceState('qbx_core') ~= 'started' do Wait(500) end
    Playtime.init()
    Money.init()
    Combat.init()
    Activity.init()
    Housekeeping.init()
    Reports.init()
    Shield.init()

    Http.start()
    Utils.info(L('console_ready', RES))

    CreateThread(function()
        while true do
            Wait(60 * 60 * 1000)
            cleanup()
        end
    end)
end)

-- Console commands (server console only) ----------------------------------------------------

-- bladehq_debug <playtime|sessions|money|combat|activity|flags> [count]
local DEBUG_TABLES = {
    playtime = 'SELECT * FROM adminpanel_playtime ORDER BY last_seen DESC LIMIT ?',
    sessions = 'SELECT * FROM adminpanel_sessions_play ORDER BY id DESC LIMIT ?',
    money = 'SELECT * FROM adminpanel_money_logs ORDER BY id DESC LIMIT ?',
    combat = 'SELECT * FROM adminpanel_combat_logs ORDER BY id DESC LIMIT ?',
    activity = 'SELECT * FROM adminpanel_activity_logs ORDER BY id DESC LIMIT ?',
    flags = 'SELECT * FROM adminpanel_flags ORDER BY id DESC LIMIT ?',
}

RegisterCommand('bladehq_debug', function(src, args)
    if src ~= 0 then return end -- console only
    local query = DEBUG_TABLES[args[1] or '']
    if not query then
        print('usage: bladehq_debug <playtime|sessions|money|combat|activity|flags> [count]')
        return
    end
    Batch.flushAll(true)
    local rows = MySQL.query.await(query, { Utils.clampInt(args[2], 1, 50, 10) }) or {}
    print(('^2[BladeHQ] %s: %d row(s)^7'):format(args[1], #rows))
    for _, row in ipairs(rows) do print(json.encode(row)) end
end, true)

-- bladehq_adduser <username> <owner|admin|moderator|support>
RegisterCommand('bladehq_adduser', function(src, args)
    if src ~= 0 then return end
    local username, role = args[1], args[2]
    if not username or not role then
        print('usage: bladehq_adduser <username> <owner|admin|moderator|support>')
        return
    end
    local password = Crypto.randomPassword(16)
    local ok, id, err = pcall(Auth.createStaff, username, password, role, true)
    if not ok then
        print('^1[BladeHQ] could not create user (name already taken?)^7')
    elseif not id then
        print('^1[BladeHQ] ' .. tostring(err) .. '^7')
    else
        print(('^2[BladeHQ] created %s (%s)^7  one-time password: %s   (must be changed at first login)')
            :format(username:lower(), role, password))
    end
end, true)

-- bladehq_resetpw <username>  (lost password recovery; also clears 2FA and sessions)
RegisterCommand('bladehq_resetpw', function(src, args)
    if src ~= 0 then return end
    local username = Auth.cleanUsername(args[1] or '')
    if not username then
        print('usage: bladehq_resetpw <username>')
        return
    end
    local password = Crypto.randomPassword(16)
    local changed = MySQL.update.await([[
        UPDATE adminpanel_staff SET password_hash = ?, must_change_password = 1, totp_enabled = 0, totp_secret = NULL,
        disabled = 0 WHERE username = ?
    ]], { Crypto.hashPassword(password), username })
    if changed == 0 then
        print('^1[BladeHQ] no such user^7')
        return
    end
    MySQL.update.await('DELETE FROM adminpanel_sessions WHERE staff_id = (SELECT id FROM adminpanel_staff WHERE username = ?)', { username })
    print(('^2[BladeHQ] password reset for %s^7  one-time password: %s'):format(username, password))
end, true)
