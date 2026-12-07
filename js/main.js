import { SITE } from "../site-config.js";
import { THEMES, BACKGROUNDS, CAPSULE_MODES, STYLES, MODS } from "./data.js";
import { Island, setGlobalPaused, isGlobalPaused, reducedMotion, themeStops } from "./island.js";
import { initShowcase } from "./showcase.js";
import { initHeroFx } from "./hero-fx.js";

document.documentElement.classList.replace("no-js", "js");

/* ------------------------------------------------------------------ */
/* Config: links, version, coming-soon state                           */
/* ------------------------------------------------------------------ */

function applyConfig() {
  const soon = !!SITE.comingSoon;
  document.querySelectorAll("[data-download]").forEach((a) => {
    a.href = SITE.links.releases;
    a.setAttribute("aria-label", soon
      ? "Download Cove from GitHub Releases (first release coming soon)"
      : `Download Cove ${SITE.version} from GitHub Releases`);
  });
  document.querySelectorAll("[data-link]").forEach((a) => {
    const url = SITE.links[a.dataset.link];
    if (url) a.href = url;
  });
  document.querySelectorAll("[data-when-soon]").forEach((e) => { e.hidden = !soon; });
  document.querySelectorAll("[data-when-released]").forEach((e) => { e.hidden = soon; });
  document.querySelectorAll("[data-version]").forEach((e) => { e.textContent = SITE.version; });
  document.querySelectorAll("[data-zip]").forEach((e) => {
    e.textContent = soon ? "Cove-<version>.zip" : `Cove-${SITE.version}.zip`;
  });
  const badge = document.querySelector("[data-version-badge]");
  if (badge) {
    badge.textContent = soon ? "Coming soon" : `v${SITE.version}`;
    badge.classList.toggle("is-soon", soon);
  }
}
applyConfig();

/* ------------------------------------------------------------------ */
/* Shared demo state                                                   */
/* ------------------------------------------------------------------ */

const state = {
  view: "open",
  size: "large",
  layout: "immersive",
  capsule: "album-viz",
  style: "bars",
  theme: "aurora",
  bg: "midnight",
  mods: { monitor: false, shelf: false, alerts: false, timer: false, calendar: false },
};
const listeners = new Set();
function setState(patch) {
  for (const k in patch) {
    if (k === "mods") state.mods = { ...state.mods, ...patch.mods };
    else state[k] = patch[k];
  }
  listeners.forEach((fn) => fn(patch));
}
const store = { get: () => state, set: setState, on: (fn) => listeners.add(fn) };

/* ------------------------------------------------------------------ */
/* Page tint                                                           */
/* ------------------------------------------------------------------ */

function tint() {
  const t = THEMES.find((x) => x.id === state.theme) || THEMES[0];
  const stops = themeStops(t.id);
  const root = document.documentElement.style;
  root.setProperty("--accent", t.accent);
  root.setProperty("--accent-ink", t.ink);
  root.setProperty("--a1", stops[0]);
  root.setProperty("--a2", stops[Math.floor(stops.length / 2)]);
  root.setProperty("--a3", stops[stops.length - 1]);
  document.querySelectorAll('[data-name="theme"]').forEach((e) => { e.textContent = t.name; });
  const b = BACKGROUNDS.find((x) => x.id === state.bg);
  document.querySelectorAll('[data-name="bg"]').forEach((e) => { e.textContent = b ? b.name : ""; });
}

/* ------------------------------------------------------------------ */
/* Controls                                                            */
/* ------------------------------------------------------------------ */

function fill(name, builder) {
  document.querySelectorAll(`[data-fill="${name}"]`).forEach(builder);
}

fill("capsules", (el) => {
  el.innerHTML = CAPSULE_MODES.map((m) => `<button type="button" role="radio" data-value="${m.id}">${m.name}</button>`).join("");
});
fill("styles", (el) => {
  el.innerHTML = STYLES.map((m) => `<button type="button" role="radio" data-value="${m.id}">${m.name}</button>`).join("");
});
fill("themes", (el) => {
  const labels = el.hasAttribute("data-labels");
  el.innerHTML = THEMES.map((t) => {
    const stops = t.fromArtwork ? null : t.stops;
    const bg = stops ? `linear-gradient(135deg,${stops.join(",")})` : "var(--art)";
    return `<button type="button" role="radio" data-value="${t.id}" aria-label="${t.name} theme" title="${t.name}">
      <span class="sw" style="background:${bg}"></span>${labels ? `<span class="sw-n">${t.name}</span>` : ""}</button>`;
  }).join("");
});
fill("backgrounds", (el) => {
  const labels = el.hasAttribute("data-labels");
  el.innerHTML = BACKGROUNDS.map((b) => `<button type="button" role="radio" data-value="${b.id}" aria-label="${b.name} background" title="${b.name}">
      <span class="sw sw-bg" style="background:${b.swatch}"></span>${labels ? `<span class="sw-n">${b.name}</span>` : ""}</button>`).join("");
});
fill("mod-toggles", (el) => {
  el.innerHTML = MODS.map((m) => `<button type="button" class="tg" data-mod="${m.id}" aria-pressed="false">${m.name}</button>`).join("");
});
fill("mod-cards", (el) => {
  el.innerHTML = MODS.map((m) => `
    <article class="mod">
      <h3>${m.name}</h3>
      <p>${m.blurb}</p>
      <button type="button" class="tg tg-card" data-mod="${m.id}" aria-pressed="false" aria-label="Show ${m.name} in the demo">
        <span class="sw-track" aria-hidden="true"><i></i></span><span class="tg-l">Show in demo</span>
      </button>
    </article>`).join("");
});

