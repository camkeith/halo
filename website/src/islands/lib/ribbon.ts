// The hero's ribbon (redesign-website D4): one twisted band across the whole stage, drawn with
// hand-written WebGL 2. It works like a chart recorder. The voice is written at the key and travels
// to the right, so gold and movement appear only where speech was captured while the key was held,
// and leave by the far edge after release. At rest the band is dark stone and nothing runs.
//
// This is the one file on the site that may call requestAnimationFrame. The loop runs only while the
// band is moving. It rests while the stage is off screen or the page is hidden and takes up the same
// voice when it returns, so a stopped loop never leaves gold behind. The caller never mounts it under
// Reduce Motion. Every color is a uniform read from tokens.css.

export interface Ribbon {
  press(): void;
  release(): void;
  /** Stops everything and frees the drawing; the canvas can be mounted again. */
  dispose(): void;
}

const SEGMENTS = 720;
const ACROSS = 6;
const SAMPLES = 64; // the history the vertex shader sees, from the key to the far edge
const TRAVEL = 1150; // ms for a moment of speech to cross the stage

const TOKENS = ['--mark-shadow', '--mark-light', '--gold-ink', '--ink', '--ground', '--surface', '--rule', '--border'] as const;

const VERTEX = `#version 300 es
precision highp float;
in vec2 at;
uniform vec2 size;
uniform float head, reach, band, phase;
uniform vec2 heard[${SAMPLES}];
out vec3 normal;
out float across, gold, face;
void main() {
  float x = (at.x * 1.12 - 0.06) * size.x;
  float start = band * 0.3; // rounds the crest at the key
  float d = min((length(vec2(x - head, start)) - start) / reach * ${SAMPLES - 1}.0, ${SAMPLES - 1}.0 - 0.001);
  int i = int(d);
  vec2 h = mix(heard[i], heard[i + 1], fract(d));
  float pitch = band * 1.3;
  float u = x / pitch + phase + 0.5;
  // The twist lingers on each face and turns over quickly, as the mark's ribbon does.
  float angle = u - 0.40 * sin(2.0 * u);
  float turn = (1.0 - 0.80 * cos(2.0 * u)) / pitch;
  // Half the width plus the two displacements stays under one band, which is half the canvas, so the
  // loudest voice still fits: (0.88 + 0.34) / 2 + 0.20 + 0.17 = 0.98.
  float w = band * (0.88 + 0.34 * h.x);
  float y = band * (0.20 * sin(u * 0.5 + 0.9) + 0.17 * h.x * sin(x / band * 1.9 - phase * 5.0));
  float slope = 0.10 / 1.3 * cos(u * 0.5 + 0.9) + 0.32 * h.x * cos(x / band * 1.9 - phase * 5.0);
  float v = at.y * w * 0.5;
  vec3 cross_ = vec3(-slope * cos(angle), cos(angle), sin(angle));
  vec3 p = vec3(x, y, 0.0) + cross_ * v;
  vec3 tangent = vec3(1.0, slope - v * sin(angle) * turn, v * cos(angle) * turn);
  normal = normalize(cross(tangent, cross_));
  across = at.y;
  face = cos(angle);
  gold = h.y;
  float near = 1.0 / (1.0 - p.z / (band * 5.0));
  // Perspective widens the near edge only, so the band turns over exactly where its side changes.
  gl_Position = vec4(p.x / size.x * 2.0 - 1.0, (y + cross_.y * v * near) / (size.y * 0.5), -p.z / band * 0.5, 1.0);
}`;

