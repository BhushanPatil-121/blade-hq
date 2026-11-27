-- Game-side executors for money and items. Online players are changed ONLY through exports
-- (qbx_core / ox_inventory) so live state is never overwritten; offline players are changed in the DB.

local ACCOUNTS = { cash = true, bank = true, crypto = true }

--- Add/remove/set money for a character (online or offline). qbx_core handles both when given a citizenid.
---@param t table target
---@param op string 'add'|'remove'|'set'
---@param account string
---@param amount number
---@param reason string
function Exec.money(t, op, account, amount, reason)
    if not ACCOUNTS[account] then return false, 'Unknown account' end
    local fn = ({ add = 'AddMoney', remove = 'RemoveMoney', set = 'SetMoney' })[op]
    if not fn then return false, 'Unknown operation' end

    local ok, success = pcall(function() return exports.qbx_core[fn](exports.qbx_core, t.citizenid, account, amount, reason) end)
    if not ok or not success then
        return false, 'qbx_core refused the change (not enough money, or the account does not exist)'
    end

    -- online changes are logged by the money tracker through qbx_core's event; offline ones fire no event
    if not t.online then
        local balance = MySQL.scalar.await(("SELECT CAST(JSON_UNQUOTE(JSON_EXTRACT(money, '$.%s')) AS SIGNED) FROM players WHERE citizenid = ?")
            :format(account), { t.citizenid })
        MySQL.insert('INSERT INTO adminpanel_money_logs (citizenid, account, action, amount, balance_after, reason) VALUES (?, ?, ?, ?, ?, ?)',
            { t.citizenid, account, op, amount, balance or 0, reason:sub(1, 255) })
    end
    return true, ('%s %d %s'):format(op, amount, account), { op = op, account = account, amount = amount }
end

-- Offline inventory (players.inventory JSON) ---------------------------------------------------

--- Run `mutator(items)` on an offline character's inventory and save it. Refuses if the player came online.
local function editOffline(citizenid, mutator)
    if Utils.onlineByCitizenId(citizenid) then return false, 'Player is online now; retry' end
    local raw = MySQL.scalar.await('SELECT inventory FROM players WHERE citizenid = ?', { citizenid })
    local items = Utils.decode(raw, {})
    local ok, msg = mutator(items)
    if not ok then return false, msg end
    MySQL.update.await('UPDATE players SET inventory = ? WHERE citizenid = ?', { json.encode(items), citizenid })
    return true, msg
end

--- Lowest free slot, or nil when the inventory is full.
local function freeSlot(items)
    local used = {}
    for _, i in ipairs(items) do used[i.slot] = true end
    for s = 1, Config.OfflineInventorySlots do
        if not used[s] then return s end
    end
    return nil
end

--- Validate that an item exists and is allowed; returns its definition or nil + error.
local function itemDef(name)
    if type(name) ~= 'string' or not name:match('^[%w_%-%.]+$') then return nil, 'Invalid item name' end
    if Utils.contains(Config.ItemBlacklist, name) then return nil, 'This item is blacklisted' end
    local def = Utils.items()[name]
    if not def then return nil, 'Unknown item' end
    return def
end

--- Log an item change made from the panel into the activity log.
local function logItem(t, category, name, count, staffName)
    Activity.log(t.citizenid, t.license, category, { item = name, count = count, by = 'panel:' .. staffName })
end

--- Give an item (online via ox_inventory, offline via DB).
function Exec.giveItem(t, name, count, metadata, staffName)
    local def, err = itemDef(name)
    if not def then return false, err end

    if t.online then
        local ok, success, response = pcall(function()
            return exports.ox_inventory:AddItem(t.src, name, count, metadata)
        end)
        if not ok or not success then
            return false, 'Could not add the item (' .. tostring(ok and response or success) .. ')'
        end
    else
        local ok, msg = editOffline(t.citizenid, function(items)
            local stackable = def.stack ~= false
            local remaining = count
            if stackable and (metadata == nil or next(metadata) == nil) then
                for _, i in ipairs(items) do
                    if i.name == name and (i.metadata == nil or next(i.metadata) == nil) then
                        i.count = (i.count or 1) + remaining
                        remaining = 0
                        break
                    end
                end
            end
            while remaining > 0 do
                local slot = freeSlot(items)
                if not slot then return false, 'Inventory is full' end
                local n = stackable and remaining or 1
                items[#items + 1] = { name = name, count = n, slot = slot, metadata = metadata or {} }
                remaining = remaining - n
            end
            return true, 'ok'
        end)
        if not ok then return false, msg end
    end
    logItem(t, 'item_add', name, count, staffName)
    return true, ('Gave %dx %s'):format(count, name), { item = name, count = count }
end

--- Remove an item. slot is optional (remove from that slot only).
function Exec.removeItem(t, name, count, slot, staffName)
    if type(name) ~= 'string' or not name:match('^[%w_%-%.]+$') then return false, 'Invalid item name' end

    if t.online then
        local ok, success = pcall(function() return exports.ox_inventory:RemoveItem(t.src, name, count, nil, slot) end)
        if not ok or not success then return false, 'Could not remove that item/amount' end
    else
        local ok, msg = editOffline(t.citizenid, function(items)
            local have = 0
            for _, i in ipairs(items) do
                if i.name == name and (not slot or i.slot == slot) then have = have + (i.count or 1) end
            end
            if have < count then return false, 'The player does not have enough of that item' end
            local remaining = count
            for idx = #items, 1, -1 do
                local i = items[idx]
                if remaining > 0 and i.name == name and (not slot or i.slot == slot) then
                    local take = math.min(i.count or 1, remaining)
                    i.count = (i.count or 1) - take
                    remaining = remaining - take
                    if i.count <= 0 then table.remove(items, idx) end
                end
            end
            return true, 'ok'
        end)
        if not ok then return false, msg end
    end
    logItem(t, 'item_remove', name, count, staffName)
    return true, ('Removed %dx %s'):format(count, name), { item = name, count = count }
end

--- Remove every item.
function Exec.clearInventory(t, staffName)
    if t.online then
        local ok = pcall(function() exports.ox_inventory:ClearInventory(t.src) end)
        if not ok then return false, 'Could not clear the inventory' end
    else
        local ok, msg = editOffline(t.citizenid, function(items)
            for i = #items, 1, -1 do items[i] = nil end
            return true, 'ok'
        end)
        if not ok then return false, msg end
    end
    logItem(t, 'item_remove', '*all*', 0, staffName)
    return true, 'Inventory cleared'
end