// Radio groups: click, arrow keys, Home/End (roving tabindex).
document.querySelectorAll('[role="radiogroup"][data-key]').forEach((group) => {
  const key = group.dataset.key;
  const items = () => [...group.querySelectorAll('[role="radio"]')];
  group.addEventListener("click", (e) => {
    const b = e.target.closest('[role="radio"]');
    if (b) setState({ [key]: b.dataset.value });
  });
  group.addEventListener("keydown", (e) => {
    const list = items();
    const i = list.indexOf(document.activeElement);
    if (i < 0) return;
    let j = null;
    if (e.key === "ArrowRight" || e.key === "ArrowDown") j = (i + 1) % list.length;
    else if (e.key === "ArrowLeft" || e.key === "ArrowUp") j = (i - 1 + list.length) % list.length;
    else if (e.key === "Home") j = 0;
    else if (e.key === "End") j = list.length - 1;
    if (j === null) return;
    e.preventDefault();
    list[j].focus();
    setState({ [key]: list[j].dataset.value });
  });
});

document.addEventListener("click", (e) => {
  const t = e.target.closest("[data-mod]");
  if (!t) return;
  const id = t.dataset.mod;
  setState({ mods: { [id]: !state.mods[id] } });
});

function syncControls() {
  document.querySelectorAll('[role="radiogroup"][data-key]').forEach((group) => {
    const val = state[group.dataset.key];
    group.querySelectorAll('[role="radio"]').forEach((b) => {
      const on = b.dataset.value === val;
      b.setAttribute("aria-checked", String(on));
      b.tabIndex = on ? 0 : -1;
    });
  });
  document.querySelectorAll("[data-mod]").forEach((b) => {
    const on = !!state.mods[b.dataset.mod];
    b.setAttribute("aria-pressed", String(on));
    const l = b.querySelector(".tg-l");
    if (l) l.textContent = on ? "Showing in demo" : "Show in demo";
  });
  // Layout and size only matter for the open island; capsule mode only when closed.
  const open = state.view === "open";
  document.querySelectorAll('[data-key="size"], [data-key="layout"]').forEach((g) => g.closest(".ctl").classList.toggle("dim", !open));
  document.querySelectorAll('[data-key="capsule"]').forEach((g) => g.closest(".ctl").classList.toggle("dim", open));
}

/* ------------------------------------------------------------------ */
/* Scenes                                                              */
/* ------------------------------------------------------------------ */

const shared = () => ({ style: state.style, theme: state.theme, bg: state.bg });
const scenes = [];

function scene(id, make, follow) {
  const el = document.getElementById(id);
  if (!el) return null;
  const isl = make(el);
  scenes.push({ isl, follow });
  return isl;
}

const demo = scene("demo-scene", (el) => new Island(el, state, {
  interactive: true,
  seed: 3,
  onToggle: () => setState({ view: state.view === "open" ? "closed" : "open" }),
}), () => ({ ...state }));

const heroIsl = scene("hero-scene", (el) => new Island(el, { ...state, view: "closed", capsule: "album-lyrics", mods: {} }, {
  seed: 7,
  startTime: 3.6,
  stageHeight: (r, s) => 92 * s,
  maxScale: 1.7,
}), () => shared());

scene("looks-scene", (el) => new Island(el, { ...state, view: "open", mods: {} }, {
  seed: 11,
  startTime: 7.2,
  stageHeight: (s) => (262 + 40) * s,
  fitCurrent: true,
  ref: 520,
}), () => ({ ...shared(), size: state.size, layout: state.layout }));

scene("mods-scene", (el) => new Island(el, { ...state, view: "open" }, {
  seed: 13,
  startTime: 10.8,
  stageHeight: (s) => (262 + 60) * s,
}), () => ({ ...shared(), size: state.size, layout: state.layout, mods: { ...state.mods } }));

