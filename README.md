# Cove website

A one-page static site for Cove, the music island for the Mac notch. It's plain HTML, CSS and ES-module JavaScript, with no framework, no build step and no npm.

```
index.html        the page
404.html          not-found page
site-config.js    version, Coming soon switch, links, showcase videos
css/style.css     all styles
js/main.js        page logic: controls, page tint, nav, copy button, reveals
js/island.js      the mock island: fake audio signal, canvas visualizer
js/showcase.js    showcase tabs and video slots
js/hero-fx.js     hero light background and headline reveal
js/data.js        themes, backgrounds, styles, mods, demo track and lyrics
assets/           favicon, touch icon, app icon, 1200x630 social image
media/            showcase videos go here (see media/README.md)
robots.txt
cove-site-brief.md  the content brief (every claim on the page comes from it)
```

## Run it locally

ES modules don't load from `file://`, so serve the folder:

```sh
cd cove-site
python3 -m http.server 8080
```

Then open http://localhost:8080.

## Release day

Open `site-config.js`:

- Set `comingSoon: false`. That one line removes every "Coming soon" badge and note and shows the version instead. The Download buttons always point to `https://github.com/FFBahamut/Cove/releases/latest` (set in `links.releases`).
- Set `version` to the released version. It appears in the hero, the nav badge and the zip name in Install.

## Add the showcase videos

Put `capsule.mp4`, `open-island.mp4` and `mods.mp4` into `media/` and reload. You don't need to change any code. A missing file shows the live mock-up with a "Video coming soon" tag. `media/README.md` has the ffmpeg command (H.264, 1280 px wide, CRF 26, no audio, under 8 MB).

When a video is missing, the browser console shows a 404 for it (and for its optional poster). That's the site checking whether the file exists. It is expected and goes away once the file is there.

## Deploy

### GitHub Pages (how this site is hosted)

The site lives on the `gh-pages` branch of `FFBahamut/Cove` and is served at https://ffbahamut.github.io/Cove/ (Settings › Pages in the Cove repo: Deploy from a branch, `gh-pages`, `/ (root)`). The branch holds only these website files, not the app.

To update the site, commit in this folder (branch `gh-pages`) and run `git push`. Pages redeploys in about a minute.

`404.html` uses `/Cove/...` paths because of that address. If the site moves, update them.

### Cloudflare Pages

1. Go to Workers & Pages › Create › Pages, then either connect the repo or use "Upload assets" and drop this folder.
2. Leave the build command empty and set the output directory to `/` (or to the folder that holds `index.html`).
3. `404.html` is picked up automatically.

### After deploying

Social previews use absolute URLs, set to https://ffbahamut.github.io/Cove/. If the site moves, update canonical, og:url, og:image and twitter:image in index.html.

## Hero effects

`js/hero-fx.js` adds two effects:

- **Hero light:** a soft WebGL band in the selected theme's colours. It responds gently to the same generated signal that drives the demo island.
  - Renders into a small buffer: at most 560 px wide on desktop, 220 px on phones.
  - Runs up to 60 fps on desktop and 30 fps on screens 700 px or narrower.
  - Falls back to the static CSS glow on low-power devices (Data Saver, 2 GB RAM or less, or a small screen with 4 cores or fewer), or when WebGL isn't available.
- **Headline reveal:** the headline words rise out of a blur once, on load. It's a CSS animation; the JS only lines up the gradient across the words.

Both effects pause when the hero is off-screen or the tab is hidden. With Reduce Motion on, they show their finished still state. The demo's Pause animation button also stops the hero light.

The code is original. The idea came from the "aurora" background and split-text reveal patterns popularised by React Bits (reactbits.dev), but no React Bits code was used, so its license notice isn't required.

## Notes

- The demo uses simulated audio. Its track, artist, artwork and lyric lines are invented placeholders.
- Animations pause when they're off-screen or the tab is hidden. They also respect "Reduce motion", and the demo has a Pause animation button.
- To edit text, change `index.html`. To edit theme colours, change `js/data.js`. Check new claims against `cove-site-brief.md`.
