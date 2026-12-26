// Decides which picture the iPad shows at each refresh of its screen.
//
// While the mouse or keyboard is in use, the newest picture wins and nothing waits. Two often arrive within one refresh
// and none in the next, so up to two are kept and shown one after the other.
//
// While somebody only watches, pictures are held back as long as the connection's pauses last (an iPad's radio leaves
// the channel for about 0.1 s twice a second) and are shown at the rhythm in which the Mac drew them.
export class FrameQueue {
  constructor() { this.waiting = []; this.behind = 0; this.watching = false; this.delay = 0; this.trips = []; this.base = 0; this.clock = null; }

  get length() { return this.waiting.length; }

  /** `stamp` is the Mac's clock when the picture was taken, in ms, 16 bits. */
  push(frame, stamp, now) {
    // The two clocks have nothing in common; only differences between pictures count.
    if (this.clock === null) this.clock = stamp;
    else this.clock += ((stamp - this.clock) % 65536 + 65536 + 32768) % 65536 - 32768;
    const at = this.clock, trip = now - at;
    this.trips.push({ now, trip });
    while (now - this.trips[0].now > 10000) this.trips.shift();
    this.base = this.trips.reduce((least, t) => Math.min(least, t.trip), Infinity);
    this.waiting.push({ frame, at });
    if (this.watching) {
      const late = t => Math.min(160, t.trip - this.base);
      const needed = this.trips.reduce((most, t) => now - t.now < 4000 && t.now >= this.since ? Math.max(most, late(t)) : most, 0);
      // Growing happens during a pause anyway and is not seen; shrinking is spread so thin that it is not seen either.
      this.delay = needed > this.delay ? needed : Math.max(needed, this.delay - 0.2);
    }
    this.trim(this.watching ? 16 : 2);
  }

  /** Once per refresh of the screen. */
  next(now) {
    if (!this.waiting.length) return null;
    if (this.watching) {
      let due = 0;
      while (due < this.waiting.length && this.waiting[due].at + this.base + this.delay <= now) due++;
      if (!due) return null;
      this.drop(due - 2);
      return this.waiting.shift().frame;
    }
    // One picture has been waiting for a whole second: catch up instead of staying late for good.
    if (this.waiting.length > 1 && ++this.behind >= 60) this.drop(1);
    const { frame } = this.waiting.shift();
    if (!this.waiting.length) this.behind = 0;
    return frame;
  }

  watch(on, now) {
    if (on === this.watching) return false;
    this.watching = on;
    this.delay = this.behind = 0;
    this.since = now;
    if (!on) this.trim(2);
    return true;
  }

  trim(most) { this.drop(this.waiting.length - most); }
  drop(count) { if (count > 0) for (const { frame } of this.waiting.splice(0, count)) frame.close(); }
  clear() { this.trim(0); this.behind = this.delay = 0; this.trips = []; this.clock = null; }
}

// Turns the Mac's encoded frames into pictures as fast as the hardware allows.
export class VideoReceiver {
  constructor({ onFrame, onAck, onNeedKey }) {
    Object.assign(this, { onFrame, onAck, onNeedKey });
    this.waitingForKey = true;
    this.decoded = 0;
    this.started = new Map();
    this.stamps = new Map();
    this.unpacking = [];
    this.gaps = [];
  }

  static async supportedCodecs() {
    if (!('VideoDecoder' in window)) return [];
    const wanted = { hevc: 'hvc1.1.6.L153.B0', h264: 'avc1.640033' }, out = [];
    for (const [name, codec] of Object.entries(wanted)) {
      try { if ((await VideoDecoder.isConfigSupported({ codec, codedWidth: 2360, codedHeight: 1640 })).supported) out.push(name); } catch { /* not available */ }
    }
    return out;
  }

  receive(buffer) {
    const v = new DataView(buffer), type = v.getUint8(0);
    if (type === 1) {
      const n = v.getUint8(6);
      const codec = new TextDecoder().decode(new Uint8Array(buffer, 7, n));
      const next = { codec, codedWidth: v.getUint16(2, true), codedHeight: v.getUint16(4, true), description: buffer.slice(7 + n), optimizeForLatency: true, hardwareAcceleration: 'prefer-hardware' };
      this.configure(next);
      return;
    }
    const sequence = v.getUint32(4, true), key = (v.getUint8(1) & 1) === 1;
    if (!this.decoder || this.decoder.state !== 'configured' || (this.waitingForKey && !key)) { this.onAck(sequence); return; }
    this.waitingForKey = false;
    const now = performance.now();
    if (this.lastArrival) this.gaps.push(now - this.lastArrival);
    this.lastArrival = now;
    this.started.set(sequence, now);
    this.stamps.set(sequence, v.getUint16(2, true));
    try {
      this.decoder.decode(new EncodedVideoChunk({ type: key ? 'key' : 'delta', timestamp: sequence, data: new Uint8Array(buffer, 8) }));
    } catch (e) { this.fail(e); }
  }

  configure(config) {
    if (!this.decoder || this.decoder.state === 'closed') {
      this.decoder = new VideoDecoder({
        output: frame => {
          this.decoded++;
          this.onAck(frame.timestamp);
          this.unpacking.push(performance.now() - this.started.get(frame.timestamp));
          const stamp = this.stamps.get(frame.timestamp);
          this.started.delete(frame.timestamp);
          this.stamps.delete(frame.timestamp);
          this.onFrame(frame, stamp);
        },
        error: e => this.fail(e),
      });
    }
    this.decoder.configure(config);
    this.waitingForKey = true;
  }

  fail(error) {
    console.warn('decoder', error);
    this.decoder = null;
    this.waitingForKey = true;
    this.onNeedKey();
  }

  reset() {
    if (this.decoder && this.decoder.state !== 'closed') this.decoder.close();
    this.decoder = null;
    this.waitingForKey = true;
    this.started.clear();
    this.stamps.clear();
    this.lastArrival = 0;
  }
}
