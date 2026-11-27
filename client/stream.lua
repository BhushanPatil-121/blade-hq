-- PHASE 0 PROOF OF CONCEPT. Bridges server<->NUI for the live-watch stream on a watched player's client.
-- The player never sees or interacts with this; the NUI frame renders nothing to their screen (see
-- client/stream/index.html). Only the server can start a session (TriggerClientEvent); the NUI page
-- cannot be reached by anything the player does in-game.

RegisterNUICallback('stream_answer', function(data, cb)
    TriggerServerEvent('blade_hq:stream:answer', data.id, data.sdp)
    cb('ok')
end)

RegisterNUICallback('stream_candidate', function(data, cb)
    TriggerServerEvent('blade_hq:stream:candidate', data.id, data.candidate)
    cb('ok')
end)

RegisterNUICallback('stream_failed', function(data, cb)
    TriggerServerEvent('blade_hq:stream:failed', data.id, data.reason)
    cb('ok')
end)

RegisterNUICallback('stream_state', function(data, cb)
    Utils.debug('stream: connection state', data.id, data.state)
    cb('ok')
end)

RegisterNetEvent('blade_hq:stream:offer', function(sessionId, sdp, iceServers)
    SendNUIMessage({ type = 'stream_offer', id = sessionId, sdp = sdp, iceServers = iceServers or {} })
end)

RegisterNetEvent('blade_hq:stream:candidate', function(sessionId, candidate)
    SendNUIMessage({ type = 'stream_candidate', id = sessionId, candidate = candidate })
end)

RegisterNetEvent('blade_hq:stream:stop', function(sessionId)
    SendNUIMessage({ type = 'stream_stop', id = sessionId })
end)

-- PHASE 0b TEST ONLY: getUserMedia() mic-permission + pma-voice conflict test. ---------------------
-- Triggered by the server console command 'blade_hq_mictest' (see server/api/stream.lua), never by
-- anything the player does. Reports go back to the server as plain print()/TriggerServerEvent, which
-- the server relays to the console that started the test; nothing is stored.

RegisterNetEvent('blade_hq:mictest:start', function(holdSeconds)
    SendNUIMessage({ type = 'mic_test_start', holdSeconds = holdSeconds })
end)

RegisterNetEvent('blade_hq:mictest:stop', function()
    SendNUIMessage({ type = 'mic_test_stop' })
end)

RegisterNUICallback('mic_test_report', function(data, cb)
    TriggerServerEvent('blade_hq:mictest:report', data.event, data.data)
    cb('ok')
end)
