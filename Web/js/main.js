import { Stage } from './stage.js';
import { UI } from './ui.js';
import { Link } from './link.js';
import { FrameQueue, VideoReceiver } from './video.js';
import { AudioPlayer } from './audio.js';
import { Input } from './input.js';
import { Spring } from './spring.js';

// The build script replaces this, so the Mac can tell when an iPad still shows an older page.
const VERSION = 'dev';
const canvas = document.getElementById('stage');
const stage = new Stage(canvas);
const audio = new AudioPlayer({
  onBlocked: () => { if (!askedForClick && reveal.target === 1) { askedForClick = true; ui.say('點一下畫面，就能聽到 Mac 的聲音', 5); } },
  onUnsupported: () => { if (link.live && link.audioCodec !== 'pcm') link.openAudio('pcm'); },
});
const reveal = new Spring(0, { response: 0.72, damping: 1 });
const fade = new Spring(1, { response: 0.4, damping: 1 });
const night = new Spring(0, { response: 1.6, damping: 1 });

let view = { w: 0, h: 0, dpr: 1, room: { x: 0, y: 0, w: 0, h: 0 } };
let display = null;
const pictures = new FrameQueue();
let clipFromMac = '';
let clipWaiters = [];
let endedBy = null;
let askedForClick = false;

// ---- drawing: only when something changed

let drawn = 0, scheduled = false, last = 0, dirty = true, lastProbe = 0, probedMode;
function wake() { dirty = true; if (!scheduled) { scheduled = true; requestAnimationFrame(frame); } }
function frame(now) {
  scheduled = false;
  const dt = Math.min(0.1, (now - (last || now)) / 1000 || 1 / 60);
  last = now;
  const picture = pictures.next(now);
  if (picture) { stage.show(picture); dirty = true; drawn++; }
  let moving = false;
  if (ui.reduced) reveal.snap(reveal.target);
  for (const s of [reveal, fade, night]) moving = s.step(dt) || moving;
  ui.reveal = reveal.value;
  moving = ui.step(dt) || moving;
  const wallpaper = reveal.value < 0.999;
  if (wallpaper && !ui.reduced) { stage.time += dt; moving = true; }
  Object.assign(stage, { reveal: Math.min(1, Math.max(0, reveal.value)), fade: fade.value, night: night.value, from: ui.tileRect, shapes: ui.shapes });
  if (dirty || moving) stage.render();
  dirty = false;
  if (now - lastProbe > 300 || ui.mode !== probedMode) { lastProbe = now; probedMode = ui.mode; probe(); }
  if (reveal.value < 0.001 && reveal.target === 0 && !link.live) stage.hasVideo = false;
  if (moving || pictures.length) { scheduled = true; requestAnimationFrame(frame); } else { last = 0; }
}
async function probe() {
  if (ui.dockAlpha.target) ui.adapt(await stage.brightness(ui.probeArea));
  if (!ui.tone.resting) wake();
}

// ---- interface

const ui = new UI({
  onAction: name => link.send({ t: 'act', n: name }),
  onSetting: (key, value) => { if (key === 'audio') audio.setEnabled(value); link.send({ t: 'set', k: key, v: value }); wake(); },
  onEnd: () => { endedBy = 'user'; link.end(); },
  onReconnect: () => { audio.unlock(); begin(); },
  onPaste: pasteFromIPad,
});
ui.wake = wake;

// Everything is measured from the canvas itself: on iPadOS the window's reported size and what CSS makes of it can
// disagree just after launch. The picture stays inside the part that is really visible: below the status bar, above
// the home indicator and clear of the rounded corners.
function measure() {
  const box = canvas.getBoundingClientRect(), css = getComputedStyle(document.getElementById('safe'));
  const [top, right, bottom, left] = ['Top', 'Right', 'Bottom', 'Left'].map(k => parseFloat(css['padding' + k]) || 0);
  const sides = [screen.width, screen.height].sort((a, b) => a - b);
  // The strip below the picture is where the pointer lands when it goes for the Mac's Dock. Without it the pointer would
  // hit the iPad's own edge there, and iPadOS brings up its Dock, which a web page cannot prevent.
  const margin = Math.max(bottom, 20);
  const visible = Math.min(box.height, visualViewport ? visualViewport.height * visualViewport.scale : Infinity, box.width > box.height ? sides[0] : sides[1]);
  return { w: box.width, h: box.height, dpr: Math.min(devicePixelRatio || 1, 3), room: { x: left, y: top, w: box.width - left - right, h: visible - top - margin } };
}
function layout() {
  const next = measure();
  if (JSON.stringify(next) === JSON.stringify(view)) return false;
  view = next;
  stage.resize(view.w, view.h, view.dpr);
  ui.layout(view.w, view.h, view.room.y);
  placeContent();
  wake();
  return true;
}
const viewport = () => ({ w: view.room.w, h: view.room.h, s: view.dpr });

