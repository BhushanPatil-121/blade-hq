// PHASE 0 PROOF OF CONCEPT. Runs on the WATCHED PLAYER's client, inside the hidden NUI frame.
// Receives an offer from the server (only the server can trigger this — see client/stream.lua),
// captures the real game view, and answers over WebRTC. No audio track is ever added.
(function () {
  'use strict';

  const canvas = document.getElementById('gv');
  let gameView = null;
  let pc = null;
  let currentSessionId = null;

  function post(event, data) {
    // Talk back to the game (client/stream.lua) through the standard NUI postMessage -> fetch bridge.
    fetch(`https://${GetParentResourceName()}/${event}`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data || {}),
    }).catch(() => {});
  }

  async function startSession(sessionId, offerSdp, iceServers) {
    if (pc) stopSession('replaced-by-new-offer');
    currentSessionId = sessionId;

    const TARGET_FPS = 24;
    try {
      canvas.width = 1280;
      canvas.height = 720;
      gameView = window.createGameView(canvas);
      // The FiveM game-view texture is not populated synchronously; the render loop's own interval
      // (started inside createGameView) needs a tick or two before the first real frame is drawn.
      await new Promise((resolve) => setTimeout(resolve, 100));

      // frameRate 0 means "manual capture only" (per spec): nothing is sent automatically, so
      // game_view.js's own render interval calls the track's requestFrame() after every redraw.
      // That keeps delivered fps tied to the actual draw rate instead of a second, independent
      // rAF-based heuristic inside captureStream that is itself subject to the same throttling.
      const stream = canvas.captureStream(0);
      const [videoTrack] = stream.getVideoTracks();
      if (!videoTrack) throw new Error('captureStream produced no video track');
      gameView.setTrack(videoTrack);
      gameView.setFps(TARGET_FPS);

      pc = new RTCPeerConnection({ iceServers: iceServers || [] });
      for (const track of stream.getTracks()) {
        const sender = pc.addTrack(track, stream);
        if (track.kind === 'video') {
          // Cap bitrate and give the encoder an explicit fps target so it doesn't spend its bitrate
          // budget on fewer, heavier frames (part of why Phase 0 measured a high kbps/frame ratio at
          // a low delivered fps). getParameters()/setParameters() round-trip (rather than replacing
          // the object outright) so fields like transactionId that the browser expects back untouched
          // are preserved.
          const params = sender.getParameters();
          if (!params.encodings || params.encodings.length === 0) params.encodings = [{}];
          params.encodings[0].maxBitrate = 1_500_000;
          params.encodings[0].maxFramerate = TARGET_FPS;
          sender.setParameters(params).catch(() => {});
        }
      }

      pc.onicecandidate = (e) => {
        if (e.candidate) post('stream_candidate', { id: sessionId, candidate: e.candidate.toJSON() });
      };
      pc.onconnectionstatechange = () => {
        post('stream_state', { id: sessionId, state: pc.connectionState });
        if (pc.connectionState === 'failed' || pc.connectionState === 'closed') stopSession('connection-' + pc.connectionState);
      };

      await pc.setRemoteDescription({ type: 'offer', sdp: offerSdp });
      const answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      post('stream_answer', { id: sessionId, sdp: pc.localDescription.sdp });
    } catch (err) {
      post('stream_failed', { id: sessionId, reason: String(err && err.message ? err.message : err) });
      stopSession('start-failed');
    }
  }

  function stopSession(reason) {
    if (gameView) { gameView.dispose(); gameView = null; }
    if (pc) { pc.getSenders().forEach((s) => s.track && s.track.stop()); pc.close(); pc = null; }
    currentSessionId = null;
  }

  window.addEventListener('message', (event) => {
    const msg = event.data || {};
    if (msg.type === 'stream_offer') void startSession(msg.id, msg.sdp, msg.iceServers);
    else if (msg.type === 'stream_candidate' && pc && msg.id === currentSessionId) {
      pc.addIceCandidate(msg.candidate).catch(() => {});
    } else if (msg.type === 'stream_stop' && msg.id === currentSessionId) {
      stopSession('server-stop');
    }
  });
})();
