// The mock Cove island: HTML/CSS chrome, a canvas visualizer and a
// generated signal. No real audio is used anywhere.
import { THEMES, BACKGROUNDS, TRACK, LYRICS, LOOP, PROCESSES } from "./data.js";

export const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");

/* ------------------------------------------------------------------ */
/* Fake signal                                                         */
/* ------------------------------------------------------------------ */

const BANDS = 48;
const BPM = 108;

function hash(n) {
  const s = Math.sin(n * 127.1 + 311.7) * 43758.5453;
  return s - Math.floor(s);
}
function noise(x) {
  const i = Math.floor(x), f = x - i;
  const u = f * f * (3 - 2 * f);
  return hash(i) * (1 - u) + hash(i + 1) * u;
}

/** Spectrum-like levels from a few oscillators, a kick and a hi-hat. */
class Signal {
  constructor(seed = 1) {
    this.seed = seed;
    this.levels = new Float32Array(BANDS);
    this.beat = 0;
  }
  sample(t, dt) {
    const period = 60 / BPM;
    const phase = (t % period) / period;
    const kick = Math.exp(-phase * 7);
    const hat = Math.exp(-(((t + period / 2) % period) / period) * 14);
    this.beat = kick;
    // Gentle "song sections": louder and quieter stretches.
    const section = 0.75 + 0.25 * Math.sin(t * 0.21 + this.seed);
    for (let i = 0; i < BANDS; i++) {
      const x = i / (BANDS - 1);
      const tilt = 1 - 0.55 * x;
      const low = kick * Math.max(0, 1 - x * 3.2) * 0.75;
      const mid = 0.32 * noise(t * (1.6 + x * 3) + i * 0.37 + this.seed * 9) + 0.12 * Math.sin(t * (2 + x * 5) + i);
      const high = hat * Math.max(0, x - 0.55) * 0.6;
      let v = (0.18 + low + mid + high) * tilt * section;
      v = Math.min(1, Math.max(0.02, v));
      const cur = this.levels[i];
      const k = v > cur ? Math.min(1, dt * 22) : Math.min(1, dt * 6);
      this.levels[i] = cur + (v - cur) * k;
    }
    return this.levels;
  }
  /** A fixed, pleasant frame for reduced motion. */
  still() {
    for (let i = 0; i < BANDS; i++) {
      const x = i / (BANDS - 1);
      this.levels[i] = Math.max(0.06, (0.62 - 0.4 * x) * (0.7 + 0.3 * Math.sin(i * 0.9)));
    }
    this.beat = 0.3;
    return this.levels;
  }
}

/* ------------------------------------------------------------------ */
/* Visualizer drawing                                                  */
/* ------------------------------------------------------------------ */

function resample(levels, n) {
  const out = new Array(n);
  for (let i = 0; i < n; i++) {
    const a = (i / n) * levels.length, b = ((i + 1) / n) * levels.length;
    let s = 0, c = 0;
    for (let j = Math.floor(a); j < Math.ceil(b); j++) { s += levels[Math.min(j, levels.length - 1)]; c++; }
    out[i] = s / Math.max(c, 1);
  }
  return out;
}

function gradient(ctx, w, stops, vertical = false, h = 0) {
  const g = vertical ? ctx.createLinearGradient(0, h, 0, 0) : ctx.createLinearGradient(0, 0, w, 0);
  stops.forEach((c, i) => g.addColorStop(stops.length === 1 ? 0 : i / (stops.length - 1), c));
  return g;
}

function rrect(ctx, x, y, w, h, r) {
  r = Math.max(0, Math.min(r, w / 2, h / 2));
  if (ctx.roundRect) { ctx.beginPath(); ctx.roundRect(x, y, w, h, r); ctx.fill(); }
  else ctx.fillRect(x, y, w, h);
}