function placeContent() {
  const room = view.room;
  const size = display ? { w: display.pw / view.dpr, h: display.ph / view.dpr } : room;
  let scale = Math.min(room.w / size.w, room.h / size.h);
  // Same size as the iPad's own pixels: do not resample, so text stays perfectly sharp.
  if (Math.abs(scale - 1) < 0.004) scale = 1;
  const snap = v => Math.round(v * view.dpr) / view.dpr;
  // A resampled picture may be a hair off the iPad's shape through rounding; fill the last line instead of leaving it black.
  const fill = (v, all) => scale !== 1 && all - v < 1.5 ? all : snap(v);
  const w = fill(size.w * scale, room.w), h = fill(size.h * scale, room.h);
  stage.content = { x: snap(room.x + (room.w - w) / 2), y: snap(room.y + (room.h - h) / 2), w, h };
}

let resizeTimer;
function relayout() {
  if (!layout()) return;
  clearTimeout(resizeTimer);
  resizeTimer = setTimeout(() => { link.resize(viewport()); reportLayout(); }, 250);
}

// ---- connection

const video = new VideoReceiver({
  onFrame: (f, stamp) => {
    const at = performance.now();
    watch(at - touchedAt > 1500);
    pictures.push(f, stamp, at);
    if (reveal.target === 0 && link.live && display) enter();
    wake();
  },
  onAck: n => link.ack(n),
  onNeedKey: () => link.send({ t: 'key' }),
});

// Nobody touches mouse or keyboard: an even picture matters more than an immediate one.
let touchedAt = 0;
function watch(on) { if (pictures.watch(on, performance.now())) link.send({ t: 'watch', v: on }); }

const codecs = await VideoReceiver.supportedCodecs();
const link = new Link({ codecs, audioCodec: await AudioPlayer.codec(), version: VERSION });

function begin() {
  endedBy = null;
  night.target = 0;
  if (!codecs.length) return ui.setStatus({ title: '這個瀏覽器不支援', hint: '請用 iPad 的 Safari 開啟，並更新到最新的 iPadOS' });
  ui.setStatus({ title: '正在連線', busy: true });
  link.open(viewport());
  wake();
}

function enter() {
  reveal.target = 1;
  fade.target = 1;
  ui.setLive(true);
  ui.hush();
  keepAwake();
}
function leave() {
  reveal.target = 0;
  fade.target = 1;
  ui.setLive(false);
  ui.hush();
  video.reset();
  pictures.clear();
  display = null;
  letSleep();
  wake();
}

