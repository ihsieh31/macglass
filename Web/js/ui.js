import { Spring, SpringRect } from './spring.js';
import { icons } from './icons.js';

const PANEL = { w: 348, r: 38 };
const ORB = 48;
const HANDLE = { w: 6, h: 58 };
const EDGE = 5;

const $ = id => document.getElementById(id);

// Owns every piece of glass: where it is, how it moves, and the lettering on top of it.
export class UI {
  constructor({ onAction, onSetting, onEnd, onReconnect, onPaste }) {
    Object.assign(this, { onAction, onSetting, onEnd, onReconnect, onPaste });
    this.reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
    this.opaque = matchMedia('(prefers-reduced-transparency: reduce)').matches;

    this.tile = { power: 2.7, frost: 0.06, depth: 46, bezel: 40, alpha: 1, dark: 0, shade: 1 };
    this.status = { power: 2, frost: 0.7, depth: 22, bezel: 16, solid: 0.12, alpha: 1, dark: 1, shade: 0.35 };
    this.dock = { power: 2, frost: 0.35, depth: 20, bezel: 14, solid: 0.1, alpha: 0, dark: 0 };
    this.toast = { power: 2, frost: 1, depth: 18, bezel: 14, solid: 0.55, alpha: 0, dark: 1, shade: 0.4 };
    this.shapes = [this.tile, this.status, this.dock, this.toast];

    this.reveal = 0;
    this.statusWidth = new Spring(180, { response: 0.45, damping: 0.8 });
    this.tilePress = new Spring(1, { response: 0.3, damping: 0.6 });
    this.dockRect = new SpringRect({ x: EDGE, y: 300, w: HANDLE.w, h: HANDLE.h, r: 3 });
    this.dockAlpha = new Spring(0, { response: 0.4, damping: 1 });
    this.open = new Spring(0, { response: 0.36, damping: 1 });
    this.toastRise = new Spring(0, { response: 0.45, damping: 0.8 });
    this.glow = new Spring(0, { response: 0.35, damping: 1 });
    this.tone = new Spring(0, { response: 0.22, damping: 1 });
    this.touch = [0, 0, 0];

    const saved = JSON.parse(localStorage.getItem('dock') || 'null');
    this.side = saved?.side === 'right' ? 'right' : 'left';
    this.along = Number.isFinite(saved?.along) ? saved.along : 0.5;
    this.mode = 'handle';
    this.live = false;
    this.settings = { endAction: 'displaySleep', density: 1, audio: true, substitutesShortcuts: true };

    this.build();
    this.wireDock();
  }

  build() {
    $('tile').innerHTML = icons.laptop;
    $('orb').innerHTML = icons.controls;
    const actions = [
      ['missionControl', 'windows', '調度中心'], ['spotlight', 'search', 'Spotlight'], ['appSwitch', 'apps', '切換 App'], ['inputSource', 'globe', '輸入法'],
      ['spaceLeft', 'left', '左邊桌面'], ['spaceRight', 'right', '右邊桌面'], ['audio', 'sound', '聲音'], ['lock', 'lock', '鎖定'],
    ];
    $('actions').innerHTML = actions.map(([id, icon, label]) => `<button class="round" data-action="${id}"><span class="disc">${icons[icon]}</span><span class="label">${label}</span></button>`).join('');
    $('paste').innerHTML = `${icons.paste}<span>貼上 iPad 的剪貼簿</span>`;

    $('actions').addEventListener('click', e => {
      const name = e.target.closest('button')?.dataset.action;
      if (!name) return;
      if (name === 'audio') return this.set('audio', !this.settings.audio);
      this.onAction(name);
      // These show something on the Mac, so get out of the way.
      if (name !== 'spaceLeft' && name !== 'spaceRight' && name !== 'inputSource') this.close();
    });
    for (const group of document.querySelectorAll('.segments')) group.addEventListener('click', e => {
      const b = e.target.closest('button');
      if (b) this.set(group.dataset.key, group.dataset.key === 'density' ? Number(b.dataset.value) : b.dataset.value);
    });
    $('substitute').addEventListener('click', () => this.set('substitutesShortcuts', !this.settings.substitutesShortcuts));
    $('paste').addEventListener('click', () => { this.onPaste(); this.close(); });
    $('end').addEventListener('click', () => { this.close(); this.onEnd(); });
    $('scrim').addEventListener('pointerdown', e => { e.preventDefault(); this.close(); });
    for (const id of ['tile', 'status']) $(id).addEventListener('click', () => { if (this.canReconnect) { this.tilePress.velocity = -4; this.onReconnect(); } });
    this.showSettings(this.settings);
  }

