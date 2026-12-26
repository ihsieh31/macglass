// Springs with a perceptual "response" (seconds) and "damping" (1 = no bounce), like SwiftUI's.
export class Spring {
  constructor(value, { response = 0.42, damping = 0.82 } = {}) {
    this.value = this.target = value;
    this.velocity = 0;
    this.tune(response, damping);
  }
  tune(response, damping) {
    this.stiffness = (2 * Math.PI / response) ** 2;
    this.friction = 4 * Math.PI * damping / response;
  }
  snap(value) { this.value = this.target = value; this.velocity = 0; }
  get resting() { return Math.abs(this.target - this.value) < 0.01 && Math.abs(this.velocity) < 0.05; }
  step(dt) {
    if (this.resting) { this.value = this.target; this.velocity = 0; return false; }
    // Small fixed steps stay stable even after a dropped frame.
    for (let left = Math.min(dt, 0.064); left > 0; left -= 0.004) {
      const h = Math.min(left, 0.004);
      this.velocity += (this.stiffness * (this.target - this.value) - this.friction * this.velocity) * h;
      this.value += this.velocity * h;
    }
    return true;
  }
}

export class SpringRect {
  constructor(rect, options) {
    this.parts = {};
    for (const k of ['x', 'y', 'w', 'h', 'r']) this.parts[k] = new Spring(rect[k], options);
  }
  to(rect) { for (const k in this.parts) if (rect[k] !== undefined) this.parts[k].target = rect[k]; }
  snap(rect) { for (const k in this.parts) if (rect[k] !== undefined) this.parts[k].snap(rect[k]); }
  tune(response, damping) { for (const k in this.parts) this.parts[k].tune(response, damping); }
  step(dt) { let moving = false; for (const k in this.parts) moving = this.parts[k].step(dt) || moving; return moving; }
  get value() { const o = {}; for (const k in this.parts) o[k] = this.parts[k].value; return o; }
}