link.addEventListener('connecting', ({ detail: { attempt } }) => {
  if (reveal.target === 1 || attempt < 2) return;
  if (attempt === 3) knock();
  if (attempt < 9) ui.setStatus({ title: '正在喚醒 Mac', hint: attempt > 4 ? '如果 Mac 正在完全睡眠，會在下次短暫醒來時自動連上' : '', busy: true });
  else ui.setStatus({ title: '找不到 Mac，持續嘗試中', hint: '請確認 iPad 的 Tailscale 已開啟，Mac 有電且連著網路', busy: true });
  night.target = attempt > 2 ? 1 : 0;
  if (attempt % 6 === 0) knock();
  wake();
});
link.addEventListener('welcome', ({ detail: m }) => {
  localStorage.setItem('wake', JSON.stringify(m.wake || null));
  localStorage.setItem('name', m.name);
  night.target = 0;
  ui.setStatus({ title: '正在開啟畫面', busy: true, name: m.name });
  ui.showSettings(m.settings);
  audio.setEnabled(m.settings.audio);
  video.reset();
  pictures.clear();
  pictures.watching = false;
  touchedAt = performance.now();
  reportLayout();
  if (reveal.target === 1) { fade.target = 1; ui.hush(); }
  wake();
});
link.addEventListener('display', ({ detail: m }) => { display = m; placeContent(); wake(); });
link.addEventListener('video', ({ detail }) => video.receive(detail));
link.addEventListener('audio', ({ detail }) => audio.receive(detail, link.audioCodec));
link.addEventListener('stats', ({ detail }) => { ui.showStats(detail, link.rtt); reportTiming(); });
link.addEventListener('lock', ({ detail }) => { if (detail.v) ui.say('Mac 已鎖定，直接輸入密碼即可', 4); wake(); });
link.addEventListener('clip', ({ detail }) => {
  clipFromMac = detail.text;
  clipWaiters.splice(0).forEach(done => done(detail.text));
});
link.addEventListener('lost', ({ detail }) => {
  video.reset();
  if (detail.wasLive && reveal.target === 1) { fade.target = 0.5; ui.say('連線中斷，重新連線中', 0); lostSince = performance.now(); }
  else if (reveal.target === 1 && performance.now() - lostSince > 6000) { ui.hush(); leave(); }
  wake();
});
let lostSince = 0;
link.addEventListener('replaced', () => { leave(); ui.setStatus({ title: '改由另一台裝置連線', hint: '點一下可以接回來', reconnect: true }); });
link.addEventListener('ended', ({ detail }) => {
  leave();
  night.target = 1;
  const text = { displaySleep: 'Mac 的螢幕已關閉並鎖定', systemSleep: 'Mac 已進入睡眠', stayOn: 'Mac 維持開啟' }[detail.action];
  ui.setStatus({ title: '重新連線', hint: text, reconnect: true });
});
link.addEventListener('problem', ({ detail: m }) => {
  const names = { screen: '「螢幕錄製」', accessibility: '「輔助使用」' };
  if (m.code === 'update') { ui.setStatus({ title: '正在更新', busy: true }); update(); }
  else if (m.code === 'permissions') ui.setStatus({ title: 'Mac 還沒給權限', hint: `請到 Mac 的「系統設定 → 隱私權與安全性」允許 MacGlass 的${m.missing.map(x => names[x]).join('和')}`, busy: true });
  else ui.setStatus({ title: '無法擷取 Mac 畫面', hint: '正在重試', busy: true });
  wake();
});

// At home a HomePod answers for the sleeping Mac and wakes it when this knock arrives.
// The request itself is meant to fail; only the attempt matters.
function knock() {
  const wakeInfo = JSON.parse(localStorage.getItem('wake') || 'null');
  for (const host of wakeInfo?.hosts || []) fetch(`https://${host}:${wakeInfo.port}/`, { mode: 'no-cors', cache: 'no-store', signal: AbortSignal.timeout(4000) }).catch(() => {});
}

// ---- input

let activeAt = 0;
new Input({
  surface: canvas,
  send: m => link.send(m),
  content: () => stage.content,
  active: () => link.live && reveal.target === 1,
  onActivity: () => { touchedAt = performance.now(); watch(false); audio.unlock(); if (performance.now() - activeAt > 30000) { activeAt = performance.now(); keepAwake(); } },
  onEscape: () => ui.close(),
  onCopy: copyToIPad,
});

// Safari only allows writing the clipboard during the key press, so hand it a promise that the Mac fulfils.
function copyToIPad() {
  if (!navigator.clipboard?.write) return;
  const text = new Promise((resolve, reject) => { clipWaiters.push(resolve); setTimeout(() => reject(new Error('nothing copied')), 1500); });
  navigator.clipboard.write([new ClipboardItem({ 'text/plain': text.then(t => new Blob([t], { type: 'text/plain' })) })]).catch(() => {});
}
async function pasteFromIPad() {
  try {
    const text = await navigator.clipboard.readText();
    if (!text) return ui.say('iPad 的剪貼簿沒有文字');
    if (text !== clipFromMac) link.send({ t: 'clip', text });
    for (const [c, d, f] of [['MetaLeft', 1, 8], ['KeyV', 1, 8], ['MetaLeft', 0, 0]]) link.send({ t: 'k', c, d, r: 0, f });
  } catch { ui.say('iPad 沒有允許讀取剪貼簿'); }
  wake();
}

