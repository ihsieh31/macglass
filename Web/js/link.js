// Connection to the Mac: one socket each for control, video and sound, with automatic reconnection.
export class Link extends EventTarget {
  constructor({ codecs, audioCodec, version }) {
    super();
    this.codecs = codecs;
    this.audioCodec = audioCodec;
    this.version = version;
    this.live = false;
    this.wanted = false;
    this.attempt = 0;
    this.trips = [];
  }

  emit(name, detail) { this.dispatchEvent(new CustomEvent(name, { detail })); }

  open(viewport) {
    this.viewport = viewport;
    this.wanted = true;
    this.attempt = 0;
    this.connect();
  }

  connect() {
    clearTimeout(this.retry);
    this.drop();
    if (!this.wanted) return;
    this.attempt++;
    this.emit('connecting', { attempt: this.attempt });
    const control = this.control = new WebSocket(this.url('/ws/control'));
    // A sleeping Mac answers nothing at all, so give up early and knock again.
    const giveUp = setTimeout(() => control.close(), 3500);
    control.onopen = () => {
      clearTimeout(giveUp);
      this.send({ t: 'hello', w: this.viewport.w, h: this.viewport.h, s: this.viewport.s, v: this.version });
      this.lastHeard = performance.now();
      this.heartbeat = setInterval(() => {
        this.send({ t: 'ping', at: performance.now() });
        if (performance.now() - this.lastHeard > 6000) control.close();
      }, 1000);
    };
    control.onmessage = e => { if (this.control === control) { this.lastHeard = performance.now(); this.receive(JSON.parse(e.data)); } };
    control.onclose = () => {
      clearTimeout(giveUp);
      if (this.control !== control) return;
      const wasLive = this.live;
      this.drop();
      this.emit('lost', { wasLive, attempt: this.attempt });
      // A page in the background waits; it reconnects when it is opened again.
      if (this.wanted && !document.hidden) this.retry = setTimeout(() => this.connect(), wasLive ? 150 : Math.min(2000, 300 * this.attempt));
    };
  }

  receive(m) {
    switch (m.t) {
      case 'welcome':
        this.live = true;
        this.attempt = 0;
        this.openMedia(m.s);
        this.emit('welcome', m);
        break;
      case 'pong': this.rtt = performance.now() - m.at; this.trips.push(this.rtt); break;
      case 'replaced': this.wanted = false; this.drop(); this.emit('replaced'); break;
      case 'ended': this.wanted = false; this.drop(); this.emit('ended', m); break;
      case 'problem': this.emit('problem', m); break;
      default: this.emit(m.t, m);
    }
  }

  openMedia(token) {
    const video = this.video = new WebSocket(this.url(`/ws/video?s=${token}&codec=${this.codecs[0] || 'h264'}`));
    video.binaryType = 'arraybuffer';
    video.onmessage = e => this.emit('video', e.data);
    video.onclose = () => { if (this.video === video && this.live) this.control?.close(); };
    this.token = token;
    this.openAudio();
  }

  openAudio(codec = this.audioCodec) {
    this.audioCodec = codec;
    this.audio?.close();
    const audio = this.audio = new WebSocket(this.url(`/ws/audio?s=${this.token}&codec=${codec}`));
    audio.binaryType = 'arraybuffer';
    audio.onmessage = e => { if (this.audio === audio) this.emit('audio', e.data); };
  }

  ack(sequence) {
    if (this.video?.readyState !== 1) return;
    const b = new DataView(new ArrayBuffer(4));
    b.setUint32(0, sequence, true);
    this.video.send(b.buffer);
  }

  send(message) { if (this.control?.readyState === 1) this.control.send(JSON.stringify(message)); }

  resize(viewport) { this.viewport = viewport; if (this.live) this.send({ t: 'size', ...viewport }); }

  end() { this.wanted = false; this.send({ t: 'bye' }); setTimeout(() => { if (!this.wanted) this.drop(); }, 1500); }

  drop() {
    clearInterval(this.heartbeat);
    this.live = false;
    const sockets = [this.control, this.video, this.audio];
    this.control = this.video = this.audio = null;
    for (const s of sockets) if (s && s.readyState < 2) s.close();
  }

  url(path) { return (location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + path; }
}