const FRAGMENT = `#version 300 es
precision highp float;
in vec3 normal;
in float across, gold, face;
uniform vec3 tone[${TOKENS.length}];
out vec4 pixel;
float noise(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
void main() {
  vec3 n = normalize(normal);
  float front = step(0.0, face); // the twist decides the side, so both edges turn over together
  n *= front * 2.0 - 1.0;
  float lit = clamp(dot(n, normalize(vec3(-0.35, 0.62, 0.70))), 0.0, 1.0);
  float broad = pow(clamp(dot(n, normalize(vec3(-0.20, 0.35, 0.92))), 0.0, 1.0), 14.0);
  // Gold: the mark's two faces, matte, from the logo tokens. The under face is the light one.
  vec3 pale = mix(tone[1], tone[3], 0.42);
  vec3 over = mix(tone[0] * 0.52, mix(tone[0], tone[1], 0.62), smoothstep(0.05, 0.95, lit)) + (tone[1] - tone[0]) * broad * 0.34;
  vec3 under = mix(tone[2] * 0.72, pale, smoothstep(0.10, 0.95, lit));
  vec3 metal = mix(under, over, front);
  // Stone: the same band before anyone speaks.
  vec3 rock = mix(mix(tone[6], tone[7], 0.10 + 0.42 * lit), mix(tone[4], tone[6], 0.25 + 0.85 * lit), front);
  // Milled lines along the band; each takes the gold a little before or after its neighbor.
  float lines = across * 9.0;
  float width = fwidth(lines);
  float line = (1.0 - smoothstep(0.0, width * 1.3, abs(fract(lines + 0.5) - 0.5))) * (1.0 - smoothstep(0.20, 0.55, width));
  float lane = floor(lines + 0.5);
  float poured = smoothstep(0.0, 0.35, gold * 1.5 - noise(vec2(lane, 3.0)) * 0.9 - 0.05);
  rock += (tone[7] - tone[6]) * line * 0.55;
  metal *= 1.0 - line * 0.20;
  float edge = smoothstep(0.90, 1.0, abs(across));
  vec3 paint = mix(rock + (tone[7] - tone[6]) * edge * 0.45, metal * (1.0 + edge * 0.16), poured);
  pixel = vec4(paint + (noise(gl_FragCoord.xy) - 0.5) / 255.0, 1.0);
}`;

/** The scripted voice: syllables about 180 ms apart inside slower phrases, from 0 to 1. */
export function voice(ms: number): number {
  const t = ms / 1000;
  const syllable = 0.5 + 0.5 * Math.sin(t * 17.5 + 1.8 * Math.sin(t * 3.1));
  const phrase = 0.62 + 0.38 * Math.sin(t * 4.3 + 0.6);
  return Math.min(1, t / 0.16) * phrase * (0.30 + 0.70 * syllable);
}

function program(gl: WebGL2RenderingContext): WebGLProgram | null {
  const p = gl.createProgram();
  for (const [type, source] of [[gl.VERTEX_SHADER, VERTEX], [gl.FRAGMENT_SHADER, FRAGMENT]] as const) {
    const s = gl.createShader(type);
    if (!s) return null;
    gl.shaderSource(s, source);
    gl.compileShader(s);
    gl.attachShader(p, s);
  }
  gl.linkProgram(p);
  return gl.getProgramParameter(p, gl.LINK_STATUS) ? p : null;
}

/** Mounts the ribbon on a canvas, or returns null when WebGL 2 is not there (the mark stays).
 * `head` gives the key's center in px from the canvas's left edge. */