export function drawVisualizer(ctx, w, h, levels, style, stops, compact, count = 0) {
  ctx.clearRect(0, 0, w, h);
  if (w < 2 || h < 2) return;
  const unit = Math.max(1, w / 300);
  if (compact) levels = Array.from(levels, (l) => Math.min(1, l * 1.35));
  if (style === "wave") {
    const n = count ? Math.max(4, count * 2) : compact ? 14 : 36;
    const v = resample(levels, n);
    const step = w / (n - 1);
    const pts = v.map((l, i) => [i * step, h - Math.max(0.04, l) * h * 0.92]);
    ctx.beginPath();
    ctx.moveTo(0, h);
    ctx.lineTo(pts[0][0], pts[0][1]);
    for (let i = 1; i < pts.length; i++) {
      const [x0, y0] = pts[i - 1], [x1, y1] = pts[i];
      const mx = (x0 + x1) / 2;
      ctx.bezierCurveTo(mx, y0, mx, y1, x1, y1);
    }
    ctx.lineTo(w, h);
    ctx.closePath();
    ctx.globalAlpha = 0.35;
    ctx.fillStyle = gradient(ctx, w, stops);
    ctx.fill();
    ctx.globalAlpha = 1;
    ctx.beginPath();
    ctx.moveTo(pts[0][0], pts[0][1]);
    for (let i = 1; i < pts.length; i++) {
      const [x0, y0] = pts[i - 1], [x1, y1] = pts[i];
      const mx = (x0 + x1) / 2;
      ctx.bezierCurveTo(mx, y0, mx, y1, x1, y1);
    }
    ctx.lineWidth = Math.max(1.5, 2 * unit);
    ctx.strokeStyle = gradient(ctx, w, stops);
    ctx.stroke();
    return;
  }
  const n = count || (compact ? (style === "led" ? 7 : 9) : Math.max(16, Math.min(40, Math.round(w / (style === "led" ? 11 : 8)))));
  const v = resample(levels, n);
  const gap = Math.max(1, (w / n) * 0.28);
  const bw = (w - gap * (n - 1)) / n;
  if (style === "led") {
    const rows = compact ? 4 : Math.max(6, Math.min(12, Math.round(h / 7)));
    const rg = Math.max(1, (h / rows) * 0.22);
    const rh = (h - rg * (rows - 1)) / rows;
    const lit = gradient(ctx, w, stops, true, h);
    for (let i = 0; i < n; i++) {
      const on = Math.round(Math.min(1, v[i] * 1.15) * rows);
      for (let r = 0; r < rows; r++) {
        const y = h - (r + 1) * rh - r * rg;
        ctx.fillStyle = r < on ? lit : "rgba(255,255,255,0.08)";
        rrect(ctx, i * (bw + gap), y, bw, rh, Math.min(2 * unit, rh / 2));
      }
    }
    return;
  }
  ctx.fillStyle = gradient(ctx, w, stops);
  for (let i = 0; i < n; i++) {
    const x = i * (bw + gap);
    if (style === "mirror") {
      const bh = Math.max(bw * 0.6, v[i] * h * 0.95);
      ctx.globalAlpha = 1;
      rrect(ctx, x, h / 2 - bh / 2, bw, bh, bw / 2);
    } else {
      const bh = Math.max(bw * 0.7, v[i] * h);
      rrect(ctx, x, h - bh, bw, bh, bw / 2);
    }
  }
  ctx.globalAlpha = 1;
}

/* ------------------------------------------------------------------ */
/* Shared animation ticker                                             */
/* ------------------------------------------------------------------ */

const islands = new Set();
let raf = 0, lastTs = 0;
let globalPaused = false;

function shouldRun(isl) {
  return isl.visible && isl.enabled && !isl.paused && !globalPaused && !document.hidden && !reducedMotion.matches;
}
function tick(ts) {
  raf = 0;
  const dt = lastTs ? Math.min(0.05, (ts - lastTs) / 1000) : 0.016;
  lastTs = ts;
  let any = false;
  for (const isl of islands) {
    if (shouldRun(isl)) { isl.frame(dt); any = true; }
  }
  if (any) raf = requestAnimationFrame(tick);
  else lastTs = 0;
}
export function kick() {
  if (!raf) {
    for (const isl of islands) if (shouldRun(isl)) { raf = requestAnimationFrame(tick); return; }
  }
}
export function setGlobalPaused(v) {
  globalPaused = v;
  if (v) for (const isl of islands) isl.renderStill();
  kick();
}
export function isGlobalPaused() { return globalPaused; }
document.addEventListener("visibilitychange", kick);
reducedMotion.addEventListener?.("change", () => { for (const isl of islands) isl.renderStill(); kick(); });

