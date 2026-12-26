const HEAD = `#version 300 es
precision highp float;
in vec2 v; out vec4 o;
`;

export const VERTEX = `#version 300 es
out vec2 v;
void main() { vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2); v = p; gl_Position = vec4(p * 2. - 1., 0., 1.); }`;

const SDF = `
// Rounded box; power 2 is a circular corner, about 2.6 is Apple's continuous corner.
float box(vec2 p, vec2 b, float r, float k) {
  vec2 q = abs(p) - b + r;
  vec2 m = max(q, 0.);
  float corner = k < 2.05 ? length(m) : pow(pow(m.x, k) + pow(m.y, k), 1. / k);
  return min(max(q.x, q.y), 0.) + corner - r;
}
vec2 slope(vec2 p, vec2 b, float r, float k) {
  vec2 e = vec2(.5, 0.);
  vec2 g = vec2(box(p + e.xy, b, r, k) - box(p - e.xy, b, r, k), box(p + e.yx, b, r, k) - box(p - e.yx, b, r, k));
  return g / max(length(g), 1e-4);
}`;

// Everything behind the glass: the wallpaper while connecting, then the Mac's picture.
export const SCENE = HEAD + SDF + `
uniform sampler2D uVideo;
uniform vec2 uSize;
uniform vec4 uContent, uFrom;
uniform float uFromRadius, uReveal, uTime, uNight, uFade, uDensity;

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
  vec2 i = floor(p), f = fract(p); f = f * f * f * (f * (f * 6. - 15.) + 10.);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}

// Folded ribbons of light, lit from the top left.
float ribbons(vec2 p, float t) {
  float a = noise(p * 1.1 + vec2(t * .05, -t * .03)) * 2.4 + p.x * .9 - p.y * .7;
  return sin(a * 2.6 + noise(p * .7 - t * .04) * 3.);
}
vec3 wallpaper(vec2 pos) {
  vec2 p = (pos - uSize * .5) / uSize.y * 1.7;
  float e = .012;
  float f = ribbons(p, uTime);
  vec2 g = vec2(ribbons(p + vec2(e, 0), uTime) - f, ribbons(p + vec2(0, e), uTime) - f) / e;
  float light = clamp(dot(normalize(vec3(-g * .42, 1.)), normalize(vec3(-.55, -.65, .75))), 0., 1.);
  float depth = f * .5 + .5;
  vec3 deep = mix(vec3(.010, .035, .13), vec3(.02, .16, .42), depth);
  vec3 lit = mix(vec3(.10, .42, .92), vec3(.46, .80, 1.), depth);
  vec3 warm = vec3(1., .62, .50);
  vec3 c = mix(deep, lit, pow(light, 2.4));
  c = mix(c, warm, smoothstep(.55, 1.15, light * .8 + p.x * .22 + p.y * .34) * .55);
  c *= 1. - .35 * smoothstep(.5, 1.5, length(p));
  vec3 night = vec3(dot(c, vec3(.3, .5, .2))) * vec3(.16, .22, .42) + vec3(.004, .007, .02);
  c = mix(c, night, uNight);
  return c + (hash(pos) - .5) / 255.;
}
// "slack" continues the picture's edge a little, so no black shows at the rim of the growing glass.
vec3 mac(vec2 pos, float slack) {
  vec2 uv = (pos - uContent.xy) / uContent.zw, s = slack / uContent.zw;
  vec2 inside = step(-s, uv) * step(uv, 1. + s);
  return texture(uVideo, uv).rgb * inside.x * inside.y;
}
float cubic(float x) {
  x = abs(x);
  return x < 1. ? (1.5 * x - 2.5) * x * x + 1. : x < 2. ? ((-.5 * x + 2.5) * x - 4.) * x + 2. : 0.;
}
// The Mac may send more pixels than the screen has. Weighing all of them keeps small text crisp and even.
vec3 fine(vec2 pos) {
  vec2 uv = (pos - uContent.xy) / uContent.zw, size = vec2(textureSize(uVideo, 0));
  vec2 k = size / (uContent.zw * uDensity);
  if (max(k.x, k.y) < 1.01) return mac(pos, 0.);
  if (any(lessThan(uv, vec2(0.))) || any(greaterThan(uv, vec2(1.)))) return vec3(0.);
  k = clamp(k, 1., 1.7);
  vec2 c = uv * size - .5;
  ivec2 first = ivec2(ceil(c - 2. * k)), edge = ivec2(size) - 1;
  vec3 sum = vec3(0.);
  float total = 0.;
  for (int j = 0; j < 7; j++) {
    float wy = cubic((float(first.y + j) - c.y) / k.y);
    if (wy == 0.) continue;
    for (int i = 0; i < 7; i++) {
      float w = wy * cubic((float(first.x + i) - c.x) / k.x);
      if (w == 0.) continue;
      sum += texelFetch(uVideo, clamp(first + ivec2(i, j), ivec2(0), edge), 0).rgb * w;
      total += w;
    }
  }
  return clamp(sum / total, 0., 1.);
}
void main() {
  vec2 pos = vec2(v.x, 1. - v.y) * uSize;
  if (uReveal >= 1.) { o = vec4(fine(pos) * uFade, 1.); return; }
  vec3 c = wallpaper(pos);
  if (uReveal > 0.) {
    // The glass tile grows into the whole screen, bending the Mac's picture at its moving rim.
    float g = uReveal;
    vec4 full = vec4(-60., -60., uSize + 120.);
    vec4 r = mix(uFrom, full, g);
    float radius = mix(uFromRadius, 40., g);
    vec2 center = r.xy + r.zw * .5, p = pos - center;
    float d = box(p, r.zw * .5, radius, 2.6);
    vec2 n = slope(p, r.zw * .5, radius, 2.6);
    float rim = pow(clamp(1. + d / 46., 0., 1.), 3.);
    // The picture shrinks along with the glass, the way an app opens from its icon.
    vec2 whole = mix(uSize, full.zw, g * g * g * g);
    float zoom = max(r.z / whole.x, r.w / whole.y), slack = 70. * (1. - smoothstep(.9, 1., g));
    vec2 at = p / zoom + uSize * .5 - n * rim * 54.;
    vec2 spread = n * rim * 4. * g;
    vec3 m = vec3(mac(at - spread, slack).r, mac(at, slack).g, mac(at + spread, slack).b);
    m += rim * rim * .35 * (.35 + .65 * abs(dot(n, vec2(-.6, -.8))));
    c = mix(c, m, smoothstep(.8, -.8, d) * smoothstep(0., .13, g));
  }
  o = vec4(c, 1.);
}`;

