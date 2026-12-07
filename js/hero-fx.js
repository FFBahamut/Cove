// Hero effects, written for this site:
//  1. A soft light band behind the hero, tinted by the selected theme and
//     nudged by the same generated signal that drives the demo island.
//  2. A one-time word reveal on the headline (CSS keyframes; this file only
//     lines up the gradient and pauses it while the hero is not in view).
// Both stop when the hero is off-screen or the tab is hidden, and show their
// final still state under prefers-reduced-motion or the page's Pause button.
import { reducedMotion, isGlobalPaused, themeStops } from "./island.js";

const SMALL = matchMedia("(max-width: 700px)");

function lowPower() {
  const n = navigator;
  if (n.connection && n.connection.saveData) return true;
  if (n.deviceMemory && n.deviceMemory <= 2) return true;
  return SMALL.matches && n.hardwareConcurrency && n.hardwareConcurrency <= 4;
}

const rgb = (hex) => {
  const v = parseInt(hex.slice(1), 16);
  return [(v >> 16) / 255, ((v >> 8) & 255) / 255, (v & 255) / 255];
};

const VERT = "attribute vec2 p;void main(){gl_Position=vec4(p,0.,1.);}";
// Value noise, two drifting layers set the height of one wide band; a third
// layer breaks it into soft curtains. Output is premultiplied alpha.
const FRAG = `precision mediump float;
uniform vec2 r;uniform float t,e;uniform vec3 c1,c2,c3;
float h(vec2 p){return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453);}
float n(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);
return mix(mix(h(i),h(i+vec2(1.,0.)),f.x),mix(h(i+vec2(0.,1.)),h(i+1.),f.x),f.y);}
void main(){vec2 u=gl_FragCoord.xy/r;float x=u.x*2.4;
float w=n(vec2(x*1.2+t*.045,t*.06))*.8+n(vec2(x*2.6-t*.07,4.+t*.05))*.4;
float d=u.y-(.6+(w-.6)*.42);
float b=exp(-d*d*(16.-e*7.));
float k=.5+.5*n(vec2(x*5.+t*.12,u.y*1.6-t*.05));
vec3 c=mix(c1,c2,smoothstep(0.,.55,u.x));c=mix(c,c3,smoothstep(.45,1.,u.x));
float a=b*k*(.5+.5*e)*smoothstep(.0,.4,u.y);
gl_FragColor=vec4(c*a,a);}`;

