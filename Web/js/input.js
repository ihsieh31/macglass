// Sends mouse, trackpad, keyboard, touch and Pencil input to the Mac.
const flagsOf = e => (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0) | (e.metaKey ? 8 : 0);
const LONG_PRESS = 420, SLOP = 9;

export class Input {
  constructor({ surface, send, content, active, onActivity, onEscape, onCopy }) {
    Object.assign(this, { surface, send, content, active, onActivity, onEscape, onCopy });
    this.buttons = new Set();
    this.touches = new Map();
    const block = e => e.preventDefault();
    for (const name of ['contextmenu', 'gesturestart', 'gesturechange', 'gestureend', 'dblclick', 'selectstart', 'dragstart']) document.addEventListener(name, block, { passive: false });
    // Stops iPadOS from turning touches into scrolling, zooming or synthetic mouse events.
    for (const name of ['touchstart', 'touchmove', 'touchend']) surface.addEventListener(name, block, { passive: false });
    surface.addEventListener('pointerdown', e => this.down(e));
    surface.addEventListener('pointermove', e => this.move(e));
    surface.addEventListener('pointerup', e => this.up(e));
    surface.addEventListener('pointercancel', e => this.up(e, true));
    surface.addEventListener('wheel', e => this.wheel(e), { passive: false });
    window.addEventListener('keydown', e => this.key(e, true), { capture: true });
    window.addEventListener('keyup', e => this.key(e, false), { capture: true });
    for (const name of ['blur', 'pagehide']) window.addEventListener(name, () => this.release());
    document.addEventListener('visibilitychange', () => { if (document.hidden) this.release(); });
  }

  place(e) {
    const c = this.content();
    const round = v => Math.round(v * 1e5) / 1e5;
    return { x: round((e.clientX - c.x) / c.w), y: round((e.clientY - c.y) / c.h) };
  }

  release() {
    this.buttons.clear();
    this.touches.clear();
    clearTimeout(this.pressTimer);
    this.mode = null;
    if (this.active()) this.send({ t: 'rel' });
  }

  // ---- mouse and Pencil

  down(e) {
    e.preventDefault();
    this.onActivity();
    if (!this.active()) return;
    if (e.pointerType === 'touch') return this.touchDown(e);
    try { this.surface.setPointerCapture(e.pointerId); } catch { /* pointer already gone */ }
    const button = e.pointerType === 'pen' ? 0 : e.button;
    this.buttons.add(button);
    this.send({ t: 'd', b: button, ...this.place(e), f: flagsOf(e) });
  }

  move(e) {
    if (!this.active()) return;
    if (e.pointerType === 'touch') return this.touchMove(e);
    this.onActivity();
    // Pressing a second button while the first is held arrives as a move, not as a new press.
    if (e.pointerType === 'mouse' && e.button >= 0) return this.chord(e);
    this.send({ t: 'm', ...this.place(e), f: flagsOf(e) });
  }

  chord(e) {
    const held = (e.buttons & [1, 4, 2, 8, 16][e.button]) !== 0;
    if (held === this.buttons.has(e.button)) return;
    if (held) this.buttons.add(e.button); else this.buttons.delete(e.button);
    this.send({ t: held ? 'd' : 'u', b: e.button, ...this.place(e), f: flagsOf(e) });
  }

  up(e, cancelled = false) {
    this.onActivity();
    if (!this.active()) return;
    if (e.pointerType === 'touch') return this.touchUp(e, cancelled);
    // The last release ends everything, in case an earlier one was never reported.
    for (const b of this.buttons) this.send({ t: 'u', b, ...this.place(e), f: flagsOf(e) });
    this.buttons.clear();
  }

  wheel(e) {
    e.preventDefault();
    this.onActivity();
    if (!this.active()) return;
    const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 400 : 1;
    if (e.deltaX || e.deltaY) this.send({ t: 'w', dx: e.deltaX * unit, dy: e.deltaY * unit, f: flagsOf(e) });
  }

  // ---- fingers: tap = click, hold = right click, drag = scroll, tap then drag = drag

  touchDown(e) {
    this.touches.set(e.pointerId, { x: e.clientX, y: e.clientY, startX: e.clientX, startY: e.clientY });
    clearTimeout(this.pressTimer);
    if (this.touches.size === 2) { this.mode = this.mode === 'scroll' ? 'scroll' : 'two'; return; }
    if (this.touches.size > 2) return;
    const p = this.place(e), now = performance.now(), last = this.lastTap;
    this.send({ t: 'm', ...p, f: 0 });
    if (last && now - last.at < 320 && Math.hypot(e.clientX - last.x, e.clientY - last.y) < 30) {
      this.mode = 'drag';
      this.send({ t: 'd', b: 0, ...p, f: 0 });
      return;
    }
    this.mode = 'tap';
    this.pressTimer = setTimeout(() => {
      this.mode = 'done';
      this.send({ t: 'd', b: 2, ...p, f: 0 });
      this.send({ t: 'u', b: 2, ...p, f: 0 });
    }, LONG_PRESS);
  }

  touchMove(e) {
    const t = this.touches.get(e.pointerId);
    if (!t) return;
    const dx = e.clientX - t.x, dy = e.clientY - t.y;
    if (this.mode === 'drag') { t.x = e.clientX; t.y = e.clientY; this.send({ t: 'm', ...this.place(e), f: 0 }); return; }
    if ((this.mode === 'tap' || this.mode === 'two') && Math.hypot(e.clientX - t.startX, e.clientY - t.startY) > SLOP) { clearTimeout(this.pressTimer); this.mode = 'scroll'; }
    if (this.mode !== 'scroll') return;
    t.x = e.clientX; t.y = e.clientY;
    // With two fingers down each one reports the same movement, so only the first counts.
    if (this.touches.keys().next().value === e.pointerId) this.send({ t: 'w', dx: -dx, dy: -dy, f: 0 });
  }

  touchUp(e, cancelled) {
    if (!this.touches.delete(e.pointerId)) return;
    clearTimeout(this.pressTimer);
    const p = this.place(e);
    if (this.mode === 'drag') { this.send({ t: 'u', b: 0, ...p, f: 0 }); this.mode = null; this.lastTap = null; return; }
    if (this.touches.size) return;
    if (this.mode === 'tap' && !cancelled) {
      this.send({ t: 'd', b: 0, ...p, f: 0 });
      this.send({ t: 'u', b: 0, ...p, f: 0 });
      this.lastTap = { at: performance.now(), x: e.clientX, y: e.clientY };
    } else if (this.mode === 'two' && !cancelled) {
      this.send({ t: 'd', b: 2, ...p, f: 0 });
      this.send({ t: 'u', b: 2, ...p, f: 0 });
    }
    this.mode = null;
  }

  // ---- keyboard

  key(e, down) {
    this.onActivity();
    if (down && e.code === 'Escape' && this.onEscape()) { e.preventDefault(); return; }
    if (!this.active()) return;
    e.preventDefault();
    this.send({ t: 'k', c: e.code, d: down ? 1 : 0, r: e.repeat ? 1 : 0, f: flagsOf(e) });
    if (down && !e.repeat && e.metaKey && (e.code === 'KeyC' || e.code === 'KeyX')) this.onCopy();
  }
}
