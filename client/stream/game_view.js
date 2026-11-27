// Renders FiveM's game view into a <canvas> using the plain-WebGL hook (no Three.js dependency).
// Source of the technique: citizenfx/fivem ext/cfx-ui app.component.ts, as used by screenshot-basic
// and screencapture. Confirmed working inline in NUI by both of those official/community resources.
(function () {
  'use strict';

  const VERTEX_SRC = `
    attribute vec2 a_position;
    attribute vec2 a_texcoord;
    varying vec2 v_texcoord;
    void main() {
      gl_Position = vec4(a_position, 0.0, 1.0);
      v_texcoord = a_texcoord;
    }
  `;
  const FRAGMENT_SRC = `
    varying mediump vec2 v_texcoord;
    uniform sampler2D u_texture;
    void main() {
      gl_FragColor = texture2D(u_texture, v_texcoord);
    }
  `;

  function compile(gl, type, src) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, src);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      throw new Error('GameView: shader compile failed: ' + gl.getShaderInfoLog(shader));
    }
    return shader;
  }

  function createTexture(gl) {
    const tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    // This exact toggle sequence is what makes FiveM's NUI runtime bind the live game frame to this
    // texture instead of leaving it as the 1x1 placeholder above. It is not a normal WebGL idiom;
    // it is how CEF's custom patch recognizes "this texture wants the external game-view source".
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.MIRRORED_REPEAT);
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
    gl.texParameterf(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return tex;
  }

  /**
   * @param {HTMLCanvasElement} canvas
   * @returns {{ dispose: () => void }}
   */
  window.createGameView = function createGameView(canvas) {
    const gl = canvas.getContext('webgl', {
      antialias: false, depth: false, stencil: false, alpha: false,
      preserveDrawingBuffer: true, failIfMajorPerformanceCaveat: false,
    });
    if (!gl) throw new Error('GameView: WebGL context unavailable');

    const vertexShader = compile(gl, gl.VERTEX_SHADER, VERTEX_SRC);
    const fragmentShader = compile(gl, gl.FRAGMENT_SHADER, FRAGMENT_SRC);
    const program = gl.createProgram();
    gl.attachShader(program, vertexShader);
    gl.attachShader(program, fragmentShader);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      throw new Error('GameView: program link failed: ' + gl.getProgramInfoLog(program));
    }
    gl.useProgram(program);

    const vertexBuf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, vertexBuf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
    const texBuf = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, texBuf);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);

    const posLoc = gl.getAttribLocation(program, 'a_position');
    const texLoc = gl.getAttribLocation(program, 'a_texcoord');
    gl.bindBuffer(gl.ARRAY_BUFFER, vertexBuf);
    gl.vertexAttribPointer(posLoc, 2, gl.FLOAT, false, 0, 0);
    gl.enableVertexAttribArray(posLoc);
    gl.bindBuffer(gl.ARRAY_BUFFER, texBuf);
    gl.vertexAttribPointer(texLoc, 2, gl.FLOAT, false, 0, 0);
    gl.enableVertexAttribArray(texLoc);

    const texture = createTexture(gl);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.uniform1i(gl.getUniformLocation(program, 'u_texture'), 0);
    gl.viewport(0, 0, canvas.width, canvas.height);

    // requestAnimationFrame is throttled by Chromium for hidden/off-screen content (this canvas is
    // never shown on screen), which capped Phase 0 at ~7-9fps even though 12fps was requested.
    // setInterval on a fixed cadence is not subject to that visibility throttling. The caller passes
    // in a video track created with captureStream(0) ("manual capture only") and we call its own
    // requestFrame() right after each redraw, on the same timer, so delivered video fps matches the
    // WebGL draw rate exactly instead of depending on captureStream's own (also rAF-linked) heuristic.
    let timerId = null;
    let track = null;
    function render(targetFps) {
      if (timerId !== null) clearInterval(timerId);
      const intervalMs = 1000 / targetFps;
      timerId = setInterval(() => {
        gl.viewport(0, 0, canvas.width, canvas.height);
        gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
        if (track) track.requestFrame();
      }, intervalMs);
    }
    render(24);

    return {
      setFps: render,
      /** @param {CanvasCaptureMediaStreamTrack} t */
      setTrack(t) { track = t; },
      dispose() {
        if (timerId !== null) clearInterval(timerId);
        gl.deleteTexture(texture);
        gl.deleteBuffer(vertexBuf);
        gl.deleteBuffer(texBuf);
        gl.deleteProgram(program);
      },
    };
  };
})();
