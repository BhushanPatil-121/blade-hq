-- PHASE 0 PROOF OF CONCEPT: WebRTC signaling relay for the live-watch feature.
--
-- Nobody opens a new port and nothing talks to a third-party signaling server: the admin browser
-- and the target player's NUI page both only ever talk to this resource's existing HTTP handler
-- (server/http.lua) and FiveM's own client<->server events. ICE media itself (the actual video)
-- goes directly between the player's game client and the admin's browser, using the STUN/TURN
-- servers configured below only to discover a reachable address; no video or audio is proxied
-- through this server.
--
-- Flow:
--   1. Admin browser: POST /api/stream/offer { citizenid, sdp }  -> creates a pending session, id back to the browser
--   2. Server: TriggerClientEvent to the target player's NUI with the offer
--   3. Target NUI: creates an answer, TriggerServerEvent('blade_hq:stream:answer', sessionId, sdp)
--   4. Admin browser: GET /api/stream/poll?id=<id> (every ~300ms until answer appears, then stops)
--   5. ICE candidates from both sides are relayed the same way (POST .../candidate, polled the same way)
--
-- This is intentionally simple (polling, not a socket) because it only carries the one-time signaling
-- handshake, not the video. FXServer's HTTP handler is request/response only; a websocket would need a
-- second listener, which the brief says to avoid.

Stream = { sessions = {} } -- id -> { citizenid, staffId, offer, answer, candidates = { toPlayer = {}, toAdmin = {}, }, createdAt }

local SESSION_TTL_SECONDS = 30 -- an offer that nobody answers within this long is discarded

local function newSessionId()
    return Crypto.randomToken(16)
end

CreateThread(function()
    while true do
        Wait(10000)
        local now = os.time()
        for id, s in pairs(Stream.sessions) do
            if now - s.createdAt > SESSION_TTL_SECONDS and not s.answer then
                Stream.sessions[id] = nil
            end
        end
    end
end)

--- Admin browser starts a session by posting its SDP offer for one target player.
Http.route('POST', '/api/stream/offer', { perm = 'live.watch' }, function(ctx)
    local b = ctx.body or {}
    local cid = Utils.ident(b.citizenid, 50)
    local sdp = type(b.sdp) == 'string' and b.sdp or nil
    if not cid or not sdp or #sdp > 20000 then return nil, L('err_bad_request'), 400 end

    local t = Exec.target(cid)
    if not t or not t.online then return nil, L('err_offline'), 409, 'offline_target' end

    local id = newSessionId()
    Stream.sessions[id] = {
        id = id, citizenid = cid, staffId = ctx.staff.staff_id, staffName = ctx.staff.username,
        offer = sdp, answer = nil, candidates = { toPlayer = {}, toAdmin = {} }, createdAt = os.time(),
    }
    -- Deliver the offer to the target's NUI page. The client validates that this really came from
    -- the server (it only ever reacts to this event) so a player cannot request their own stream.
    TriggerClientEvent('blade_hq:stream:offer', t.src, id, sdp, Config.Stream.IceServers)
    Utils.debug('stream: offer', id, 'to', t.src)
    return { id = id }
end)

--- Admin browser polls for the answer and any ICE candidates gathered since its last poll.
Http.route('GET', '/api/stream/poll', { perm = 'live.watch' }, function(ctx)
    local id = ctx.query.id
    local s = id and Stream.sessions[id]
    if not s then return nil, L('err_not_found'), 404 end
    if s.staffId ~= ctx.staff.staff_id then return nil, L('err_forbidden'), 403 end

    local candidates = s.candidates.toAdmin
    s.candidates.toAdmin = {}
    return { answer = s.answer, candidates = candidates, ended = s.ended == true }
end)

--- Admin browser forwards one ICE candidate to the player.
Http.route('POST', '/api/stream/candidate', { perm = 'live.watch' }, function(ctx)
    local b = ctx.body or {}
    local s = type(b.id) == 'string' and Stream.sessions[b.id]
    if not s then return nil, L('err_not_found'), 404 end
    if s.staffId ~= ctx.staff.staff_id then return nil, L('err_forbidden'), 403 end
    if type(b.candidate) ~= 'table' then return nil, L('err_bad_request'), 400 end

    local t = Exec.target(s.citizenid)
    if t and t.online then
        TriggerClientEvent('blade_hq:stream:candidate', t.src, b.id, b.candidate)
    end
    return { done = true }
end)

