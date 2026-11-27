Playtime = { active = {} } -- active[source] = { id, citizenid, license, joined }

--- Open a play session row for a loaded character.
---@param src number
---@param citizenid string
---@param license string
local function openSession(src, citizenid, license)
    if Playtime.active[src] then Playtime.close(src) end
    local ids = Utils.identifiers(src)
    local id = MySQL.insert.await(
        'INSERT INTO adminpanel_sessions_play (license, citizenid, source_name, ip_hash, last_heartbeat) VALUES (?, ?, ?, ?, NOW())',
        { license, citizenid, (GetPlayerName(src) or ''):sub(1, 100), ids.iphash })
    Playtime.active[src] = { id = id, citizenid = citizenid, license = license, joined = os.time() }
end

--- Close the open session of a source and add its seconds to the summary table.
---@param src number
---@param wait boolean|nil block until written (resource stop)
function Playtime.close(src, wait)
    local s = Playtime.active[src]
    if not s then return end
    Playtime.active[src] = nil

    local seconds = math.max(0, os.time() - s.joined)
    local q1 = 'UPDATE adminpanel_sessions_play SET left_at = NOW() WHERE id = ?'
    local q2 = [[
        INSERT INTO adminpanel_playtime (citizenid, license, total_seconds, first_seen, last_seen, sessions_count)
        VALUES (?, ?, ?, DATE_SUB(NOW(), INTERVAL ? SECOND), NOW(), 1)
        ON DUPLICATE KEY UPDATE total_seconds = total_seconds + VALUES(total_seconds),
            last_seen = NOW(), sessions_count = sessions_count + 1, license = VALUES(license)
    ]]
    local p2 = { s.citizenid, s.license, seconds, seconds }
    if wait then
        MySQL.update.await(q1, { s.id })
        MySQL.insert.await(q2, p2)
    else
        MySQL.update(q1, { s.id })
        MySQL.insert(q2, p2)
    end
end

--- Close sessions left open by a crash, using the last heartbeat as the leave time.
local function closeOrphans()
    local rows = MySQL.query.await('SELECT id FROM adminpanel_sessions_play WHERE left_at IS NULL') or {}
    for _, row in ipairs(rows) do
        MySQL.insert.await([[
            INSERT INTO adminpanel_playtime (citizenid, license, total_seconds, first_seen, last_seen, sessions_count)
            SELECT citizenid, license, TIMESTAMPDIFF(SECOND, joined_at, COALESCE(last_heartbeat, joined_at)),
                   joined_at, COALESCE(last_heartbeat, joined_at), 1
            FROM adminpanel_sessions_play WHERE id = ? AND citizenid IS NOT NULL
            ON DUPLICATE KEY UPDATE total_seconds = total_seconds + VALUES(total_seconds),
                last_seen = GREATEST(last_seen, VALUES(last_seen)), sessions_count = sessions_count + 1
        ]], { row.id })
        MySQL.update.await('UPDATE adminpanel_sessions_play SET left_at = COALESCE(last_heartbeat, joined_at) WHERE id = ?', { row.id })
    end
    if #rows > 0 then Utils.info(('closed %d orphan play session(s) from a previous crash'):format(#rows)) end
end

--- Start tracking. Called once the database is ready.
function Playtime.init()
    closeOrphans()

    -- characters already loaded when this resource (re)starts
    local ok, players = pcall(function() return exports.qbx_core:GetQBPlayers() end)
    if ok and players then
        for src, player in pairs(players) do
            local pd = player.PlayerData
            if pd and pd.citizenid then openSession(tonumber(src), pd.citizenid, pd.license) end
        end
    end

    -- heartbeat: lets us recover the real leave time after a crash
    CreateThread(function()
        while true do
            Wait(60000)
            MySQL.update('UPDATE adminpanel_sessions_play SET last_heartbeat = NOW() WHERE left_at IS NULL')
        end
    end)
end

-- Character loaded (event passes the Qbox player object)
AddEventHandler('QBCore:Server:PlayerLoaded', function(player)
    local pd = player and player.PlayerData
    if not pd or not pd.source or not pd.citizenid then return end
    openSession(pd.source, pd.citizenid, pd.license)
end)

-- Character unloaded / logout
AddEventHandler('QBCore:Server:OnPlayerUnload', function(src)
    Playtime.close(tonumber(src))
end)

-- Player left the server
AddEventHandler('playerDropped', function()
    Playtime.close(tonumber(source))
end)

-- Resource stopping: close everything so no time is lost
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    for src in pairs(Playtime.active) do Playtime.close(src, true) end
end)
