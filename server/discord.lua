Discord = {}

--- Send an embed to the webhook configured for `kind` (admin, bans, money, flags, logins).
--- Does nothing when no URL is configured. This is the only outbound call the resource makes.
---@param kind string
---@param title string
---@param fields table|nil list of { name = '', value = '' }
---@param color number|nil
function Discord.send(kind, title, fields, color)
    local url = Config.Discord.Webhooks[kind]
    if not url or url == '' then return end

    local embedFields = {}
    for _, f in ipairs(fields or {}) do
        embedFields[#embedFields + 1] = {
            name = tostring(f.name):sub(1, 250),
            value = tostring(f.value):sub(1, 1000),
            inline = f.inline == true,
        }
    end

    PerformHttpRequest(url, function() end, 'POST', json.encode({
        username = Config.Discord.BotName,
        embeds = {{
            title = tostring(title):sub(1, 250),
            color = color or 3447003,
            fields = embedFields,
            timestamp = os.date('!%Y-%m-%dT%H:%M:%SZ'),
        }},
    }), { ['Content-Type'] = 'application/json' })
end