export function initHeroFx({ hero, getTheme, getSignal }) {
  if (!hero) return { sync() {}, setTheme() {} };
  let inView = true, bgInView = true;
  let running = false, raf = 0, last = 0, t = 7, energy = 0.35;
  let gl = null, prog = null, U = {};
  const col = { now: [], to: [] };

  /* ---- headline reveal -------------------------------------------- */
  const grad = hero.querySelector("h1 .grad");
  const words = grad ? [...grad.querySelectorAll(".w")] : [];
  function lineUp() {
    if (!words.length) return;
    const x0 = words[0].offsetLeft;
    const lastW = words[words.length - 1];
    // Each word carries the full-line gradient, shifted to its own place,
    // so the colours run across the line as one.
    grad.style.setProperty("--lw", lastW.offsetLeft + lastW.offsetWidth - x0 + "px");
    words.forEach((w) => w.style.setProperty("--x", w.offsetLeft - x0 + "px"));
  }
  lineUp();
  document.fonts?.ready.then(lineUp);
  if (grad) new ResizeObserver(lineUp).observe(grad);

  /* ---- background ------------------------------------------------- */
  const canvas = document.createElement("canvas");
  canvas.className = "hero-aurora";
  canvas.setAttribute("aria-hidden", "true");

  function setup() {
    if (lowPower()) return false;
    gl = canvas.getContext("webgl", { alpha: true, antialias: false, depth: false, premultipliedAlpha: true, powerPreference: "low-power" });
    if (!gl) return false;
    const sh = (type, src) => { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); return s; };
    prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER, VERT));
    gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) return false;
    gl.useProgram(prog);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const loc = gl.getAttribLocation(prog, "p");
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
    for (const k of ["r", "t", "e", "c1", "c2", "c3"]) U[k] = gl.getUniformLocation(prog, k);
    return true;
  }
  const ok = setup();
  if (ok) {
    hero.prepend(canvas);
    hero.classList.add("has-aurora");
    canvas.addEventListener("webglcontextlost", (ev) => {
      ev.preventDefault(); stop(); canvas.remove(); hero.classList.remove("has-aurora");
    });
    new ResizeObserver(size).observe(canvas);
  }

  function size() {
    // Low internal resolution: the light is soft, so the browser's scaling
    // hides it. Small screens get an even smaller buffer.
    const s = SMALL.matches ? 0.22 : 0.3, cap = SMALL.matches ? 220 : 560;
    const w = Math.max(32, Math.min(cap, Math.round(canvas.clientWidth * s)));
    const h = Math.max(16, Math.round(w * canvas.clientHeight / Math.max(1, canvas.clientWidth)));
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; draw(); }
  }

  function setTheme(id, instant) {
    const st = themeStops(id);
    col.to = [st[0], st[Math.floor(st.length / 2)], st[st.length - 1]].map(rgb);
    if (instant || !col.now.length) col.now = col.to.map((c) => c.slice());
    if (!running) { col.now = col.to.map((c) => c.slice()); draw(); }
  }

  function draw() {
    if (!ok || !col.now.length) return;
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.uniform2f(U.r, canvas.width, canvas.height);
    gl.uniform1f(U.t, t);
    gl.uniform1f(U.e, energy);
    gl.uniform3fv(U.c1, col.now[0]);
    gl.uniform3fv(U.c2, col.now[1]);
    gl.uniform3fv(U.c3, col.now[2]);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  }

  function frame(ts) {
    raf = requestAnimationFrame(frame);
    const min = SMALL.matches ? 1000 / 30 - 4 : 1000 / 60 - 4;
    if (last && ts - last < min) return;
    const dt = last ? Math.min(0.1, (ts - last) / 1000) : 0.016;
    last = ts;
    t += dt;
    // Gentle response: low bands plus the kick, heavily smoothed.
    const sig = getSignal && getSignal();
    if (sig && sig.levels) {
      let lo = 0;
      for (let i = 0; i < 8; i++) lo += sig.levels[i];
      const target = Math.min(1, 0.15 + (lo / 8) * 0.5 + sig.beat * 0.3);
      energy += (target - energy) * Math.min(1, dt * 3);
    }
    const k = Math.min(1, dt * 3);
    col.now.forEach((c, i) => c.forEach((v, j) => { c[j] = v + (col.to[i][j] - v) * k; }));
    draw();
  }

  function stop() { running = false; cancelAnimationFrame(raf); raf = 0; last = 0; }

  function sync() {
    const still = reducedMotion.matches || isGlobalPaused();
    const go = !still && bgInView && !document.hidden;
    // The headline reveal waits until the hero is actually on screen.
    hero.classList.toggle("fx-hold", !inView || document.hidden);
    if (!ok) return;
    if (go && !running) { running = true; raf = requestAnimationFrame(frame); }
    else if (!go && running) stop();
    if (still) { energy = 0.35; col.now = col.to.map((c) => c.slice()); draw(); }
  }

  // Watch the light itself (not the whole hero), so it stops as soon as it
  // scrolls away; the headline gets its own observer for the reveal.
  new IntersectionObserver((es) => { inView = es[es.length - 1].isIntersecting; sync(); })
    .observe(hero.querySelector("h1") || hero);
  if (ok) new IntersectionObserver((es) => { bgInView = es[es.length - 1].isIntersecting; sync(); }).observe(canvas);
  document.addEventListener("visibilitychange", sync);
  reducedMotion.addEventListener?.("change", sync);
  setTheme(getTheme(), true);
  if (ok) size();
  sync();
  return { sync, setTheme };
}
