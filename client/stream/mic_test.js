// PHASE 0b TEST ONLY. Not part of any shipped feature. Answers one question: does
// navigator.mediaDevices.getUserMedia({ audio: true }) work inside FiveM's NUI, and does holding
// the OS microphone open this way conflict with pma-voice (which also wants exclusive mic access
// for real in-game voice chat)?
//
// This does NOT send audio anywhere. It only requests the mic, reports success/failure and basic
// track info back to the game console, and keeps the track open for a fixed window so the tester
// can talk in pma-voice at the same time and judge (by ear, on a second client) whether voice chat
// still works normally.
(function () {
  'use strict';

  function report(event, data) {
    fetch(`https://${GetParentResourceName()}/mic_test_report`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ event, data: data || {} }),
    }).catch(() => {});
  }

  let activeStream = null;

  async function runMicTest(holdSeconds) {
    report('start', { holdSeconds });
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: true });
    } catch (err) {
      // Expected shapes: NotAllowedError (permission denied/blocked), NotFoundError (no mic device
      // visible to this context), NotReadableError (device busy / already exclusively held).
      report('get_user_media_failed', { name: err && err.name, message: String(err && err.message ? err.message : err) });
      return;
    }

    activeStream = stream;
    const track = stream.getAudioTracks()[0];
    if (!track) {
      report('no_audio_track', {});
      stream.getTracks().forEach((t) => t.stop());
      activeStream = null;
      return;
    }

    report('mic_acquired', {
      label: track.label,
      enabled: track.enabled,
      muted: track.muted,
      readyState: track.readyState,
      settings: track.getSettings ? track.getSettings() : null,
    });

    // Hold the device open for the test window so a human can talk on pma-voice at the same time
    // and listen (on a second client) for whether proximity voice still transmits normally.
    let elapsed = 0;
    const tick = setInterval(() => {
      elapsed += 1;
      report('holding', { elapsedSeconds: elapsed, trackReadyState: track.readyState, trackMuted: track.muted });
      if (elapsed >= holdSeconds) {
        clearInterval(tick);
        stream.getTracks().forEach((t) => t.stop());
        activeStream = null;
        report('released', { elapsedSeconds: elapsed });
      }
    }, 1000);
  }

  window.addEventListener('message', (event) => {
    const msg = event.data || {};
    if (msg.type === 'mic_test_start') void runMicTest(msg.holdSeconds || 20);
    else if (msg.type === 'mic_test_stop' && activeStream) {
      activeStream.getTracks().forEach((t) => t.stop());
      activeStream = null;
      report('released', { manual: true });
    }
  });
})();