const heroFx = initHeroFx({
  hero: document.querySelector(".hero"),
  getTheme: () => state.theme,
  getSignal: () => heroIsl && heroIsl.signal,
});

store.on(() => {
  heroFx.setTheme(state.theme);
  tint();
  syncControls();
  scenes.forEach(({ isl, follow }) => isl.set(follow()));
});
tint();
syncControls();

initShowcase(SITE.videos, store, (el, preset, opts) => new Island(el, { ...state, ...preset, mods: { ...preset.mods } }, opts), shared);

// Option-N toggles the demo island, like in Cove.
document.addEventListener("keydown", (e) => {
  if (e.altKey && !e.metaKey && !e.ctrlKey && e.code === "KeyN") {
    e.preventDefault();
    setState({ view: state.view === "open" ? "closed" : "open" });
  }
});

// Pause / play every animated scene.
const pauseBtn = document.getElementById("pause-all");
function syncPause() {
  const rm = reducedMotion.matches;
  const paused = isGlobalPaused();
  pauseBtn.setAttribute("aria-pressed", String(paused || rm));
  pauseBtn.disabled = rm;
  pauseBtn.querySelector("span").textContent = rm ? "Motion reduced" : paused ? "Play animation" : "Pause animation";
}
pauseBtn?.addEventListener("click", () => { setGlobalPaused(!isGlobalPaused()); syncPause(); heroFx.sync(); });
reducedMotion.addEventListener?.("change", syncPause);
if (pauseBtn) syncPause();

/* ------------------------------------------------------------------ */
/* Navigation                                                          */
/* ------------------------------------------------------------------ */

const navToggle = document.querySelector(".nav-toggle");
const nav = document.querySelector(".nav");
function setMenu(open) {
  nav.classList.toggle("menu-open", open);
  navToggle.setAttribute("aria-expanded", String(open));
}
navToggle?.addEventListener("click", () => setMenu(!nav.classList.contains("menu-open")));
document.querySelectorAll(".nav-links a").forEach((a) => a.addEventListener("click", () => setMenu(false)));
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && nav.classList.contains("menu-open")) { setMenu(false); navToggle.focus(); }
});

// Highlight the section in view.
const links = new Map([...document.querySelectorAll(".nav-links a")].map((a) => [a.getAttribute("href").slice(1), a]));
const spy = new IntersectionObserver((entries) => {
  entries.forEach((en) => {
    if (!en.isIntersecting) return;
    links.forEach((a) => a.removeAttribute("aria-current"));
    links.get(en.target.id)?.setAttribute("aria-current", "true");
  });
}, { rootMargin: "-45% 0px -50% 0px" });
links.forEach((_, id) => { const s = document.getElementById(id); if (s) spy.observe(s); });

/* ------------------------------------------------------------------ */
/* Copy buttons                                                        */
/* ------------------------------------------------------------------ */

document.querySelectorAll("[data-copy]").forEach((btn) => {
  btn.addEventListener("click", async () => {
    const src = document.querySelector(btn.dataset.copy);
    const text = src ? src.textContent.trim() : "";
    let ok = false;
    try {
      await navigator.clipboard.writeText(text);
      ok = true;
    } catch {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.setAttribute("readonly", "");
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      try { ok = document.execCommand("copy"); } catch { ok = false; }
      ta.remove();
    }
    btn.textContent = ok ? "Copied" : "Press ⌘C";
    btn.classList.toggle("ok", ok);
    const status = btn.closest(".note")?.querySelector(".copy-status");
    if (status) status.textContent = ok ? "Command copied to the clipboard." : "Copy failed. Select the command and press Command-C.";
    if (!ok && src) {
      const r = document.createRange();
      r.selectNodeContents(src);
      const sel = getSelection();
      sel.removeAllRanges();
      sel.addRange(r);
    }
    clearTimeout(btn._t);
    btn._t = setTimeout(() => { btn.textContent = "Copy"; btn.classList.remove("ok"); }, 2200);
  });
});

/* ------------------------------------------------------------------ */
/* Reveal on scroll                                                    */
/* ------------------------------------------------------------------ */

if (!reducedMotion.matches && "IntersectionObserver" in window) {
  const targets = document.querySelectorAll(".sec-head, .card, .mod, .how, .steps li, .flow li, .priv li, .keys > div, .note, .show");
  const io = new IntersectionObserver((entries) => {
    entries.forEach((en) => {
      if (en.isIntersecting) { en.target.classList.add("in"); io.unobserve(en.target); }
    });
  }, { rootMargin: "0px 0px -8% 0px" });
  targets.forEach((t) => { t.classList.add("reveal"); io.observe(t); });
}

export { store, demo };
