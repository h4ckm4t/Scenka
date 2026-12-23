// Scenka's Shadertoy player: runs a shader from shader.json (next to the page)
// with Shadertoy's uniforms, buffers A–D and textures, in WebGL2.
//
// - iTime counts only while the page draws (a paused wallpaper does not jump ahead).
// - iMouse follows the cursor over the desktop (`scenka:pointer` from Scenka):
//   while it is there it counts as pressed (zw > 0), after it leaves as released.
// - The canvas starts at 3/4 of the CSS size and gets smaller (down to 1/3) when
//   the shader cannot keep the frame rate, so heavy shaders do not choke the GPU.
// - Music, video, webcam, cubemap and volume inputs are drawn black.
(async () => {
  'use strict';
  const canvas = document.querySelector('canvas');
  const gl = canvas.getContext('webgl2', {
    alpha: false, antialias: false, depth: false, stencil: false,
    preserveDrawingBuffer: false, powerPreference: 'high-performance',
  });
  if (!gl) { console.error('Shadertoy: brak WebGL2'); return; }
  const colorFloat = gl.getExtension('EXT_color_buffer_float');
  const floatLinear = gl.getExtension('OES_texture_float_linear');
  gl.getExtension('EXT_color_buffer_half_float');

  let doc;
  try {
    doc = await (await fetch('shader.json')).json();
  } catch (e) {
    console.error('Shadertoy: nie da się wczytać shader.json: ' + e);
    return;
  }

  // ---- Geometry: one triangle over the whole target.
  const vao = gl.createVertexArray();
  gl.bindVertexArray(vao);
  const vbo = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  gl.enableVertexAttribArray(0);
  gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);

  const vertexSource = '#version 300 es\nlayout(location = 0) in vec2 p;\nvoid main() { gl_Position = vec4(p, 0.0, 1.0); }\n';

  const samplerType = (input) => input && input.type === 'cubemap' ? 'samplerCube'
    : input && input.type === 'volume' ? 'sampler3D' : 'sampler2D';

  const header = (pass) => {
    const byChannel = {};
    for (const input of pass.inputs || []) byChannel[input.channel] = input;
    let text = '#version 300 es\n'
      + 'precision highp float;\nprecision highp int;\nprecision highp sampler2D;\n'
      + 'precision highp samplerCube;\nprecision highp sampler3D;\n'
      + '#define HW_PERFORMANCE 1\n'
      + 'uniform vec3 iResolution;\nuniform float iTime;\nuniform float iTimeDelta;\n'
      + 'uniform float iFrameRate;\nuniform int iFrame;\nuniform float iChannelTime[4];\n'
      + 'uniform vec3 iChannelResolution[4];\nuniform vec4 iMouse;\nuniform vec4 iDate;\n'
      + 'uniform float iSampleRate;\n';
    for (let c = 0; c < 4; c++) text += 'uniform ' + samplerType(byChannel[c]) + ' iChannel' + c + ';\n';
    text += 'out vec4 scenka_out;\n';
    return text;
  };

  const footer = (isImage) => '\nvoid main() {\n  vec4 color = vec4(0.0, 0.0, 0.0, 1.0);\n'
    + '  mainImage(color, gl_FragCoord.xy);\n'
    + (isImage ? '  scenka_out = vec4(color.rgb, 1.0);\n' : '  scenka_out = color;\n') + '}\n';

  const compile = (type, source, label) => {
    const shader = gl.createShader(type);
    gl.shaderSource(shader, source);
    gl.compileShader(shader);
    if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
      console.error('Shadertoy: błąd kompilacji (' + label + '): ' + gl.getShaderInfoLog(shader));
      return null;
    }
    return shader;
  };

  const vertex = compile(gl.VERTEX_SHADER, vertexSource, 'vertex');

  // ---- Textures and samplers.
  const blank2D = (() => {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
    return t;
  })();
  const blankCube = (() => {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_CUBE_MAP, t);
    for (let f = 0; f < 6; f++) {
      gl.texImage2D(gl.TEXTURE_CUBE_MAP_POSITIVE_X + f, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
    }
    return t;
  })();
  const blank3D = (() => {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_3D, t);
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA8, 1, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
    return t;
  })();
  // Keyboard: 256×3, nothing pressed.
  const keyboard = (() => {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R8, 256, 3, 0, gl.RED, gl.UNSIGNED_BYTE, new Uint8Array(256 * 3));
    return t;
  })();

  const makeSampler = (input, isFloat) => {
    const s = gl.createSampler();
    let filter = (input && input.filter) || 'linear';
    if (isFloat && !floatLinear && filter !== 'nearest') filter = 'nearest';
    const min = filter === 'nearest' ? gl.NEAREST : filter === 'mipmap' ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR;
    const mag = filter === 'nearest' ? gl.NEAREST : gl.LINEAR;
    const wrap = (input && input.wrap) === 'repeat' ? gl.REPEAT : gl.CLAMP_TO_EDGE;
    gl.samplerParameteri(s, gl.TEXTURE_MIN_FILTER, min);
    gl.samplerParameteri(s, gl.TEXTURE_MAG_FILTER, mag);
    gl.samplerParameteri(s, gl.TEXTURE_WRAP_S, wrap);
    gl.samplerParameteri(s, gl.TEXTURE_WRAP_T, wrap);
    gl.samplerParameteri(s, gl.TEXTURE_WRAP_R, wrap);
    return s;
  };

  const images = {};
  const loadImage = (input) => new Promise((resolve) => {
    if (images[input.file]) { resolve(); return; }
    const img = new Image();
    img.onload = () => {
      const t = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, t);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, input.vflip !== false);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, img);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.generateMipmap(gl.TEXTURE_2D);
      images[input.file] = { texture: t, width: img.width, height: img.height };
      resolve();
    };
    img.onerror = () => { console.warn('Shadertoy: brak tekstury ' + input.file); resolve(); };
    img.src = input.file;
  });

  // ---- Buffers A–D: two textures each (read the last frame, write the next).
  const useFloat32 = !!(colorFloat && floatLinear);
  const internalFormat = colorFloat ? (useFloat32 ? gl.RGBA32F : gl.RGBA16F) : gl.RGBA8;
  const pixelType = colorFloat ? (useFloat32 ? gl.FLOAT : gl.HALF_FLOAT) : gl.UNSIGNED_BYTE;
  const buffers = {};
  const makeTarget = (w, h) => {
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, internalFormat, w, h, 0, gl.RGBA, pixelType, null);
    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return { texture, fbo };
  };
  const resizeBuffers = (w, h) => {
    for (const name of Object.keys(buffers)) {
      const b = buffers[name];
      for (const t of b.targets) { gl.deleteTexture(t.texture); gl.deleteFramebuffer(t.fbo); }
      b.targets = [makeTarget(w, h), makeTarget(w, h)];
      b.current = 0;
    }
  };

  // ---- Programs.
  const passes = [];
  let failed = false;
  for (const pass of doc.passes || []) {
    const isImage = pass.type === 'image';
    const source = header(pass) + (doc.common ? doc.common + '\n' : '') + pass.code + footer(isImage);
    const fragment = compile(gl.FRAGMENT_SHADER, source, isImage ? 'Image' : 'Buffer ' + pass.output);
    if (!fragment || !vertex) { failed = true; continue; }
    const program = gl.createProgram();
    gl.attachShader(program, vertex);
    gl.attachShader(program, fragment);
    gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
      console.error('Shadertoy: błąd łączenia: ' + gl.getProgramInfoLog(program));
      failed = true;
      continue;
    }
    const u = (name) => gl.getUniformLocation(program, name);
    const entry = {
      pass, program, isImage,
      loc: {
        res: u('iResolution'), time: u('iTime'), delta: u('iTimeDelta'), rate: u('iFrameRate'),
        frame: u('iFrame'), mouse: u('iMouse'), date: u('iDate'), sampleRate: u('iSampleRate'),
        chTime: u('iChannelTime'), chRes: u('iChannelResolution'),
        ch: [0, 1, 2, 3].map(c => u('iChannel' + c)),
      },
      inputs: (pass.inputs || []).map(input => ({ input, sampler: makeSampler(input, input.type === 'buffer' && colorFloat) })),
    };
    if (pass.type === 'buffer' && pass.output) buffers[pass.output] = { targets: [], current: 0, mipmap: false };
    passes.push(entry);
    for (const { input } of entry.inputs) {
      if (input.type === 'texture' && input.file) await loadImage(input);
      if (input.type === 'buffer' && input.filter === 'mipmap' && buffers[input.buffer]) buffers[input.buffer].mipmap = true;
    }
  }
  if (!passes.some(p => p.isImage)) {
    console.error('Shadertoy: shader się nie skompilował' + (failed ? '' : ' (brak przebiegu Image)'));
    return;
  }

  // ---- Size: CSS size × scale, smaller when frames come too late.
  const startScale = Math.min(1, Math.max(0.2, Number(new URLSearchParams(location.search).get('scale')) || 0.75));
  let scale = startScale;
  let width = 0, height = 0;
  const resize = () => {
    const w = Math.max(1, Math.round(canvas.clientWidth * scale));
    const h = Math.max(1, Math.round(canvas.clientHeight * scale));
    if (w === width && h === height) return;
    width = w; height = h;
    canvas.width = w; canvas.height = h;
    resizeBuffers(w, h);
  };
  window.addEventListener('resize', resize);
  resize();

  // ---- Cursor (from Scenka) and frame rate.
  const mouse = [0, 0, 0, 0];
  let pressAt = null;
  window.addEventListener('scenka:pointer', (e) => {
    const d = e.detail || {};
    const x = Math.max(0, Math.min(1, Number(d.x))) * width;
    const y = (1 - Math.max(0, Math.min(1, Number(d.y)))) * height;
    mouse[0] = x; mouse[1] = y;
    if (d.active) {
      if (!pressAt) pressAt = [x, y];
      mouse[2] = Math.max(1, pressAt[0]); mouse[3] = Math.max(1, pressAt[1]);
    } else if (pressAt) {
      mouse[2] = -Math.max(1, pressAt[0]); mouse[3] = -Math.max(1, pressAt[1]);
      pressAt = null;
    }
  });
  let targetInterval = 1000 / 60;
  window.addEventListener('scenka:fps', (e) => {
    const fps = Number(e.detail) || 60;
    targetInterval = 1000 / Math.max(1, fps);
  });

  // ---- Drawing.
  let time = 0, frame = 0, last = null;
  let slowSince = null, intervals = [];
  const bindInputs = (entry, ownBuffer) => {
    const resolutions = new Float32Array(12);
    for (let c = 0; c < 4; c++) {
      gl.activeTexture(gl.TEXTURE0 + c);
      const found = entry.inputs.find(i => i.input.channel === c);
      const input = found && found.input;
      let texture = blank2D, target = gl.TEXTURE_2D, w = 1, h = 1;
      if (input) {
        if (input.type === 'cubemap') { texture = blankCube; target = gl.TEXTURE_CUBE_MAP; }
        else if (input.type === 'volume') { texture = blank3D; target = gl.TEXTURE_3D; }
        else if (input.type === 'keyboard') { texture = keyboard; w = 256; h = 3; }
        else if (input.type === 'texture' && images[input.file]) {
          texture = images[input.file].texture; w = images[input.file].width; h = images[input.file].height;
        } else if (input.type === 'buffer' && buffers[input.buffer] && buffers[input.buffer].targets.length) {
          const b = buffers[input.buffer];
          // A buffer reading itself sees the last frame; the others see their newest frame.
          texture = b.targets[b.current].texture; w = width; h = height;
        }
      }
      gl.bindTexture(gl.TEXTURE_2D, null);
      gl.bindTexture(gl.TEXTURE_CUBE_MAP, null);
      gl.bindTexture(gl.TEXTURE_3D, null);
      gl.bindTexture(target, texture);
      gl.bindSampler(c, found ? found.sampler : null);
      if (entry.loc.ch[c]) gl.uniform1i(entry.loc.ch[c], c);
      resolutions[c * 3] = w; resolutions[c * 3 + 1] = h; resolutions[c * 3 + 2] = 1;
    }
    if (entry.loc.chRes) gl.uniform3fv(entry.loc.chRes, resolutions);
  };

  const draw = (now) => {
    requestAnimationFrame(draw);
    let delta = last === null ? 1 / 60 : (now - last) / 1000;
    last = now;
    if (delta > 0.25) delta = 1 / 60;   // after a pause: no jump
    time += delta;

    // Too slow for a few seconds: draw fewer pixels.
    intervals.push(delta * 1000);
    if (intervals.length >= 90) {
      const average = intervals.reduce((a, b) => a + b, 0) / intervals.length;
      intervals = [];
      if (average > targetInterval * 1.3 && scale > 0.34) {
        slowSince = slowSince || now;
        scale = Math.max(0.33, scale * 0.8);
        console.log('Shadertoy: mniejsza rozdzielczość, ' + Math.round(scale * 100) + '% (klatka ' + average.toFixed(1) + ' ms)');
        resize();
      }
    }

    const date = new Date();
    const seconds = date.getHours() * 3600 + date.getMinutes() * 60 + date.getSeconds() + date.getMilliseconds() / 1000;
    gl.viewport(0, 0, width, height);
    for (const entry of passes) {
      const own = entry.pass.type === 'buffer' ? buffers[entry.pass.output] : null;
      if (own && !own.targets.length) continue;
      gl.useProgram(entry.program);
      const l = entry.loc;
      if (l.res) gl.uniform3f(l.res, width, height, 1);
      if (l.time) gl.uniform1f(l.time, time);
      if (l.delta) gl.uniform1f(l.delta, delta);
      if (l.rate) gl.uniform1f(l.rate, 1 / Math.max(0.001, delta));
      if (l.frame) gl.uniform1i(l.frame, frame);
      if (l.mouse) gl.uniform4f(l.mouse, mouse[0], mouse[1], mouse[2], mouse[3]);
      if (l.date) gl.uniform4f(l.date, date.getFullYear(), date.getMonth(), date.getDate(), seconds);
      if (l.sampleRate) gl.uniform1f(l.sampleRate, 44100);
      if (l.chTime) gl.uniform1fv(l.chTime, new Float32Array([time, time, time, time]));
      bindInputs(entry, own);
      if (own) {
        const next = 1 - own.current;
        gl.bindFramebuffer(gl.FRAMEBUFFER, own.targets[next].fbo);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
        own.current = next;
        if (own.mipmap) {
          gl.bindTexture(gl.TEXTURE_2D, own.targets[next].texture);
          gl.generateMipmap(gl.TEXTURE_2D);
        }
      } else {
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
      }
    }
    frame++;
  };
  console.log('Shadertoy: ' + passes.length + ' przebiegi, bufory ' + (useFloat32 ? 'RGBA32F' : colorFloat ? 'RGBA16F' : 'RGBA8')
    + ', ' + width + '×' + height);
  requestAnimationFrame(draw);
})();