export const COPY = HEAD + `uniform sampler2D uImage; void main() { o = vec4(texture(uImage, v).rgb, 1.); }`;

export const DOWN = HEAD + `
uniform sampler2D uImage; uniform vec2 uTexel;
void main() {
  vec3 c = texture(uImage, v).rgb * 4.;
  c += texture(uImage, v + uTexel).rgb + texture(uImage, v - uTexel).rgb;
  c += texture(uImage, v + vec2(uTexel.x, -uTexel.y)).rgb + texture(uImage, v + vec2(-uTexel.x, uTexel.y)).rgb;
  o = vec4(c / 8., 1.);
}`;

export const UP = HEAD + `
uniform sampler2D uImage; uniform vec2 uTexel;
void main() {
  vec2 t = uTexel;
  vec3 c = texture(uImage, v + vec2(-2. * t.x, 0)).rgb + texture(uImage, v + vec2(2. * t.x, 0)).rgb;
  c += texture(uImage, v + vec2(0, -2. * t.y)).rgb + texture(uImage, v + vec2(0, 2. * t.y)).rgb;
  c += (texture(uImage, v + t).rgb + texture(uImage, v - t).rgb + texture(uImage, v + vec2(t.x, -t.y)).rgb + texture(uImage, v + vec2(-t.x, t.y)).rgb) * 2.;
  o = vec4(c / 12., 1.);
}`;

