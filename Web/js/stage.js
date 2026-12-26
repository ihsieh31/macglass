import { VERTEX, SCENE, COPY, DOWN, UP, PROBE, GLASS } from './shaders.js';

const LEVELS = 5;

// Draws the Mac's picture and every piece of glass into one canvas, so glass can really refract the picture.
export class Stage {
  constructor(canvas) {
    this.canvas = canvas;
    this.shapes = [];
    this.content = { x: 0, y: 0, w: 1, h: 1 };
    this.reveal = 0;
    this.from = { x: 0, y: 0, w: 1, h: 1, r: 1 };
    this.time = 40;
    this.night = 0;
    this.fade = 1;
    this.video = null;
    this.hasVideo = false;
    this.start();
    canvas.addEventListener('webglcontextlost', e => e.preventDefault());
    canvas.addEventListener('webglcontextrestored', () => { this.start(); this.resize(this.w, this.h, this.dpr); });
  }

  start() {
    const gl = this.gl = this.canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, stencil: false, desynchronized: true, powerPreference: 'high-performance' });
    if (!gl) throw new Error('webgl2');
    this.programs = {};
    for (const [name, source] of Object.entries({ SCENE, COPY, DOWN, UP, PROBE, GLASS })) this.programs[name] = this.compile(source);
    gl.bindVertexArray(gl.createVertexArray());
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    this.videoTexture = this.texture();
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([0, 0, 0, 255]));
    this.probeTarget = this.target(1, 1);
    this.probing = false;
    this.smaller = this.shrinking = false;
    this.targets = null;
    this.hasVideo = false;
  }

  compile(fragment) {
    const gl = this.gl, p = gl.createProgram();
    for (const [type, source] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, fragment]]) {
      const s = gl.createShader(type);
      gl.shaderSource(s, source);
      gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS) && !gl.isContextLost()) throw new Error(gl.getShaderInfoLog(s));
      gl.attachShader(p, s);
    }
    gl.linkProgram(p);
    const uniforms = {};
    const n = gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS) || 0;
    for (let i = 0; i < n; i++) { const u = gl.getActiveUniform(p, i); uniforms[u.name] = { at: gl.getUniformLocation(p, u.name), type: u.type }; }
    return { p, uniforms };
  }

  texture() {
    const gl = this.gl, t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    for (const [k, v] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    return t;
  }

  target(w, h) {
    const gl = this.gl, texture = this.texture();
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
    const buffer = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, buffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0);
    return { texture, buffer, w, h };
  }

  resize(w, h, dpr) {
    this.w = w; this.h = h; this.dpr = dpr;
    const gl = this.gl, W = Math.round(w * dpr), H = Math.round(h * dpr);
    if (this.canvas.width !== W || this.canvas.height !== H) { this.canvas.width = W; this.canvas.height = H; }
    for (const t of this.targets || []) { gl.deleteTexture(t.texture); gl.deleteFramebuffer(t.buffer); }
    this.targets = [];
    for (let i = 0; i <= LEVELS; i++) this.targets.push(this.target(Math.max(1, W >> i), Math.max(1, H >> i)));
  }

  /** Takes ownership of a decoded frame. */
  show(frame) {
    const gl = this.gl;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.videoTexture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, frame);
    frame.close();
    this.hasVideo = true;
    this.smaller = false; // copies of the previous frame are out of date
  }

  // While the picture is shrunk into the glass it needs smaller copies of itself, or fine text turns to noise.
  shrinkable(on) {
    const gl = this.gl;
    if (this.smaller === on && this.shrinking === on) return;
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, this.videoTexture);
    // Copies left over from another picture size would make the whole texture invalid, and it would draw black.
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, on ? 1000 : 0);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, on ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR);
    if (on) gl.generateMipmap(gl.TEXTURE_2D);
    this.smaller = this.shrinking = on;
  }

  use(name, values) {
    const gl = this.gl, { p, uniforms } = this.programs[name];
    gl.useProgram(p);
    let unit = 0;
    for (const [key, value] of Object.entries(values)) {
      const u = uniforms[key];
      if (!u) continue;
      switch (u.type) {
        case gl.SAMPLER_2D:
          gl.activeTexture(gl.TEXTURE0 + unit);
          gl.bindTexture(gl.TEXTURE_2D, value);
          gl.uniform1i(u.at, unit++);
          break;
        case gl.FLOAT: gl.uniform1f(u.at, value); break;
        case gl.FLOAT_VEC2: gl.uniform2fv(u.at, value); break;
        case gl.FLOAT_VEC3: gl.uniform3fv(u.at, value); break;
        case gl.FLOAT_VEC4: gl.uniform4fv(u.at, value); break;
      }
    }
  }

  draw(target) {
    const gl = this.gl;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target ? target.buffer : null);
    gl.viewport(0, 0, target ? target.w : this.canvas.width, target ? target.h : this.canvas.height);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  render() {
    const gl = this.gl;
    if (!this.targets || gl.isContextLost()) return;
    const size = [this.w, this.h], { content: c, from: f } = this;
    const scene = {
      uVideo: this.videoTexture, uSize: size, uContent: [c.x, c.y, c.w, c.h], uFrom: [f.x, f.y, f.w, f.h], uFromRadius: f.r,
      uReveal: this.hasVideo ? this.reveal : 0, uDensity: this.dpr, uTime: this.time, uNight: this.night, uFade: this.fade,
    };
    this.shrinkable(scene.uReveal > 0 && scene.uReveal < 1);
    const visible = this.shapes.filter(s => s.alpha > 0.004 && s.w > 1 && s.h > 1);
    gl.disable(gl.BLEND);
    gl.disable(gl.SCISSOR_TEST);
    this.use('SCENE', scene);
    if (!visible.length) { this.draw(null); return; }

    this.draw(this.targets[0]);
    this.blur(visible);
    gl.disable(gl.SCISSOR_TEST);
    this.use('COPY', { uImage: this.targets[0].texture });
    this.draw(null);

    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.enable(gl.SCISSOR_TEST);
    for (const s of visible) {
      this.clip(s, 64, 1);
      this.use('GLASS', {
        uScene: this.targets[0].texture, uBlur: this.targets[1].texture, uSize: size, uRect: [s.x, s.y, s.w, s.h], uTouch: s.touch || [0, 0, 0],
        uRadius: s.r, uPower: s.power || 2, uAlpha: s.alpha, uDark: s.dark ?? 0, uFrost: s.frost ?? 0.3, uBezel: s.bezel ?? 18,
        uDepth: s.depth ?? 26, uSolid: s.solid ?? 0, uPixel: 0.6 / this.dpr, uShade: s.shade ?? 1,
      });
      this.draw(null);
    }
    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);
  }

  clip(s, margin, divide) {
    const k = this.dpr / divide, gl = this.gl;
    const x = Math.floor((s.x - margin) * k), top = Math.floor((s.y - margin) * k), w = Math.ceil((s.w + margin * 2) * k) + 1, h = Math.ceil((s.h + margin * 2) * k) + 1;
    gl.scissor(x, Math.round(this.h * k) - top - h, w, h);
  }

  // Only the area around the glass is blurred, which keeps this cheap while a small handle is on screen.
  blur(shapes) {
    const gl = this.gl;
    const x0 = Math.min(...shapes.map(s => s.x)), y0 = Math.min(...shapes.map(s => s.y));
    const area = { x: x0, y: y0, w: Math.max(...shapes.map(s => s.x + s.w)) - x0, h: Math.max(...shapes.map(s => s.y + s.h)) - y0 };
    gl.enable(gl.SCISSOR_TEST);
    for (let i = 1; i <= LEVELS; i++) {
      const from = this.targets[i - 1], to = this.targets[i];
      this.clip(area, 130, 1 << i);
      this.use('DOWN', { uImage: from.texture, uTexel: [1 / from.w, 1 / from.h] });
      this.draw(to);
    }
    for (let i = LEVELS - 1; i >= 1; i--) {
      const from = this.targets[i + 1], to = this.targets[i];
      this.clip(area, 130, 1 << i);
      this.use('UP', { uImage: from.texture, uTexel: [0.5 / from.w, 0.5 / from.h] });
      this.draw(to);
    }
  }

  /** Brightness (0...1) behind a shape, measured without stalling the GPU. Resolves a few frames later. */
  brightness(shape) {
    const gl = this.gl;
    if (!this.targets || gl.isContextLost() || this.probing) return Promise.resolve(null);
    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);
    this.use('PROBE', { uImage: this.targets[0].texture, uArea: [shape.x / this.w, 1 - (shape.y + shape.h) / this.h, shape.w / this.w, shape.h / this.h] });
    this.draw(this.probeTarget);
    const pixels = gl.createBuffer();
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, pixels);
    gl.bufferData(gl.PIXEL_PACK_BUFFER, 4, gl.STREAM_READ);
    gl.readPixels(0, 0, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, 0);
    gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
    const fence = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
    gl.flush();
    this.probing = true;
    return new Promise(resolve => {
      const finish = value => { this.probing = false; resolve(value); };
      const check = () => {
        if (gl.isContextLost()) return finish(null);
        const state = gl.clientWaitSync(fence, 0, 0);
        if (state === gl.TIMEOUT_EXPIRED) return setTimeout(check, 8);
        const out = new Uint8Array(4);
        gl.bindBuffer(gl.PIXEL_PACK_BUFFER, pixels);
        gl.getBufferSubData(gl.PIXEL_PACK_BUFFER, 0, out);
        gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
        gl.deleteBuffer(pixels);
        gl.deleteSync(fence);
        finish(out[0] / 255);
      };
      setTimeout(check, 8);
    });
  }
}
