# Security policy

## Supported versions

Only the latest release gets fixes. Cove is a small project with one
maintainer, so older versions aren't patched.

## Reporting a vulnerability

**Please don't open a public issue for a security problem.**

Report it privately through GitHub instead:

1. Go to the repository's **Security** tab.
2. Click **Report a vulnerability**.
3. Describe the problem, how to reproduce it, and what an attacker could do
   with it.

Only the maintainer can see the report. You'll get an answer within 7 days.
Once a fix is released, you'll be credited in the changelog unless you'd
rather not be.

<!-- Maintainer: private reporting must be switched on for this to work:
     repository Settings › Code security › Private vulnerability reporting › Enable. -->

## What's in scope

- The Cove app and the mods in `Mods/`.
- The Now Playing reader in `Helpers/NowPlaying/`, which `/usr/bin/perl` loads.
- The update check, which downloads a feed and a zip over HTTPS and checks
  the zip's SHA-256 (it's only present in builds made with
  `COVE_UPDATE_FEED_URL`).
- The build and release scripts.

Gatekeeper warnings about the app not being notarized are expected (see the
README's Install section) and aren't a vulnerability.
