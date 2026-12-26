// Plays the Mac's sound with as little delay as the network allows. The iPad's radio pauses for up to 150 ms at a time,
// so the store grows when it ever runs dry and shrinks again, by playing 1 % faster, when it stays needlessly full.
const RATE = 48000, FIRST = RATE * 0.07, STEP = RATE * 0.05, MOST = RATE * 0.26, SPARE = RATE * 0.025, WINDOW = RATE * 2;
class Player extends AudioWorkletProcessor {
  constructor() {
    super();
    this.size = RATE * 2;
    this.data = [new Float32Array(this.size), new Float32Array(this.size)];
    this.read = this.write = 0;
    this.playing = false;
    this.gain = 0;
    this.target = FIRST;
    this.speed = 1;
    this.lowest = Infinity;
    this.watched = this.dry = 0;
    this.quiet = true;
    this.port.onmessage = ({ data }) => {
      if (data === 'clear') { this.read = this.write; this.playing = false; return; }
      if (data === 'report') { this.port.postMessage({ dry: this.dry, stored: Math.round((this.write - this.read) / 48), target: Math.round(this.target / 48) }); this.dry = 0; return; }
      const n = data[0].length;
      let peak = 0;
      for (let c = 0; c < 2; c++) for (let i = 0; i < n; i++) { const v = data[c][i]; this.data[c][(this.write + i) % this.size] = v; if (v > peak) peak = v; else if (-v > peak) peak = -v; }
      this.write += n;
      this.quiet = peak < 0.0005;
      // Far too much stored, for example after the iPad had been asleep: go straight to the newest sound.
      if (this.write - this.read > this.target + RATE * 0.35) this.read = this.write - this.target;
      if (this.write - this.read >= this.target) this.playing = true;
    };
  }
  process(_, [out]) {
    const n = out[0].length;
    for (let i = 0; i < n; i++) {
      const at = Math.floor(this.read), ready = this.playing && at + 1 < this.write;
      if (this.playing && !ready) {
        this.playing = false;
        this.speed = 1;
        // The Mac stops sending when it is silent; only a gap within a sound means the store was too small.
        if (!this.quiet) { this.dry++; this.target = Math.min(MOST, this.target + STEP); }
      }
      // Fading over about 2 ms avoids clicks at the edges of silence.
      this.gain += ((ready ? 1 : 0) - this.gain) * 0.02;
      const f = this.read - at;
      for (let c = 0; c < out.length; c++) {
        const d = this.data[c], a = d[at % this.size];
        out[c][i] = ready ? (f ? a + (d[(at + 1) % this.size] - a) * f : a) * this.gain : 0;
      }
      if (ready) this.read += this.speed;
    }
    if (this.playing) {
      this.lowest = Math.min(this.lowest, this.write - this.read);
      this.watched += n;
      if (this.watched >= WINDOW) {
        this.speed = this.lowest > SPARE * 2 ? 1.01 : 1;
        if (this.speed === 1) this.read = Math.floor(this.read);
        if (this.lowest > SPARE) this.target = Math.max(FIRST, this.target - RATE * 0.004);
        this.watched = 0;
        this.lowest = Infinity;
      }
    } else { this.watched = 0; this.lowest = Infinity; }
    return true;
  }
}
registerProcessor('player', Player);