  // ---- settings

  set(key, value) { this.settings = { ...this.settings, [key]: value }; this.showSettings(this.settings); this.onSetting(key, value); }

  showSettings(s) {
    this.settings = { ...this.settings, ...s };
    for (const group of document.querySelectorAll('.segments')) {
      const buttons = [...group.querySelectorAll('button')];
      const index = Math.max(0, buttons.findIndex(b => b.dataset.value === String(this.settings[group.dataset.key])));
      buttons.forEach((b, i) => b.setAttribute('aria-pressed', i === index));
      group.style.setProperty('--index', index);
      group.style.setProperty('--count', buttons.length);
    }
    $('substitute').setAttribute('aria-checked', this.settings.substitutesShortcuts);
    const audio = document.querySelector('[data-action=audio]');
    audio.classList.toggle('on', this.settings.audio);
    audio.querySelector('.disc').innerHTML = this.settings.audio ? icons.sound : icons.mute;
  }

  showStats(s, rtt) {
    const good = rtt === undefined || rtt < 60;
    $('quality').dataset.level = good ? 'good' : rtt < 140 ? 'fair' : 'poor';
    $('quality-text').textContent = rtt === undefined ? '已連線' : `${good ? '連線順暢' : rtt < 140 ? '連線普通' : '連線較慢'} · ${Math.max(1, Math.round(rtt))} 毫秒`;
    $('details').textContent = `每秒 ${s.fps} 張 · ${s.mbps.toFixed(1)} Mbps`;
  }

  // ---- connection screen

  setStatus({ title, hint = '', busy = false, reconnect = false, name }) {
    if (name) $('name').textContent = name;
    $('status-text').textContent = title;
    $('hint').textContent = hint;
    $('status').classList.toggle('busy', busy);
    this.canReconnect = reconnect;
    $('status').classList.toggle('button', reconnect);
    $('tile').classList.toggle('button', reconnect);
    this.statusWidth.target = $('status-text').offsetWidth + (busy ? 74 : 48);
  }

  setLive(live) {
    this.live = live;
    this.dockAlpha.target = live ? 1 : 0;
    document.body.classList.toggle('live', live);
    if (!live) this.close();
  }

  say(text, seconds = 3) {
    $('toast').textContent = text;
    this.toastRise.target = 1;
    clearTimeout(this.toastTimer);
    if (seconds) this.toastTimer = setTimeout(() => this.hush(), seconds * 1000);
  }
  hush() { this.toastRise.target = 0; }

  // ---- the handle, the button it becomes, and the panel that grows out of it

  wireDock() {
    const zone = $('orb');
    zone.addEventListener('pointerenter', e => { if (e.pointerType !== 'touch') this.setMode('orb'); });
    zone.addEventListener('pointerleave', () => { if (!this.dragging) this.rest(); });
    zone.addEventListener('pointerdown', e => {
      e.preventDefault();
      zone.setPointerCapture(e.pointerId);
      this.press = { x: e.clientX, y: e.clientY };
      this.setMode('orb');
      this.dockRect.parts.w.velocity -= 90; this.dockRect.parts.h.velocity -= 90;
    });
    zone.addEventListener('pointermove', e => {
      if (!this.press) return;
      if (!this.dragging && Math.hypot(e.clientX - this.press.x, e.clientY - this.press.y) > 7) { this.dragging = true; this.dockRect.tune(0.16, 0.9); }
      if (this.dragging) this.dockRect.to({ x: e.clientX - ORB / 2, y: e.clientY - ORB / 2 });
      this.wake();
    });
    const finish = e => {
      if (!this.press) return;
      this.press = null;
      if (this.dragging) {
        this.dragging = false;
        this.dockRect.tune(0.42, 0.72);
        this.side = e.clientX > this.w / 2 ? 'right' : 'left';
        this.along = Math.min(0.94, Math.max(0.08, e.clientY / this.h));
        localStorage.setItem('dock', JSON.stringify({ side: this.side, along: this.along }));
        this.setMode('orb');
        this.rest();
      } else if (e.type === 'pointerup') { this.setMode('panel'); }
    };
    zone.addEventListener('pointerup', finish);
    zone.addEventListener('pointercancel', finish);
    const panel = $('panel');
    panel.addEventListener('pointermove', e => { this.touch[0] = e.clientX; this.touch[1] = e.clientY; this.glow.target = 1; this.wake(); });
    panel.addEventListener('pointerleave', () => { this.glow.target = 0; this.wake(); });
  }