export function mountRibbon(canvas: HTMLCanvasElement, head: () => number): Ribbon | null {
  const gl = canvas.getContext('webgl2', { antialias: true, alpha: true, powerPreference: 'low-power' });
  const p = gl && program(gl);
  if (!gl || !p) return null;
  gl.useProgram(p);

  const grid: number[] = [];
  for (let i = 0; i < SEGMENTS; i++)
    for (let j = 0; j < ACROSS; j++)
      for (const [a, b] of [[0, 0], [1, 0], [0, 1], [0, 1], [1, 0], [1, 1]])
        grid.push((i + a) / SEGMENTS, ((j + b) / ACROSS) * 2 - 1);
  const buffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(grid), gl.STATIC_DRAW);
  const at = gl.getAttribLocation(p, 'at');
  gl.enableVertexAttribArray(at);
  gl.vertexAttribPointer(at, 2, gl.FLOAT, false, 0, 0);
  gl.enable(gl.DEPTH_TEST);
  gl.depthFunc(gl.LEQUAL);

  const uniform = (name: string) => gl.getUniformLocation(p, name);
  const css = getComputedStyle(canvas);
  const tones = TOKENS.flatMap((name) => {
    const n = parseInt(css.getPropertyValue(name).trim().slice(1), 16);
    return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
  });
  gl.uniform3fv(uniform('tone'), tones);
  const u = { size: uniform('size'), head: uniform('head'), reach: uniform('reach'), band: uniform('band'), phase: uniform('phase'), heard: uniform('heard') };

  // Each hold as [pressed, released]; released is Infinity while the key is down.
  const holds: Array<[number, number]> = [];
  const heard = new Float32Array(SAMPLES * 2);
  let phase = 0;
  let last = 0;
  let frame = 0;
  let onScreen = true;

  const sample = (time: number): [number, number] => {
    for (const [from, to] of holds) {
      if (time < from || time > to + 160) continue;
      const tail = time > to ? 1 - (time - to) / 160 : 1;
      return [voice(time - from) * tail, time > to ? tail : Math.min(1, (time - from) / 60)];
    }
    return [0, 0];
  };
  const moving = (now: number) => holds.some(([, to]) => now < to + TRAVEL + 200);

  const draw = (now: number) => {
    for (let i = 0; i < SAMPLES; i++) heard.set(sample(now - (i / (SAMPLES - 1)) * TRAVEL), i * 2);
    const { clientWidth: w, clientHeight: h } = canvas;
    const start = head();
    gl.uniform2f(u.size, w, h);
    gl.uniform1f(u.head, start);
    gl.uniform1f(u.reach, Math.max(w - start, start) * 1.06);
    gl.uniform1f(u.band, h * 0.5);
    gl.uniform1f(u.phase, phase);
    gl.uniform2fv(u.heard, heard);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.drawArrays(gl.TRIANGLES, 0, SEGMENTS * ACROSS * 6);
  };
  const tick = (now: number) => {
    const dt = Math.min(now - last, 50);
    last = now;
    // The band drifts with what it carries and settles with it; it never coasts on its own.
    let carried = 0;
    for (let i = 1; i < heard.length; i += 2) carried += heard[i];
    phase -= (dt / 1000) * 0.85 * (carried / SAMPLES);
    draw(now);
    if (!moving(now)) holds.length = 0; // that frame was stone, so the band is at rest
    frame = holds.length && seen() ? requestAnimationFrame(tick) : 0;
  };
  const seen = () => onScreen && !document.hidden;
  const run = () => {
    if (frame || !holds.length || !seen()) return;
    last = performance.now();
    frame = requestAnimationFrame(tick);
  };

  const resize = new ResizeObserver(() => {
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    canvas.width = Math.round(canvas.clientWidth * dpr);
    canvas.height = Math.round(canvas.clientHeight * dpr);
    gl.viewport(0, 0, canvas.width, canvas.height);
    draw(performance.now());
  });
  resize.observe(canvas);
  const view = new IntersectionObserver((entries) => {
    onScreen = entries[entries.length - 1].isIntersecting;
    run();
  });
  view.observe(canvas);
  document.addEventListener('visibilitychange', run);

  return {
    press() {
      const now = performance.now();
      const open = holds[holds.length - 1];
      if (open) open[1] = Math.min(open[1], now);
      holds.push([now, Infinity]);
      run();
    },
    release() {
      const open = holds[holds.length - 1];
      if (open) open[1] = Math.min(open[1], performance.now());
    },
    dispose() {
      cancelAnimationFrame(frame);
      resize.disconnect();
      view.disconnect();
      document.removeEventListener('visibilitychange', run);
      // The context stays with its canvas: a canvas never gets a second one, so losing it here would
      // leave nothing to mount when Reduce Motion is turned off again.
      gl.deleteBuffer(buffer);
      gl.deleteProgram(p);
    },
  };
}