/* ------------------------------------------------------------------ */
/* Icons                                                               */
/* ------------------------------------------------------------------ */

const I = {
  prev: '<svg viewBox="0 0 24 24"><path d="M6 5h2v14H6zM20 5v14L9 12z"/></svg>',
  next: '<svg viewBox="0 0 24 24"><path d="M16 5h2v14h-2zM4 5v14l11-7z"/></svg>',
  play: '<svg viewBox="0 0 24 24"><path d="M7 4v16l13-8z"/></svg>',
  pause: '<svg viewBox="0 0 24 24"><path d="M6 4h4v16H6zM14 4h4v16h-4z"/></svg>',
  speaker: '<svg viewBox="0 0 24 24"><path d="M4 9h4l5-4v14l-5-4H4z"/><path d="M16 8.5a5 5 0 0 1 0 7" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
  sun: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="4.5"/><g stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M12 2v2.5M12 19.5V22M2 12h2.5M19.5 12H22M4.9 4.9l1.8 1.8M17.3 17.3l1.8 1.8M4.9 19.1l1.8-1.8M17.3 6.7l1.8-1.8"/></g></svg>',
  bolt: '<svg viewBox="0 0 24 24"><path d="M13 2 4 14h6l-1 8 9-12h-6z"/></svg>',
  phones: '<svg viewBox="0 0 24 24"><path d="M4 14a8 8 0 0 1 16 0" fill="none" stroke="currentColor" stroke-width="2"/><rect x="3" y="13" width="5" height="8" rx="2"/><rect x="16" y="13" width="5" height="8" rx="2"/></svg>',
  tray: '<svg viewBox="0 0 24 24"><path d="M3 13l3-8h12l3 8v6H3z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/><path d="M3 13h5l1 2h6l1-2h5" fill="none" stroke="currentColor" stroke-width="2"/></svg>',
  timer: '<svg viewBox="0 0 24 24"><circle cx="12" cy="13" r="8" fill="none" stroke="currentColor" stroke-width="2"/><path d="M12 13V9M9 2h6" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
  cal: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="16" rx="3" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3 10h18M8 3v4M16 3v4" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg>',
  note: '<svg viewBox="0 0 24 24"><path d="M9 17V5l11-2v12" fill="none" stroke="currentColor" stroke-width="2"/><circle cx="6.5" cy="17.5" r="2.5"/><circle cx="17.5" cy="15.5" r="2.5"/></svg>',
};

const BANNERS = [
  { icon: I.speaker, label: "Volume", bar: 0.6 },
  { icon: I.sun, label: "Brightness", bar: 0.75 },
  { icon: I.bolt, label: "Charger connected", bar: null },
  { icon: I.phones, label: "Headphones connected", bar: null },
];

/* ------------------------------------------------------------------ */
/* Geometry (design pixels; the whole island is scaled to fit)         */
/* ------------------------------------------------------------------ */

const TOP = 32, NOTCH = 180, MON = 72;
const OPEN = { standard: [440, 190], large: [520, 230] };

function islandSize(s, banner) {
  if (s.view === "open") {
    const [w, h] = OPEN[s.size];
    return [w + (s.mods.monitor ? MON : 0), h];
  }
  const lyric = s.capsule === "lyrics" || s.capsule === "album-lyrics";
  let w = lyric ? 340 : 300;
  if (s.mods.timer) w += 44;
  let h = lyric ? 60 : TOP;
  if (banner) h += 30;
  return [w, h];
}
const MAX_W = OPEN.large[0] + MON;
const MAX_H = OPEN.large[1];

function fmt(sec) {
  sec = Math.max(0, Math.floor(sec));
  return `${Math.floor(sec / 60)}:${String(sec % 60).padStart(2, "0")}`;
}

