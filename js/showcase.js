// Tabbed video showcase. Videos come from site-config.js; a missing file
// shows a "Video coming soon" scene built from the demo island.
import { reducedMotion } from "./island.js";

const PRESETS = {
  capsule: { view: "closed", capsule: "album-lyrics", mods: {} },
  open: { view: "open", size: "large", layout: "immersive", mods: {} },
  mods: { view: "open", size: "large", layout: "immersive", mods: { monitor: true, shelf: true, timer: true, calendar: true } },
};

async function exists(url, kind) {
  if (!url) return false;
  try {
    const r = await fetch(url, { method: "HEAD", cache: "no-store" });
    const type = r.headers.get("content-type") || "";
    return r.ok && (!kind || type.startsWith(kind) || type === "application/octet-stream");
  } catch {
    return false;
  }
}

export function initShowcase(videos, store, makeIsland, shared) {
  const tabsEl = document.querySelector('[data-fill="tabs"]');
  const panelsEl = document.querySelector('[data-fill="panels"]');
  if (!tabsEl || !panelsEl || !videos?.length) return;

  tabsEl.innerHTML = videos.map((v, i) => `
    <button type="button" role="tab" id="tab-${v.id}" aria-controls="panel-${v.id}" aria-selected="${i === 0}" tabindex="${i === 0 ? 0 : -1}">
      <span class="tab-n">${String(i + 1).padStart(2, "0")}</span><span>${v.tab}</span>
    </button>`).join("");

  panelsEl.innerHTML = videos.map((v, i) => `
    <div class="panel-v" role="tabpanel" id="panel-${v.id}" aria-labelledby="tab-${v.id}" tabindex="0" ${i === 0 ? "" : "hidden"}>
      <div class="slot" data-state="idle">
        <div class="slot-ph">
          <div class="ph-scene"></div>
          <div class="ph-tag"><b>Video coming soon</b><span>Meanwhile, here's the live mock-up.</span></div>
        </div>
      </div>
      <div class="slot-bar">
        <p class="cap">${v.caption}</p>
        <button type="button" class="btn-pause slot-pp" aria-pressed="false">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path class="i-pause" d="M6 4h4v16H6zM14 4h4v16h-4z"/><path class="i-play" d="M7 4v16l13-8z"/></svg>
          <span>Pause</span>
        </button>
      </div>
    </div>`).join("");

  const items = videos.map((v) => {
    const panel = document.getElementById(`panel-${v.id}`);
    return {
      v, panel,
      tab: document.getElementById(`tab-${v.id}`),
      slot: panel.querySelector(".slot"),
      btn: panel.querySelector(".slot-pp"),
      video: null,
      island: null,
      probed: false,
      userPaused: false,
    };
  });

  let active = 0;
  let inView = false;

  function syncButton(it) {
    const playing = it.video ? !it.video.paused : (it.island && !it.island.paused && !reducedMotion.matches);
    it.btn.setAttribute("aria-pressed", String(!playing));
    it.btn.querySelector("span").textContent = playing ? "Pause" : "Play";
    it.btn.setAttribute("aria-label", `${playing ? "Pause" : "Play"} the ${it.v.tab} ${it.video ? "video" : "preview"}`);
    // The preview doesn't animate with reduced motion; videos can still be played by hand.
    it.btn.disabled = !it.video && reducedMotion.matches;
  }

  function showPlaceholder(it) {
    it.slot.dataset.state = "placeholder";
    if (!it.island) {
      const host = it.slot.querySelector(".ph-scene");
      it.island = makeIsland(host, { ...PRESETS[it.v.id] || PRESETS.open, ...shared() }, {
        seed: 20 + items.indexOf(it), fitHeight: true, fitCurrent: true, maxScale: it.v.id === "capsule" ? 1.9 : 1.25,
      });
      store.on(() => it.island.set(shared()));
    }
    update();
  }

  async function probe(it) {
    if (it.probed) return;
    it.probed = true;
    it.slot.dataset.state = "loading";
    const [hasVideo, hasPoster] = await Promise.all([exists(it.v.file, "video"), exists(it.v.poster, "image")]);
    if (!hasVideo) { showPlaceholder(it); return; }
    const video = document.createElement("video");
    video.muted = true;
    video.loop = true;
    video.playsInline = true;
    video.setAttribute("playsinline", "");
    video.setAttribute("muted", "");
    video.preload = "metadata";
    if (hasPoster) video.poster = it.v.poster;
    video.setAttribute("aria-label", it.v.caption);
    video.addEventListener("error", () => { video.remove(); it.video = null; showPlaceholder(it); });
    video.addEventListener("loadeddata", () => { it.slot.dataset.state = "video"; });
    video.addEventListener("play", () => syncButton(it));
    video.addEventListener("pause", () => syncButton(it));
    video.src = it.v.file;
    it.slot.prepend(video);
    it.video = video;
    update();
  }

  function update() {
    items.forEach((it, i) => {
      const on = i === active && inView && !document.hidden;
      if (it.video) {
        if (on && !it.userPaused && !reducedMotion.matches) it.video.play().catch(() => syncButton(it));
        else it.video.pause();
      }
      if (it.island) {
        it.island.setEnabled(i === active);
        it.island.setPaused(it.userPaused);
      }
      syncButton(it);
    });
  }

  function select(i, focus) {
    active = i;
    items.forEach((it, j) => {
      const on = j === i;
      it.tab.setAttribute("aria-selected", String(on));
      it.tab.tabIndex = on ? 0 : -1;
      it.panel.hidden = !on;
    });
    if (focus) items[i].tab.focus();
    if (inView) probe(items[i]);
    update();
  }

  tabsEl.addEventListener("click", (e) => {
    const t = e.target.closest('[role="tab"]');
    if (t) select(items.findIndex((it) => it.tab === t), false);
  });
  tabsEl.addEventListener("keydown", (e) => {
    let j = null;
    const from = Math.max(0, items.findIndex((it) => it.btn === document.activeElement || it.btn.contains(document.activeElement)));
    const cur = from >= 0 ? from : active;
    if (e.key === "ArrowRight") j = (cur + 1) % items.length;
    else if (e.key === "ArrowLeft") j = (cur - 1 + items.length) % items.length;
    else if (e.key === "Home") j = 0;
    else if (e.key === "End") j = items.length - 1;
    if (j === null) return;
    e.preventDefault();
    select(j, true);
  });

  items.forEach((it) => {
    it.btn.addEventListener("click", () => {
      if (it.video) {
        if (it.video.paused) { it.userPaused = false; it.video.play().catch(() => {}); }
        else { it.userPaused = true; it.video.pause(); }
      } else if (it.island) {
        it.userPaused = !it.userPaused;
        it.island.setPaused(it.userPaused);
        syncButton(it);
      }
    });
  });

  const section = document.getElementById("showcase");
  new IntersectionObserver((entries) => {
    inView = entries[0].isIntersecting;
    if (inView) probe(items[active]);
    update();
  }, { rootMargin: "200px 0px" }).observe(section);
  document.addEventListener("visibilitychange", update);
  reducedMotion.addEventListener?.("change", update);
}
