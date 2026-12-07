// Demo data: themes, backgrounds, mods and the invented demo track.
// Everything here is original placeholder content, not a real song or artist.

/** Colour themes (8). stops: visualizer gradient; accent/ink: page tint. */
export const THEMES = [
  { id: "aurora", name: "Aurora", stops: ["#2ef2b0", "#36c9f5", "#8f6bff"], accent: "#3fe0c0", ink: "#04140f" },
  { id: "sunset", name: "Sunset", stops: ["#ffb054", "#ff5e7e", "#9b4dff"], accent: "#ff7a6b", ink: "#1a0806" },
  { id: "neon", name: "Neon", stops: ["#ff3df2", "#8a5bff", "#20e6ff"], accent: "#e25cff", ink: "#16041a" },
  { id: "ocean", name: "Ocean", stops: ["#1f6bff", "#22b8ff", "#5ff5e6"], accent: "#3aa6ff", ink: "#03101f" },
  { id: "ember", name: "Ember", stops: ["#ff3b2f", "#ff8a1f", "#ffd34a"], accent: "#ff8a3a", ink: "#1a0a02" },
  { id: "prism", name: "Prism", stops: ["#ff5470", "#ffc94a", "#4ef08a", "#3fb4ff", "#a56bff"], accent: "#8f8cff", ink: "#0a0a1a" },
  { id: "mono", name: "Mono", stops: ["#f4f5f7", "#b9bdc6", "#7d828d"], accent: "#e6e8ec", ink: "#0b0c0e" },
  { id: "album", name: "Album Art", stops: ["#ff8c5a", "#ff4f8b", "#6a5cff"], accent: "#ff6f86", ink: "#1a0610", fromArtwork: true },
];

/** Island backgrounds (7). css: the island fill. */
export const BACKGROUNDS = [
  { id: "midnight", name: "Midnight", swatch: "linear-gradient(160deg,#111a33,#03050b)" },
  { id: "glass", name: "Glass", swatch: "linear-gradient(160deg,rgba(255,255,255,.35),rgba(255,255,255,.08))" },
  { id: "metallic", name: "Metallic", swatch: "linear-gradient(160deg,#6b707b,#2a2d33 50%,#4a4f58)" },
  { id: "chrome", name: "Chrome", swatch: "linear-gradient(180deg,#d9dde3,#5b6069 45%,#1d2025 55%,#8d939c)" },
  { id: "graphite", name: "Graphite", swatch: "linear-gradient(160deg,#2e3035,#1b1c1f)" },
  { id: "aurora", name: "Aurora", swatch: "radial-gradient(circle at 25% 30%,#2ef2b0,transparent 55%),radial-gradient(circle at 80% 70%,#8f6bff,transparent 55%),#0b1020" },
  { id: "album", name: "Album", swatch: "linear-gradient(160deg,#7a2f4a,#2a1238)" },
];

/** Capsule modes (4). */
export const CAPSULE_MODES = [
  { id: "album-viz", name: "Album + Visualizer" },
  { id: "viz", name: "Visualizer" },
  { id: "lyrics", name: "Lyrics" },
  { id: "album-lyrics", name: "Album + Lyrics" },
];

/** Visualizer styles (4). */
export const STYLES = [
  { id: "bars", name: "Bars" },
  { id: "mirror", name: "Mirror" },
  { id: "wave", name: "Wave" },
  { id: "led", name: "LED Meter" },
];

/** Mods (5). */
export const MODS = [
  { id: "monitor", name: "Monitor", blurb: "CPU and memory rings beside the player, with a popover of the busiest processes." },
  { id: "shelf", name: "Shelf", blurb: "A drag-and-drop tray for files, links and text, right in the island." },
  { id: "alerts", name: "Alerts", blurb: "Banners for volume, brightness, charger and headphones." },
  { id: "timer", name: "Timer", blurb: "Countdowns with an island chip and a banner when time is up." },
  { id: "calendar", name: "Calendar", blurb: "Your next event as a chip, with its join link." },
];

/** The invented demo track. */
export const TRACK = {
  title: "Harbour Lights (Demo)",
  artist: "The Placeholders",
  source: "Demo player",
  duration: 192,
  startAt: 64,
  // Artwork palette (used by the CSS-gradient cover, Album Art theme and Album background).
  art: ["#ff8c5a", "#ff4f8b", "#6a5cff"],
};

/** Original placeholder lyric lines. t = start (s) inside the demo loop. */
export const LYRICS = [
  { t: 0.0, text: "Streetlights hum a quiet tune" },
  { t: 3.6, text: "The notch lights up, the room turns blue" },
  { t: 7.2, text: "Every beat a little glow" },
  { t: 10.8, text: "Words arrive right on the note" },
  { t: 14.4, text: "Hold the line, then let it go" },
  { t: 18.0, text: "Back to calm, the island sleeps" },
];
export const LOOP = 24; // seconds; 21.6-24 is an interlude (dots)

/** Invented rows for the Monitor popover (not real apps). */
export const PROCESSES = [
  { name: "Browser helper", base: 14 },
  { name: "Photo editor", base: 9 },
  { name: "Cove", base: 2 },
];
