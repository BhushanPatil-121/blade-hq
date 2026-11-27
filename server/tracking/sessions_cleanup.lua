Housekeeping = {}

-- config key -> table, with the timestamp column used for retention
local RETENTION = {
    money = 'adminpanel_money_logs',
    combat = 'adminpanel_combat_logs',
    activity = 'adminpanel_activity_logs',
    admin = 'adminpanel_admin_logs',
}

local peakToday = 0
local peakDay = os.date('%Y-%m-%d')

--- Delete log rows older than the configured retention (0 = keep forever).
local function purge()
    for key, tbl in pairs(RETENTION) do
        local days = Config.LogRetentionDays[key]
        if days and days > 0 then
            MySQL.update(('DELETE FROM `%s` WHERE created_at < DATE_SUB(NOW(), INTERVAL ? DAY)'):format(tbl), { days })
        end
    end
    MySQL.update('DELETE FROM adminpanel_sessions WHERE expires_at < NOW()')
    Utils.debug('retention cleanup done')
end

--- Record the current player count (and today's peak) in adminpanel_stats_history.
local function sampleStats()
    local today = os.date('%Y-%m-%d')
    if today ~= peakDay then peakDay, peakToday = today, 0 end
    local count = GetNumPlayerIndices()
    if count > peakToday then peakToday = count end
    MySQL.insert('INSERT INTO adminpanel_stats_history (players_online, peak) VALUES (?, ?)', { count, peakToday })
end

--- Start the daily purge and 5-minute player count sampling.
function Housekeeping.init()
    CreateThread(function()
        Wait(30 * 1000)
        while true do
            purge()
            Wait(24 * 60 * 60 * 1000)
        end
    end)
    CreateThread(function()
        while true do
            sampleStats()
            Wait(5 * 60 * 1000)
        end
    end)
end
