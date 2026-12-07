# Showcase videos

The Showcase section has three tabs. Each one looks for a video here:

| Tab | Video | Poster (optional) |
| --- | --- | --- |
| 01 Capsule | `capsule.mp4` | `capsule.jpg` |
| 02 Open island | `open-island.mp4` | `open-island.jpg` |
| 03 Mods | `mods.mp4` | `mods.jpg` |

Drop a file in with the exact name and reload. No code changes. If a file is missing,
that tab shows the live mock-up with a "Video coming soon" tag.
Names, posters and captions live in `../site-config.js`.

## Spec

H.264 MP4, 1280 px wide, CRF 26, no audio track, under 8 MB each. Keep clips short (10–20 s) and loopable.

```sh
ffmpeg -i in.mov -vf scale=1280:-2 -c:v libx264 -crf 26 -preset slow -pix_fmt yuv420p -an -movflags +faststart capsule.mp4
```

Still over 8 MB? Raise `-crf` to 28, or trim the clip with `-t 15`.

Poster frame (optional, from the first second):

```sh
ffmpeg -ss 1 -i capsule.mp4 -frames:v 1 -vf scale=1280:-2 -q:v 4 capsule.jpg
```

Tips: record at Retina size with the menu bar visible, use the demo track or a royalty-free one,
and hide personal notifications, calendar events and file names before recording.