// Average brightness under a piece of glass, used to pick light or dark lettering.
export const PROBE = HEAD + `
uniform sampler2D uImage; uniform vec4 uArea;
void main() {
  float s = 0.;
  for (int y = 0; y < 12; y++) for (int x = 0; x < 12; x++) {
    vec3 c = texture(uImage, uArea.xy + uArea.zw * (vec2(x, y) + .5) / 12.).rgb;
    s += dot(c, vec3(.299, .587, .114));
  }
  o = vec4(vec3(s / 144.), 1.);
}`;

// One piece of Liquid Glass. The rim is a curved lens (Snell's law on a squircle profile).
export const GLASS = HEAD + SDF + `
uniform sampler2D uScene, uBlur;
uniform vec2 uSize;
uniform vec4 uRect;
uniform vec3 uTouch;
uniform float uRadius, uPower, uAlpha, uDark, uFrost, uBezel, uDepth, uSolid, uPixel, uShade;

vec3 behind(vec2 pos, float frost) {
  vec2 uv = clamp(vec2(pos.x, uSize.y - pos.y) / uSize, 0., 1.);
  return mix(texture(uScene, uv).rgb, texture(uBlur, uv).rgb, frost);
}
void main() {
  vec2 pos = vec2(v.x, 1. - v.y) * uSize;
  vec2 b = uRect.zw * .5, p = pos - uRect.xy - b;
  float r = min(uRadius, min(b.x, b.y));
  float d = box(p, b, r, uPower);
  float lift = max(box(p - vec2(0., 9. * uShade), b, r, uPower), 0.);
  float reach = 6. + 26. * uShade;
  float shadow = uShade * .24 * exp(-lift * lift / (reach * reach)) + (.05 + .04 * uShade) * exp(-max(d, 0.) / 2.5);
  float mask = smoothstep(uPixel, -uPixel, d);
  if (mask <= 0.) { o = vec4(0., 0., 0., shadow * uAlpha); return; }

  vec2 n = slope(p, b, r, uPower);
  float bezel = min(uBezel, min(b.x, b.y));
  float t = clamp(-d / bezel, 0., 1.), u = 1. - t;
  float body = 1. - u * u * u * u;
  float angle = atan(min(u * u * u / pow(max(body, 1e-3), .75), 5.));
  float bend = tan(angle - asin(sin(angle) / 1.5)) * uDepth * (.35 + .65 * pow(body, .25));
  vec2 shift = -n * bend;

  float frost = uFrost * (1. - .55 * u * u);
  vec3 c = vec3(behind(pos + shift * 1.10, frost).r, behind(pos + shift, frost).g, behind(pos + shift * .90, frost).b);
  float l = dot(c, vec3(.299, .587, .114));
  c = max(mix(vec3(l), c, 1.45), 0.);
  vec3 light = mix(c, vec3(1.), .16 + .44 * uSolid) + .03;
  vec3 dark = mix(c * .86, vec3(.055, .06, .075), .18 + .44 * uSolid);
  c = mix(light, dark, uDark);

  float facing = dot(n, normalize(vec2(-.55, -.84)));
  float line = smoothstep(1.7, .2, abs(d + .9));
  float glint = pow(abs(facing), 2.2) * (facing > 0. ? 1. : .62);
  c += line * (.16 + .74 * glint) * mix(1., .72, uDark);
  c += u * u * u * .20 * max(facing, 0.);
  c -= u * u * .07 * max(-facing, 0.);
  vec2 q = pos - uTouch.xy;
  c += uTouch.z * (.20 * exp(-dot(q, q) / 3600.) + line * .5 * exp(-dot(q, q) / 9000.));

  float a = mask + (1. - mask) * shadow;
  o = vec4(clamp(c, 0., 1.) * mask, a) * uAlpha;
}`;
