Money = {}

local batch = Batch.new('adminpanel_money_logs', {
    { 'citizenid', 'text' }, { 'account', 'text' }, { 'action', 'text' }, { 'amount', 'num' },
    { 'balance_after', 'num' }, { 'reason', 'text' }, { 'related_cid', 'text' }, { 'created_at', 'ts' },
})

local rapid = {}  -- citizenid -> list of unix times of "transfer" events
local gains = {}  -- citizenid -> { start, total } accumulated gains inside the net worth window

--- Evaluate the economy flag rules for one money change.
local function checkFlags(cid, account, action, amount, reason)
    if action ~= 'add' and action ~= 'remove' then return end
    local now = os.time()

    -- 1. single large transaction
    if amount >= Config.MoneyAlertThreshold then
        Flags.add(cid, 'money_large', 2, { account = account, action = action, amount = amount, reason = reason }, 'money')
    end

    if action == 'add' then
        -- 2. money gained with no reason
        local r = (reason or ''):lower()
        if (r == '' or r == 'unknown') and amount >= Config.NoReasonAlertAmount then
            Flags.add(cid, 'money_no_reason', 2, { account = account, amount = amount }, 'money')
        end

        -- 3. many transfers in a short window
        if r:find('transfer', 1, true) then
            local list = rapid[cid] or {}
            list[#list + 1] = now
            local fresh = {}
            for _, t in ipairs(list) do
                if now - t <= Config.RapidTransferSeconds then fresh[#fresh + 1] = t end
            end
            rapid[cid] = fresh
            if #fresh >= Config.RapidTransferCount then
                Flags.add(cid, 'rapid_transfers', 2, { count = #fresh, seconds = Config.RapidTransferSeconds }, 'money')
                rapid[cid] = nil
            end
        end

        -- 4. sudden net worth jump
        local g = gains[cid]
        if not g or now - g.start > Config.NetWorthJump.Minutes * 60 then
            g = { start = now, total = 0 }
            gains[cid] = g
        end
        g.total = g.total + amount
        if g.total >= Config.NetWorthJump.Amount then
            Flags.add(cid, 'networth_jump', 3, { gained = g.total, minutes = Config.NetWorthJump.Minutes }, 'money')
            gains[cid] = nil
        end
    end
end

-- qbx_core fires this after a balance changed: (source, moneyType, amount, 'add'|'remove'|'set', reason)
AddEventHandler('QBCore:Server:OnMoneyChange', function(src, moneyType, amount, actionType, reason)
    src = tonumber(src)
    amount = tonumber(amount)
    if not src or not amount then return end
    local ch = Utils.getCharacter(src)
    if not ch then return end

    reason = reason and tostring(reason):sub(1, 255) or nil
    local money = ch.player.PlayerData.money or {}
    Batch.add(batch, {
        citizenid = ch.citizenid,
        account = tostring(moneyType):sub(1, 32),
        action = tostring(actionType):sub(1, 16),
        amount = math.floor(amount),
        balance_after = math.floor(tonumber(money[moneyType]) or 0),
        reason = reason,
        created_at = os.time(),
    })
    checkFlags(ch.citizenid, moneyType, actionType, amount, reason)
end)

--- Store a total cash/bank snapshot of every character in the DB.
local function snapshot()
    MySQL.insert([[
        INSERT INTO adminpanel_economy_snapshots (total_cash, total_bank)
        SELECT COALESCE(SUM(CAST(JSON_UNQUOTE(JSON_EXTRACT(money, '$.cash')) AS SIGNED)), 0),
               COALESCE(SUM(CAST(JSON_UNQUOTE(JSON_EXTRACT(money, '$.bank')) AS SIGNED)), 0)
        FROM players
    ]])
end

--- Start the hourly economy snapshot job.
function Money.init()
    CreateThread(function()
        Wait(60 * 1000)
        while true do
            snapshot()
            Wait(60 * 60 * 1000)
        end
    end)
end
