# Version check (planned for 0.8.x or 0.9.x, after the modularization)

**Status: plan, nothing built.** Decided on 2026-11-05: it goes in after the modularization (`0.8.x-modularizacion.md`), as its own small module, `cl_update.lua`. It is not built before the rework because that session is the only one that touches `CarLine.lua`, and no functions are added during a stage.

## What it does

- On load, one request to `https://api.github.com/repos/Brollix/ac-carline/releases/latest` with `web.get(url, callback)` (CSP Lua SDK; HTTPS works, at most 2 requests at a time).
- Compares `tag_name` (`v0.8.0`) with the `VERSION` in `manifest.ini` (`appVersion()` already reads it).
- Repeats at most once every 24 hours. The time of the last check is stored with the other settings.
- If a newer version exists: one small line in the **CarLine HUD** window (`New version available: v0.8.0`) and, in the **About** tab, the new version and the link to the release page. The link is shown as text with a **Copy** button (same as the Discord name), because opening a browser from a CSP app is not something to rely on.

## Rules

- It must never get in the way: no internet, a GitHub rate limit or a parse error means nothing is shown and nothing is logged as an error (one `info` line in `carline.log` is enough).
- It sends nothing about the user: a plain GET, no body, no id.
- A switch in the closed **Diagnostics** section turns it off (`S.versionCheck`, on by default).
- Versions are compared as numbers (`0.10.0` is newer than `0.9.0`), not as text.
- It only knows what is published on GitHub. A tester who gets a build by hand (zip from Discord) is told about the published release, not about unpublished builds.

## Where it fits

- New module `cl_update.lua` on layer L1 (no dependency on drawing or learning), called from `update()` once and from the HUD and About tab only to read `St.update`.
- Needs the shared state `St` from stage 1 of the modularization, so it is built after the rework, not during it.
- Tested in the smoke with a fake `web.get` (newer version, same version, error, garbage JSON) and, in the game, with a build whose `manifest.ini` says an older version.

## Not in this piece

Sending data to a server (shared learned lines, anonymous telemetry) is a separate idea. It would need a server of our own and the local database of `0.8.x-base-de-datos.md` first.