// ---- keep the iPad's screen on while in use, but not forever when nobody is there

let lock = null, idleTimer;
async function keepAwake() {
  clearTimeout(idleTimer);
  idleTimer = setTimeout(letSleep, 10 * 60 * 1000);
  if (lock || !link.live || !navigator.wakeLock) return;
  try { lock = await navigator.wakeLock.request('screen'); lock.addEventListener('release', () => { lock = null; }); } catch { lock = null; }
}
function letSleep() { lock?.release(); lock = null; }

document.addEventListener('visibilitychange', () => {
  if (document.hidden) return;
  last = 0;
  wake();
  if (!link.wanted && endedBy) return;
  if (!link.live && link.wanted) link.connect();
  else if (link.live) { keepAwake(); link.send({ t: 'key' }); }
});

// ---- numbers for the Mac's log, so that problems on the real iPad can be traced

function reportLayout() {
  const probe = document.createElement('div'), units = {};
  document.body.append(probe);
  for (const u of ['vh', 'svh', 'lvh', 'dvh']) { probe.style.cssText = `position:fixed;height:100${u}`; units[u] = probe.offsetHeight; }
  probe.remove();
  const v = visualViewport, r = view.room;
  link.send({ t: 'probe', d: `layout canvas ${view.w}x${view.h} room ${r.x},${r.y} ${r.w}x${r.h} inner ${innerWidth}x${innerHeight} client ${document.documentElement.clientWidth}x${document.documentElement.clientHeight} visual ${v?.width}x${v?.height}@${v?.offsetTop} screen ${screen.width}x${screen.height} units ${JSON.stringify(units)} audio ${link.audioCodec} agent ${navigator.userAgent.match(/Version\/[\d.]+/)?.[0]} standalone ${matchMedia('(display-mode: standalone)').matches} dpr ${devicePixelRatio}` });
}
let reportedAt = 0;
function reportTiming() {
  const now = performance.now(), seconds = (now - reportedAt) / 1000;
  if (seconds < 5) return;
  const middle = a => a.length ? [0.5, 0.95, 1].map(p => Math.round(a[Math.min(a.length - 1, Math.floor(a.length * p))])).join('/') : '-';
  const sorted = a => a.splice(0).sort((x, y) => x - y);
  if (reportedAt) link.send({ t: 'probe', d: audio.report() });
  if (reportedAt && video.unpacking.length) link.send({ t: 'probe', d: `timing unpack ${middle(sorted(video.unpacking))} ms, gaps ${middle(sorted(video.gaps))} ms, round trip ${middle(sorted(link.trips))} ms, drawn ${Math.round(drawn / seconds)}/s, ${pictures.watching ? `watching, held ${Math.round(pictures.delay)} ms` : 'in use'}` });
  video.unpacking.length = video.gaps.length = link.trips.length = 0;
  drawn = 0;
  reportedAt = now;
}

// ---- start

if ('serviceWorker' in navigator && isSecureContext) {
  navigator.serviceWorker.register('/sw.js').catch(() => {});
  let controlled = !!navigator.serviceWorker.controller;
  navigator.serviceWorker.addEventListener('controllerchange', () => { if (controlled && !link.live) location.reload(); controlled = true; });
}
// Normally the new page has already arrived in the background; this makes sure of it.
async function update() {
  const r = await navigator.serviceWorker?.getRegistration();
  r?.update().catch(() => {});
  setTimeout(async () => { for (const k of await caches.keys()) await caches.delete(k); await r?.unregister(); location.reload(); }, 5000);
}
const savedName = localStorage.getItem('name');
if (savedName) document.getElementById('name').textContent = savedName;
layout();
begin();
new ResizeObserver(relayout).observe(canvas);
for (const [target, name] of [[window, 'resize'], [window, 'orientationchange'], [window, 'pageshow'], [visualViewport, 'resize']]) target?.addEventListener(name, relayout);
// The safe areas can settle a little after launch without any event.
for (const ms of [300, 1000, 2500]) setTimeout(relayout, ms);
window.macglass = { stage, ui, link, video, audio, reveal, wake };
