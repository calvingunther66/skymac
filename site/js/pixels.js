// Everything on this page that is made of cells: the dithered sky, the cursor, the shimmer.
'use strict';
const Pixels = (() => {
  // An 8 x 8 ordered dither. Each cell gets its own threshold between 0 and 1.
  const bayer = (n) => {
    if (n === 1) return [[0]];
    const half = bayer(n / 2), out = [];
    for (let y = 0; y < n; y++) {
      out.push([]);
      for (let x = 0; x < n; x++) {
        const quarter = [[0, 2], [3, 1]][Math.floor(y / (n / 2))][Math.floor(x / (n / 2))];
        out[y].push(4 * half[y % (n / 2)][x % (n / 2)] + quarter);
      }
    }
    return out;
  };
  const dither = bayer(8).map((row) => row.map((v) => (v + 0.5) / 64));
  const at = (x, y) => dither[y & 7][x & 7];
  const rgb = (hex) => [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16));

  const calm = matchMedia('(prefers-reduced-motion: reduce)');
  const dark = matchMedia('(prefers-color-scheme: dark)');

  // DeskDive's arrow on a 12 x 12 grid: first and last cell of each row.
  const arrow = [[0, 1], [0, 4], [1, 7], [1, 11], [1, 9], [2, 7], [2, 5], [2, 5], [3, 4], [3, 4], [3, 3], [3, 3]];
  const body = arrow.flatMap(([a, b], y) => Array.from({ length: b - a + 1 }, (_, i) => [a + i, y]));
  // The notch of the arrow holds a 5 x 5 badge.
  const badges = {
    waiting: ['.###.', '...##', '..##.', '.....', '..##.'],
    stopped: ['.....', '.####', '.####', '.####', '.####'],
    watching: ['.....', '..###', '..###', '..###', '.....'],
    remembering: ['.....', '..#.#', '.#.#.', '..#.#', '.....'],
  };
  const tone = {
    light: '#ff8c45', act: '#ff6b2c', deep: '#f0501a', white: '#ffffff',
    violet: '#6a4bf0', lilac: '#b3a4ff', blue: '#3f6bf5', grey: '#7d779c', pale: '#a7a2c2',
  };

  /** The cells of the cursor: [x, y, colour] on a 15 x 15 grid with its rim. */
  function cursorCells(state, tick = 0) {
    const cells = new Map(), key = (x, y) => y * 32 + x;
    const hollow = state === 'idle' || state === 'watching';
    const rim = state === 'idle' ? tone.grey : state === 'watching' ? tone.violet : tone.white;
    for (const [x, y] of body) {
      let colour;
      if (hollow) colour = tone.white;
      else if (state === 'stopped') colour = tone.grey;
      else if (state === 'remembering') colour = (x + y) / 22 + (at(x, y) - 0.5) * 0.5 > 0.45 ? tone.blue : '#6f93ff';
      else if (state === 'thinking') {
        const wave = 0.5 + 0.5 * Math.sin((x + y) * 0.42 - tick * 0.55);
        colour = wave + (at(x, y) - 0.5) * 0.7 > 0.72 ? tone.lilac : (x - y) / 18 + at(x, y) > 0.5 ? tone.blue : tone.violet;
      } else {
        const depth = (x + y) / 16 + (at(x, y) - 0.5) * 0.55;
        colour = depth < 0.35 ? tone.light : depth < 0.78 ? tone.act : tone.deep;
      }
      cells.set(key(x + 1, y + 1), colour);
    }
    let badge = badges[state];
    if (state === 'listening') {
      const levels = [0, 2, 4].map((i) => 1 + Math.round(2 + 2 * Math.sin(tick * 0.9 + i * 1.7)));
      badge = Array.from({ length: 5 }, (_, y) => [0, 1, 2, 3, 4].map((x) => (x % 2 === 0 && 5 - y <= levels[x / 2] ? '#' : '.')).join(''));
    }
    const badgeColour = { stopped: tone.grey, remembering: tone.blue }[state] || tone.act;
    if (badge && !(state === 'watching' && tick % 10 > 6)) {
      badge.forEach((row, y) => [...row].forEach((c, x) => { if (c === '#') cells.set(key(x + 9, y + 9), badgeColour); }));
    }
    const out = [], seen = new Set();
    for (const [k, colour] of cells) {
      const x = k % 32, y = (k - x) / 32;
      out.push([x, y, colour]);
      for (let dy = -1; dy <= 1; dy++) for (let dx = -1; dx <= 1; dx++) {
        const near = key(x + dx, y + dy);
        if (!cells.has(near) && !seen.has(near)) { seen.add(near); out.push([x + dx, y + dy, rim]); }
      }
    }
    return out;
  }

  function drawCursor(canvas, state, tick) {
    if (canvas.width !== 15) canvas.width = canvas.height = 15;
    const g = canvas.getContext('2d');
    g.clearRect(0, 0, 15, 15);
    for (const [x, y, colour] of cursorCells(state, tick)) { g.fillStyle = colour; g.fillRect(x, y, 1, 1); }
  }

  const moving = new Set(['listening', 'thinking', 'watching']);
  /** A cursor that redraws only while its state moves and it can be seen. */
  class Cursor {
    constructor(canvas, state = 'idle') {
      this.canvas = canvas; this.tick = 2; this.visible = true;
      new IntersectionObserver(([e]) => { this.visible = e.isIntersecting; this.run(); }).observe(canvas);
      calm.addEventListener('change', () => this.run());
      this.set(state);
    }
    set(state) {
      this.state = state; this.canvas.dataset.state = state;
      drawCursor(this.canvas, state, this.tick); this.run();
    }
    run() {
      const on = moving.has(this.state) && this.visible && !calm.matches;
      if (on && !this.timer) this.timer = setInterval(() => drawCursor(this.canvas, this.state, ++this.tick), 120);
      if (!on) { clearInterval(this.timer); this.timer = 0; }
    }
  }

  // Smooth noise from a fixed table, so the sky is the same for everyone.
  const table = new Float32Array(4096);
  let seed = 7;
  for (let i = 0; i < 4096; i++) { seed = (seed * 16807) % 2147483647; table[i] = seed / 2147483647; }
  const lattice = (x, y) => table[((y & 63) << 6) | (x & 63)];
  function noise(x, y) {
    const x0 = Math.floor(x), y0 = Math.floor(y);
    let u = x - x0, v = y - y0;
    u = u * u * (3 - 2 * u); v = v * v * (3 - 2 * v);
    const a = lattice(x0, y0), b = lattice(x0 + 1, y0), c = lattice(x0, y0 + 1), d = lattice(x0 + 1, y0 + 1);
    return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v;
  }

  const ramps = {
    light: ['#f3f2fd', '#dfdcfc', '#c3bcfa', '#a093f7', '#7c69f2', '#5d50ea', '#4159ea'],
    dark: ['#100d26', '#18133a', '#251b5c', '#36288c', '#4b39bd', '#5a54dc', '#5f82f6'],
  };

  /** Clouds in seven colours. Cells are 4 px and stay put; only what they show drifts. */
  class Sky {
    constructor(canvas, { floor = 0.3, ramp } = {}) {
      Object.assign(this, { canvas, floor, ramp, drift: 0, rings: [], visible: false });
      this.g = canvas.getContext('2d');
      new ResizeObserver(() => this.size()).observe(canvas);
      new IntersectionObserver(([e]) => { this.visible = e.isIntersecting; this.run(); }).observe(canvas);
      document.addEventListener('visibilitychange', () => this.run());
      dark.addEventListener('change', () => this.draw());
      calm.addEventListener('change', () => this.run());
      this.size();
    }
    size() {
      const w = Math.ceil(this.canvas.clientWidth / 4), h = Math.ceil(this.canvas.clientHeight / 4);
      if (!w || !h || (w === this.canvas.width && h === this.canvas.height && this.image)) return;
      this.canvas.width = w; this.canvas.height = h;
      this.image = this.g.createImageData(w, h);
      this.draw();
    }
    run() {
      const on = this.visible && !document.hidden && !calm.matches;
      if (on && !this.timer) this.timer = setInterval(() => { this.drift += 0.25; this.draw(); }, 125);
      if (!on) { clearInterval(this.timer); this.timer = 0; }
    }
    /** A low-resolution ripple, from a point in page pixels. */
    ripple(clientX, clientY) {
      if (calm.matches) return;
      const box = this.canvas.getBoundingClientRect();
      this.rings.push({ x: (clientX - box.x) / 4, y: (clientY - box.y) / 4, r: 2 });
    }
    draw() {
      if (!this.image) return;
      const { width: w, height: h } = this.canvas, data = this.image.data;
      const ramp = (this.ramp || (dark.matches ? ramps.dark : ramps.light)).map(rgb), top = ramp.length - 1;
      for (let y = 0, i = 0; y < h; y++) {
        const fall = Math.max(0, y / h - this.floor) / (1 - this.floor), base = fall * fall * (3 - 2 * fall);
        const depth = 0.16 + 0.5 * Math.min(1, fall * 2.2);
        for (let x = 0; x < w; x++, i += 4) {
          const n = 0.62 * noise((x + this.drift) / 34, y / 13) + 0.27 * noise((x + this.drift * 1.6) / 13 + 9, y / 6 + 5) + 0.11 * noise(x / 5 + 31, y / 3);
          let v = base * 1.06 + (0.47 - n) * depth;
          for (const ring of this.rings) {
            const d = Math.abs(Math.hypot(x - ring.x, (y - ring.y)) - ring.r);
            if (d < 5) v += (1 - d / 5) * 0.34 * Math.max(0, 1 - ring.r / 110);
          }
          const level = Math.max(0, Math.min(top, Math.floor(v * top + at(x, y))));
          const c = ramp[level];
          data[i] = c[0]; data[i + 1] = c[1]; data[i + 2] = c[2]; data[i + 3] = 255;
        }
      }
      this.g.putImageData(this.image, 0, 0);
      this.rings = this.rings.filter((ring) => (ring.r += 7) < 110);
    }
  }

  /** Thinking: a dithered band that runs along a strip of cells. */
  class Shimmer {
    constructor(canvas) { this.canvas = canvas; this.tick = 0; }
    draw() {
      const c = this.canvas, w = Math.max(8, Math.floor(c.clientWidth / 4)), h = 2;
      if (c.width !== w) { c.width = w; c.height = h; }
      const g = c.getContext('2d');
      g.clearRect(0, 0, w, h);
      for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
        const wave = 0.5 + 0.5 * Math.sin((x / w) * 9 - this.tick * 0.35);
        if (wave < at(x, y) * 0.9) continue;
        g.fillStyle = wave > 0.86 ? tone.lilac : x / w + (at(x, y) - 0.5) * 0.4 > 0.5 ? tone.blue : tone.violet;
        g.fillRect(x, y, 1, 1);
      }
    }
    set(on) {
      clearInterval(this.timer); this.timer = 0;
      this.canvas.hidden = !on;
      if (!on) return;
      this.draw();
      if (!calm.matches) this.timer = setInterval(() => { this.tick++; this.draw(); }, 100);
    }
  }

  /** The ring a press leaves, in cells of 2 px. */
  function ring(canvas) {
    const g = canvas.getContext('2d'), n = 33, mid = 16;
    canvas.width = canvas.height = n;
    let r = calm.matches ? 11 : 3;
    const step = () => {
      g.clearRect(0, 0, n, n);
      if (r > 16) return canvas.remove();
      g.fillStyle = tone.act;
      for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
        const d = Math.hypot(x - mid, y - mid);
        if (Math.abs(d - r) < 1.1 && 1.25 - r / 17 > at(x, y)) g.fillRect(x, y, 1, 1);
      }
      r += 2.4;
      setTimeout(calm.matches ? () => canvas.remove() : step, calm.matches ? 500 : 70);
    };
    step();
  }

  return { at, tone, calm, dark, body, cursorCells, drawCursor, Cursor, Sky, Shimmer, ring };
})();
