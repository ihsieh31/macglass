const OPUS = { codec: 'opus', sampleRate: 48000, numberOfChannels: 2 };

// Plays the Mac's sound. iPadOS only allows sound after the first click, tap or key press.
export class AudioPlayer {
  constructor({ onBlocked, onUnsupported }) {
    Object.assign(this, { onBlocked, onUnsupported });
    this.enabled = true;
    this.received = 0;
    this.lastReport = null;
    // Otherwise the iPad's silent mode would mute the Mac as well.
    try { if (navigator.audioSession) navigator.audioSession.type = 'playback'; } catch { /* keep the default */ }
  }

  /** Opus where the browser can unpack it, plain samples everywhere else. */
  static async codec() {
    try { if ((await AudioDecoder.isConfigSupported(OPUS)).supported) return 'opus'; } catch { /* not available */ }
    return 'pcm';
  }

  /** Call from an input event. Only clicks, taps and keys count as permission; moving the pointer does not. */
  unlock() {
    if (this.context?.state === 'running') return;
    if (navigator.userActivation && !navigator.userActivation.isActive) return;
    if (this.context) { this.context.resume().catch(() => {}); return; }
    const context = this.context = new AudioContext({ sampleRate: 48000, latencyHint: 'interactive' });
    context.resume().catch(() => {});
    context.audioWorklet.addModule('/js/audio-worklet.js').then(() => {
      this.node = new AudioWorkletNode(context, 'player', { numberOfInputs: 0, outputChannelCount: [2] });
      this.node.port.onmessage = ({ data }) => { this.lastReport = data; };
      this.node.connect(context.destination);
    }).catch(e => { console.warn('audio', e); this.context = null; context.close(); });
  }

  prepare() {
    this.decoder = new AudioDecoder({
      output: data => {
        const channels = [];
        for (let c = 0; c < 2; c++) {
          const out = new Float32Array(data.numberOfFrames);
          data.copyTo(out, { planeIndex: Math.min(c, data.numberOfChannels - 1), format: 'f32-planar' });
          channels.push(out);
        }
        data.close();
        this.play(channels);
      },
      error: e => { console.warn('audio', e); this.decoder = null; this.onUnsupported(); },
    });
    this.decoder.configure(OPUS);
    this.clock = 0;
  }

  play(channels) { this.node?.port.postMessage(channels, channels.map(c => c.buffer)); }

  receive(buffer, codec) {
    this.received++;
    if (!this.enabled) return;
    if (!this.node || this.context.state !== 'running') { this.onBlocked(); return; }
    if (codec === 'pcm') {
      const v = new Int16Array(buffer), left = new Float32Array(v.length / 2), right = new Float32Array(v.length / 2);
      for (let i = 0; i < left.length; i++) { left[i] = v[i * 2] / 32768; right[i] = v[i * 2 + 1] / 32768; }
      return this.play([left, right]);
    }
    if (!this.decoder || this.decoder.state === 'closed') this.prepare();
    this.decoder.decode(new EncodedAudioChunk({ type: 'key', timestamp: this.clock, data: buffer }));
    this.clock += 20000;
  }

  setEnabled(on) { this.enabled = on; this.node?.port.postMessage('clear'); }

  /** One line for the Mac's log. */
  report() {
    const r = this.lastReport, line = `sound ${this.context?.state || 'not started'}, ${this.received} packets` + (r ? `, ran dry ${r.dry}x, stored ${r.stored} of ${r.target} ms` : '');
    this.received = 0;
    this.lastReport = null;
    this.node?.port.postMessage('report');
    return line;
  }
}
