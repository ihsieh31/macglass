// Keeps the page itself on the iPad, so it opens instantly even while the Mac is asleep.
// The build script replaces the version, which is what makes the iPad fetch an update.
const VERSION = 'dev';
const FILES = ['/', '/css/app.css', '/manifest.webmanifest', '/icons/icon-180.png', '/icons/icon-512.png',
  ...['main', 'stage', 'shaders', 'spring', 'ui', 'icons', 'link', 'video', 'audio', 'audio-worklet', 'input'].map(n => `/js/${n}.js`)];

self.addEventListener('install', e => e.waitUntil(caches.open(VERSION).then(c => c.addAll(FILES.map(f => new Request(f, { cache: 'reload' })))).then(() => self.skipWaiting())));
self.addEventListener('activate', e => e.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k !== VERSION).map(k => caches.delete(k)))).then(() => self.clients.claim())));
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin || url.pathname === '/status') return;
  e.respondWith(caches.match(e.request.mode === 'navigate' ? '/' : url.pathname).then(hit => hit || fetch(e.request)));
});