export function themeStops(id) {
  const t = THEMES.find((x) => x.id === id) || THEMES[0];
  return t.fromArtwork ? TRACK.art : t.stops;
}

/* ------------------------------------------------------------------ */
/* Island                                                              */
/* ------------------------------------------------------------------ */

let uid = 0;

export class Island {
  /**
   * @param {HTMLElement} stage  empty container that becomes the scene
   * @param {object} state       initial state
   * @param {object} opts        { interactive, onToggle, seed, compactStage }
   */
  constructor(stage, state, opts = {}) {
    this.stage = stage;
    this.state = structuredClone(state);
    this.opts = opts;
    this.id = ++uid;
    this.signal = new Signal(opts.seed ?? this.id);
    this.time = opts.startTime ?? 0;
    this.visible = false;
    this.enabled = true;
    this.paused = false;
    this.lineIndex = -2;
    this.banner = null;
    this.bannerUntil = 0;
    this.nextBannerAt = 1.5;
    this.bannerIndex = 0;
    this.scale = 1;
    this.build();
    this.apply();
    islands.add(this);

    this.io = new IntersectionObserver((entries) => {
      this.visible = entries[0].isIntersecting;
      kick();
    }, { rootMargin: "80px" });
    this.io.observe(stage);
    this.ro = new ResizeObserver(() => this.layout());
    this.ro.observe(stage);
    this.renderStill();
  }