  rest() { clearTimeout(this.restTimer); this.restTimer = setTimeout(() => { if (this.mode === 'orb' && !this.press) this.setMode('handle'); }, 700); }
  close() { if (this.mode !== 'panel') return false; this.setMode('handle'); return true; }

  setMode(mode) {
    clearTimeout(this.restTimer);
    if (this.mode === 'panel' && mode === 'orb') return;
    this.mode = mode;
    if (mode === 'panel') this.panelHeight = $('panel').offsetHeight;
    document.body.classList.toggle('panel-open', mode === 'panel');
    this.open.target = mode === 'panel' ? 1 : 0;
    this.open.tune(mode === 'panel' ? 0.38 : 0.22, 1);
    this.dockRect.tune(mode === 'panel' ? 0.46 : 0.38, mode === 'panel' ? 0.8 : 0.86);
    this.placeDock();
    this.wake();
  }

  placeDock() {
    if (!this.w || this.dragging) return;
    const y = this.along * this.h, left = this.side === 'left';
    const at = (w, h, r, gap) => this.dockRect.to({ x: left ? gap : this.w - gap - w, y: Math.min(this.h - h - 12, Math.max(this.top + 10, y - h / 2)), w, h, r });
    if (this.mode === 'panel') at(PANEL.w, this.panelHeight, PANEL.r, 14);
    else if (this.mode === 'orb') at(ORB, ORB, ORB / 2, 10);
    else at(HANDLE.w, HANDLE.h, HANDLE.w / 2, EDGE);
  }

  /** Where the glass is heading, so its lettering is already right when it gets there. */
  get probeArea() {
    const p = this.dockRect.parts;
    return this.dragging ? this.dock : { x: p.x.target, y: p.y.target, w: p.w.target, h: p.h.target };
  }

  // ---- layout and animation

  layout(w, h, top) {
    const first = !this.w;
    Object.assign(this, { w, h, top });
    this.panelHeight = $('panel').offsetHeight;
    this.center = { x: w / 2, y: Math.round(h * 0.40) };
    this.placeDock();
    if (first) this.dockRect.snap({ x: this.dockRect.parts.x.target, y: this.dockRect.parts.y.target });
    this.statusWidth.target = $('status-text').offsetWidth + ($('status').classList.contains('busy') ? 74 : 48);
  }

  get tileRect() { return { x: this.center.x - 76, y: this.center.y - 76, w: 152, h: 152, r: 44 }; }

  step(dt) {
    if (this.reduced) for (const s of [this.dockAlpha, this.open, this.toastRise]) s.snap(s.target);
    if (this.reduced && !this.dragging) for (const s of Object.values(this.dockRect.parts)) s.snap(s.target);
    let moving = this.dockRect.step(dt);
    for (const s of [this.statusWidth, this.tilePress, this.dockAlpha, this.open, this.toastRise, this.glow, this.tone]) moving = s.step(dt) || moving;
    this.apply();
    return moving;
  }

