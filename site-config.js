// Cove site settings. This is the only file you need to edit for releases and videos.

export const SITE = {
  // First release published? Set comingSoon to false (one line) and the
  // version badge, Download button and install steps switch to "released".
  comingSoon: false,

  // Version label shown in the badge and the install steps once comingSoon is false.
  version: "2.3.9",

  links: {
    repo: "https://github.com/FFBahamut/Cove",
    releases: "https://github.com/FFBahamut/Cove/releases/latest",
    issues: "https://github.com/FFBahamut/Cove/issues",
    license: "https://github.com/FFBahamut/Cove/blob/main/LICENSE",
  },

  // Showcase videos. Drop the files into media/ with these names.
  // A missing file shows the "Video coming soon" scene instead.
  // poster is optional (a still frame shown before the video plays).
  videos: [
    {
      id: "capsule",
      tab: "Capsule",
      file: "media/capsule.mp4",
      poster: "media/capsule.jpg",
      caption: "The closed capsule sits beside the notch: cover art on one side, a live visualizer on the other.",
    },
    {
      id: "open",
      tab: "Open island",
      file: "media/open-island.mp4",
      poster: "media/open-island.jpg",
      caption: "Hover or press Option-N and the island opens: big cover art, synced lyrics and the visualizer together.",
    },
    {
      id: "mods",
      tab: "Mods",
      file: "media/mods.mp4",
      poster: "media/mods.jpg",
      caption: "Optional mods add CPU and memory rings, a drop shelf, alerts, timers and your next calendar event.",
    },
  ],
};