--- Admin browser ends the session cleanly (tab closed, "Stop Watching", navigated away).
Http.route('POST', '/api/stream/stop', { perm = 'live.watch' }, function(ctx)
    local id = (ctx.body or {}).id
    local s = id and Stream.sessions[id]
    if s and s.staffId == ctx.staff.staff_id then
        local t = Exec.target(s.citizenid)
        if t and t.online then TriggerClientEvent('blade_hq:stream:stop', t.src, id) end
        Stream.sessions[id] = nil
    end
    return { done = true }
end)

--- Target's NUI page answers the offer.
RegisterNetEvent('blade_hq:stream:answer', function(sessionId, sdp)
    local src = source
    local s = type(sessionId) == 'string' and Stream.sessions[sessionId]
    if not s or type(sdp) ~= 'string' or #sdp > 20000 then return end
    local t = Exec.target(s.citizenid)
    if not t or t.src ~= src then return end -- only the session's actual target may answer
    s.answer = sdp
    Utils.debug('stream: answer received for', sessionId)
end)

--- Target's NUI page reports it cannot start the capture (no renderer, permission denied, etc.).
RegisterNetEvent('blade_hq:stream:failed', function(sessionId, reason)
    local src = source
    local s = type(sessionId) == 'string' and Stream.sessions[sessionId]
    if not s then return end
    local t = Exec.target(s.citizenid)
    if not t or t.src ~= src then return end
    s.ended = true
    s.failReason = tostring(reason):sub(1, 200)
    Utils.debug('stream: FAILED', sessionId, s.failReason)
end)

--- Either side relays an ICE candidate toward the other.
RegisterNetEvent('blade_hq:stream:candidate', function(sessionId, candidate)
    local src = source
    local s = type(sessionId) == 'string' and Stream.sessions[sessionId]
    if not s or type(candidate) ~= 'table' then return end
    local t = Exec.target(s.citizenid)
    if not t or t.src ~= src then return end -- only the target's client can push candidates this direction
    s.candidates.toAdmin[#s.candidates.toAdmin + 1] = candidate
end)

--- Stop sending a target player's stream if they disconnect mid-session.
AddEventHandler('playerDropped', function()
    local src = tonumber(source)
    for id, s in pairs(Stream.sessions) do
        local t = Exec.target(s.citizenid)
        if t and t.src == src then s.ended = true end
    end
end)

-- PHASE 0b TEST ONLY: getUserMedia() mic-permission + pma-voice conflict test. ---------------------
-- Console-only; not reachable through the web panel or any player-facing command. Nothing is
-- recorded or stored; this just prints what the test NUI page reports to the server console.

RegisterNetEvent('blade_hq:mictest:report', function(event, data)
    local src = source
    Utils.info(('mic-test [src %s]: %s %s'):format(tostring(src), tostring(event), json.encode(data or {})))
end)

RegisterCommand('blade_hq_mictest', function(cmdSrc, args)
    if cmdSrc ~= 0 then return end -- server console only
    local targetSrc = tonumber(args[1])
    local holdSeconds = tonumber(args[2]) or 20
    if not targetSrc then
        print('usage: blade_hq_mictest <server id> [hold seconds, default 20]')
        print('  Starts a getUserMedia() test in that player\'s NUI frame. Watch this console for')
        print('  mic-test [src N]: ... lines. Have a second client nearby in voice range and talk on')
        print('  pma-voice during the hold window to check for a conflict by ear.')
        return
    end
    if GetPlayerName(targetSrc) == nil then
        print('^1[BladeHQ] no player with that server id is connected^7')
        return
    end
    TriggerClientEvent('blade_hq:mictest:start', targetSrc, holdSeconds)
    print(('^2[BladeHQ] mic test started on src %d for %d seconds^7'):format(targetSrc, holdSeconds))
end, true)

RegisterCommand('blade_hq_mictest_stop', function(cmdSrc, args)
    if cmdSrc ~= 0 then return end
    local targetSrc = tonumber(args[1])
    if not targetSrc then
        print('usage: blade_hq_mictest_stop <server id>')
        return
    end
    TriggerClientEvent('blade_hq:mictest:stop', targetSrc)
end, true)