  build() {
    const s = this.stage;
    s.classList.add("stage");
    s.innerHTML = `
      <div class="stage-wall" aria-hidden="true"></div>
      <div class="menubar" aria-hidden="true">
        <span class="mb-l"><b>Cove</b><span>File</span><span>Edit</span><span>View</span></span>
        <span class="mb-r"><i class="mb-ico"></i><i class="mb-ico"></i><span>10:24</span></span>
      </div>
      <div class="isl-wrap">
        <div class="isl">
          <div class="isl-bg"></div>
          <div class="isl-glow" aria-hidden="true"></div>
          <div class="cap" aria-hidden="true">
            <div class="cap-l"><span class="art art-sm"></span></div>
            <div class="cap-r"><span class="cap-viz"></span><span class="chip-timer cap-timer">${I.timer}<b class="tm">5:00</b></span></div>
            <div class="cap-lyric"><span class="ln-fill">${LYRICS[0].text}</span></div>
          </div>
          <div class="open" aria-hidden="true">
            <div class="o-top">
              <div class="o-top-l"><span class="dot" title="Capturing system audio"></span><span class="chip chip-shelf">${I.tray}<b>Shelf</b><em>3</em></span></div>
              <div class="o-top-r"><span class="chip chip-timer">${I.timer}<b class="tm">5:00</b></span></div>
            </div>
            <div class="o-body">
              <div class="o-art"><span class="art art-lg"></span>
                <span class="o-ctrls"><i>${I.prev}</i><i class="o-pp">${I.pause}</i><i>${I.next}</i></span>
              </div>
              <div class="o-main">
                <div class="o-head">
                  <div class="o-titles">
                    <div class="o-title">${TRACK.title}</div>
                    <div class="o-artist">${TRACK.artist} <span class="o-src">${I.note}${TRACK.source}</span></div>
                  </div>
                  <span class="chip chip-cal">${I.cal}<b>Review · 12 min</b><em>Join</em></span>
                </div>
                <div class="o-lyrics">
                  <div class="ln ln-prev"></div>
                  <div class="ln ln-active"><span class="ln-fill"></span></div>
                  <div class="ln ln-next"></div>
                </div>
                <div class="o-viz"></div>
                <div class="o-prog"><span class="o-t0">1:04</span><span class="bar"><i></i></span><span class="o-t1">${fmt(TRACK.duration)}</span></div>
              </div>
              <div class="o-mon">
                <div class="ring" data-k="cpu"><svg viewBox="0 0 36 36"><circle class="r-bg" cx="18" cy="18" r="15"/><circle class="r-fg" cx="18" cy="18" r="15"/></svg><b>23%</b><small>CPU</small></div>
                <div class="ring" data-k="mem"><svg viewBox="0 0 36 36"><circle class="r-bg" cx="18" cy="18" r="15"/><circle class="r-fg" cx="18" cy="18" r="15"/></svg><b>61%</b><small>Memory</small></div>
              </div>
            </div>
          </div>
          <div class="notch" aria-hidden="true"></div>
          <div class="banner" aria-hidden="true"><span class="b-ico"></span><span class="b-l"></span><span class="b-bar"><i></i></span></div>
        </div>
        <div class="mon-pop" aria-hidden="true">
          <div class="mp-h">Busiest processes</div>
          ${PROCESSES.map((p) => `<div class="mp-r"><span>${p.name}</span><b>${p.base}%</b></div>`).join("")}
        </div>
      </div>`;
    const q = (sel) => s.querySelector(sel);
    this.el = {
      wrap: q(".isl-wrap"), isl: q(".isl"), bg: q(".isl-bg"), glow: q(".isl-glow"),
      capViz: q(".cap-viz"), oViz: q(".o-viz"), capLyric: q(".cap-lyric .ln-fill"),
      prev: q(".ln-prev"), active: q(".ln-active"), activeFill: q(".ln-active .ln-fill"), next: q(".ln-next"),
      t0: q(".o-t0"), bar: q(".o-prog .bar i"), timers: s.querySelectorAll(".tm"),
      banner: q(".banner"), bIco: q(".b-ico"), bL: q(".b-l"), bBar: q(".b-bar i"),
      rings: s.querySelectorAll(".ring"), mon: q(".o-mon"), pop: q(".mon-pop"),
      mpVals: s.querySelectorAll(".mp-r b"), lyrics: q(".o-lyrics"),
    };
    this.canvas = document.createElement("canvas");
    this.canvas.setAttribute("aria-hidden", "true");
    this.ctx = this.canvas.getContext("2d");
    // After a size change settles, redraw at the final size (matters when paused).
    this.el.isl.addEventListener("transitionend", (e) => {
      if (e.target === this.el.isl && (e.propertyName === "width" || e.propertyName === "height")) {
        this.sizeCanvas();
        this.renderStill();
      }
    });

    if (this.opts.interactive) {
      const isl = this.el.isl;
      isl.tabIndex = 0;
      isl.setAttribute("role", "button");
      isl.addEventListener("click", () => this.opts.onToggle?.());
      isl.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") { e.preventDefault(); this.opts.onToggle?.(); }
      });
      this.el.mon.addEventListener("mouseenter", () => this.el.pop.classList.add("show"));
      this.el.mon.addEventListener("mouseleave", () => this.el.pop.classList.remove("show"));
    }
  }

  set(patch) {
    const s = this.state;
    for (const k in patch) {
      if (k === "mods") s.mods = { ...s.mods, ...patch.mods };
      else s[k] = patch[k];
    }
    if (patch.mods && patch.mods.alerts) { this.nextBannerAt = this.time + 0.4; }
    if (patch.mods && patch.mods.alerts === false) this.hideBanner();
    this.apply();
    this.renderStill();
  }

  apply() {
    const s = this.state, isl = this.el.isl;
    isl.dataset.view = s.view;
    isl.dataset.size = s.size;
    isl.dataset.layout = s.layout;
    isl.dataset.capsule = s.capsule;
    isl.dataset.bg = s.bg;
    isl.dataset.style = s.style;
    isl.dataset.theme = s.theme;
    for (const m of ["monitor", "shelf", "alerts", "timer", "calendar"]) isl.classList.toggle("m-" + m, !!s.mods[m]);
    if (this.opts.interactive) {
      isl.setAttribute("aria-expanded", String(s.view === "open"));
      isl.setAttribute("aria-label", s.view === "open" ? "Demo island, open. Press to close." : "Demo island, closed. Press to open.");
    }
    // Move the single canvas to wherever this view draws.
    const host = s.view === "open" ? this.el.oViz : this.el.capViz;
    if (this.canvas.parentNode !== host) host.appendChild(this.canvas);
    this.layout();
  }

  layout() {
    const s = this.state;
    const [w, h] = islandSize(s, !!this.banner);
    const isl = this.el.isl;
    isl.style.width = w + "px";
    isl.style.height = h + "px";
    const o = this.opts;
    const sw = this.stage.clientWidth || 600;
    const cap = o.maxScale ?? 1.25;
    const clamp = (v) => Math.min(cap, Math.max(0.3, v));
    // Reference scale: the biggest island fits. On narrow stages the
    // current island is fitted instead, so text stays readable.
    const sRef = clamp((sw - 24) / (o.ref ?? MAX_W));
    const fitCurrent = o.fitCurrent ?? sw < 700;
    let sc = fitCurrent ? clamp((sw - 24) / w) : sRef;
    if (o.fitHeight) {
      const sh = this.stage.clientHeight || 300;
      sc = Math.min(sc, (sh - 70) / h);
      sc = Math.max(0.3, sc);
    }
    this.scale = sc;
    this.el.wrap.style.transform = `translateX(-50%) scale(${sc})`;
    this.stage.style.setProperty("--s", sc);
    if (!o.fitHeight) {
      const stageH = o.stageHeight ? o.stageHeight(sRef, sc) : (MAX_H + 64) * sRef + 20;
      this.stage.style.height = Math.round(stageH) + "px";
    }
    this.sizeCanvas();
  }

  sizeCanvas() {
    const host = this.canvas.parentNode;
    if (!host) return;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    // Layout size (unscaled) x island scale x device pixels.
    const cw = host.clientWidth, ch = host.clientHeight;
    const pw = Math.max(1, Math.round(cw * this.scale * dpr));
    const ph = Math.max(1, Math.round(ch * this.scale * dpr));
    if (this.canvas.width !== pw || this.canvas.height !== ph) {
      this.canvas.width = pw;
      this.canvas.height = ph;
    }
  }

  /** Draw one frame without advancing time (state changes, paused, reduced motion). */
  renderStill() {
    if (reducedMotion.matches) {
      this.signal.still();
      this.drawLyrics(5.2, true);
    } else {
      if (this.time === 0 || this.signal.levels[0] === 0) this.signal.still();
      this.drawLyrics(this.time % LOOP, false);
    }
    this.drawViz();
    this.drawMods(this.time);
  }

  frame(dt) {
    this.time += dt;
    // Width/height transitions change the canvas host size: keep it crisp.
    this.sizeCanvas();
    this.signal.sample(this.time, dt);
    this.el.glow.style.opacity = (0.25 + this.signal.beat * 0.55).toFixed(3);
    this.drawViz();
    this.drawLyrics(this.time % LOOP, false);
    this.drawMods(this.time);
  }

  drawViz() {
    const c = this.canvas;
    if (!c.parentNode) return;
    const compact = this.state.view !== "open";
    const stops = themeStops(this.state.theme);
    if (compact && this.state.capsule === "viz") { this.drawWings(stops); return; }
    drawVisualizer(this.ctx, c.width, c.height, this.signal.levels, this.state.style, stops, compact);
  }

  /** Visualizer-only capsule: bars on both sides of the notch, mirrored, never under it. */
  drawWings(stops) {
    const c = this.canvas, ctx = this.ctx, host = c.parentNode;
    ctx.clearRect(0, 0, c.width, c.height);
    const hw = host.clientWidth, iw = this.el.isl.clientWidth;
    if (!hw || !iw) return;
    const k = c.width / hw;
    const x0 = host.offsetLeft;
    const notchL = (iw - NOTCH) / 2 - x0 - 8;
    const notchR = (iw + NOTCH) / 2 - x0 + 8;
    const levels = this.signal.levels;
    const wings = [
      [0, notchL, Array.from(levels).reverse(), [...stops].reverse()],
      [notchR, hw, levels, stops],
    ];
    for (const [a, b, lv, st] of wings) {
      const ww = b - a;
      if (ww < 18) continue;
      const n = Math.max(3, Math.round(ww / 8));
      const px = Math.round(a * k);
      ctx.save();
      ctx.translate(px, 0);
      drawVisualizer(ctx, Math.round(b * k) - px, c.height, lv, this.state.style, st, true, n);
      ctx.restore();
    }
  }

  drawLyrics(t, still) {
    let idx = -1;
    for (let i = 0; i < LYRICS.length; i++) if (t >= LYRICS[i].t) idx = i;
    const lastEnd = LYRICS[LYRICS.length - 1].t + 3.6;
    const interlude = t >= lastEnd;
    const key = interlude ? -1 : idx;
    if (key !== this.lineIndex) {
      this.lineIndex = key;
      const prev = interlude ? LYRICS[LYRICS.length - 1].text : idx > 0 ? LYRICS[idx - 1].text : "";
      const cur = interlude ? "• • •" : LYRICS[idx].text;
      const next = interlude ? LYRICS[0].text : LYRICS[(idx + 1) % LYRICS.length].text;
      this.el.prev.textContent = prev;
      this.el.activeFill.textContent = cur;
      this.el.next.textContent = next;
      this.el.capLyric.textContent = cur;
      this.el.active.classList.toggle("dots", interlude);
      if (!still && !reducedMotion.matches) {
        this.el.lyrics.classList.remove("shift");
        void this.el.lyrics.offsetWidth;
        this.el.lyrics.classList.add("shift");
      }
    }
    let p;
    if (still) p = 1;
    else if (interlude) p = (t - lastEnd) / (LOOP - lastEnd);
    else p = Math.min(1, (t - LYRICS[idx].t) / 3.2);
    const pv = p.toFixed(3);
    this.el.activeFill.style.setProperty("--p", pv);
    this.el.capLyric.style.setProperty("--p", pv);
    const elapsed = TRACK.startAt + t;
    this.el.t0.textContent = fmt(elapsed);
    this.el.bar.style.transform = `scaleX(${(elapsed / TRACK.duration).toFixed(4)})`;
  }

  drawMods(t) {
    const m = this.state.mods;
    if (m.timer) {
      const left = 300 - (Math.floor(t) % 300);
      const txt = fmt(left === 300 ? 300 : left);
      this.el.timers.forEach((e) => { if (e.textContent !== txt) e.textContent = txt; });
    }
    if (m.monitor) {
      const cpu = Math.round(22 + 9 * noise(t * 0.4 + 3));
      const mem = Math.round(58 + 4 * noise(t * 0.15 + 9));
      [cpu, mem].forEach((v, i) => {
        const r = this.el.rings[i];
        const label = v + "%";
        const b = r.querySelector("b");
        if (b.textContent !== label) b.textContent = label;
        r.querySelector(".r-fg").style.strokeDashoffset = (94.25 * (1 - v / 100)).toFixed(2);
        r.dataset.load = v >= 90 ? "high" : v >= 70 ? "warn" : "ok";
      });
      this.el.mpVals.forEach((e, i) => {
        const v = Math.round(PROCESSES[i].base + 3 * noise(t * 0.5 + i * 4)) + "%";
        if (e.textContent !== v) e.textContent = v;
      });
    }
    if (m.alerts && !reducedMotion.matches) {
      if (this.banner && t >= this.bannerUntil) this.hideBanner();
      else if (!this.banner && t >= this.nextBannerAt) this.showBanner(t);
    }
  }

  showBanner(t) {
    const b = BANNERS[this.bannerIndex++ % BANNERS.length];
    this.banner = b;
    this.bannerUntil = t + 2.6;
    this.el.bIco.innerHTML = b.icon;
    this.el.bL.textContent = b.label;
    this.el.banner.classList.toggle("has-bar", b.bar != null);
    if (b.bar != null) this.el.bBar.style.transform = `scaleX(${b.bar})`;
    this.el.isl.classList.add("banner-on");
    this.layout();
  }

  hideBanner() {
    if (!this.banner) return;
    this.banner = null;
    this.nextBannerAt = this.time + 7;
    this.el.isl.classList.remove("banner-on");
    this.layout();
  }

  setEnabled(v) { this.enabled = v; if (!v) this.renderStill(); kick(); }
  setPaused(v) { this.paused = v; if (v) this.renderStill(); kick(); }
}