  apply() {
    // The tile and its text hand over to the picture that grows out of them, and take it back at the end.
    const g = Math.min(1, Math.max(0, (this.reveal - 0.01) / 0.13)), a = 1 - g * g * (3 - 2 * g), k = this.tilePress.value;
    const t = this.tileRect;
    Object.assign(this.tile, { x: t.x + t.w * (1 - k) / 2, y: t.y + t.h * (1 - k) / 2, w: t.w * k, h: t.h * k, r: t.r * k, alpha: a });
    const sw = this.statusWidth.value, sy = this.center.y + 158;
    Object.assign(this.status, { x: this.center.x - sw / 2, y: sy, w: sw, h: 46, r: 23, alpha: a });
    $('connect').style.opacity = a;
    $('connect').style.visibility = a < 0.01 ? 'hidden' : 'visible';
    $('connect').style.transform = `translate(${this.center.x}px, ${this.center.y}px)`;
    $('status').style.width = `${sw}px`;

    const d = this.dockRect.value, o = Math.min(1, Math.max(0, this.open.value));
    const small = Math.min(1, Math.max(0, (d.w - HANDLE.w) / (ORB - HANDLE.w)));
    Object.assign(this.dock, d, {
      alpha: this.dockAlpha.value * (0.55 + 0.45 * small), dark: this.tone.value, power: 2 + 0.6 * o, solid: 0.1 + 0.75 * o + (this.opaque ? 0.35 : 0),
      shade: 0.1 + 0.25 * small + 0.65 * o, frost: 0.35 + 0.65 * o, bezel: 12 + 12 * o, depth: 18 + 14 * o, touch: [this.touch[0], this.touch[1], this.glow.value * o * 0.55],
    });
    // The hit area is wider than the slim handle so it is easy to catch at the screen edge.
    const hit = this.mode === 'handle' ? { x: this.side === 'left' ? 0 : this.w - 18, y: d.y - 14, w: 18, h: d.h + 28 } : d;
    const orb = $('orb');
    orb.style.transform = `translate(${hit.x}px, ${hit.y}px)`;
    orb.style.width = `${hit.w}px`; orb.style.height = `${hit.h}px`;
    orb.style.setProperty('--icon', Math.max(0, small * 1.6 - 0.6) * Math.max(0, 1 - o * 4));
    const panel = $('panel');
    const show = Math.max(0, o * 1.7 - 0.7);
    panel.style.opacity = show;
    panel.style.visibility = show > 0.01 ? 'visible' : 'hidden';
    const target = { x: this.side === 'left' ? 14 : this.w - 14 - PANEL.w, y: d.y + d.h / 2 - this.panelHeight / 2 };
    const s = 0.9 + 0.1 * o;
    panel.style.transform = `translate(${target.x}px, ${target.y}px) scale(${s})`;
    panel.style.transformOrigin = this.side === 'left' ? '0 50%' : '100% 50%';
    // Lettering never shows outside the glass while it is still growing.
    if (show > 0.01) {
      const ox = this.side === 'left' ? 0 : PANEL.w, oy = this.panelHeight / 2;
      const lx = ox + (d.x - target.x - ox) / s, ly = oy + (d.y - target.y - oy) / s;
      const right = PANEL.w - lx - d.w / s, bottom = this.panelHeight - ly - d.h / s;
      panel.style.clipPath = `inset(${ly}px ${right}px ${bottom}px ${lx}px round ${Math.max(0, d.r / s)}px)`;
    }

    const rise = this.toastRise.value, toast = $('toast'), tw = toast.offsetWidth;
    Object.assign(this.toast, { x: (this.w - tw) / 2, y: this.top - 30 + rise * 48, w: tw, h: 42, r: 21, alpha: Math.min(1, Math.max(0, rise)) });
    toast.style.opacity = Math.min(1, Math.max(0, rise * 1.6 - 0.6));
    toast.style.transform = `translate(${this.toast.x}px, ${this.toast.y}px)`;
    if (this.opaque) { this.status.solid = 0.8; this.toast.solid = 0.95; }
  }

  /** Picks light or dark glass from what is behind it, with a dead zone so it does not flicker. */
  adapt(brightness) {
    if (brightness === null) return;
    const dark = this.tone.target > 0.5;
    if (dark ? brightness > 0.55 : brightness < 0.40) this.tone.target = dark ? 0 : 1;
    $('dock').dataset.tone = this.tone.target > 0.5 ? 'dark' : 'light';
  }
}
