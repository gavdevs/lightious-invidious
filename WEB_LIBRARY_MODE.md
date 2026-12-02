# Spec — Library-only web UI (`lightious.web_library`)

Status: **draft for owner review** · Branch: `feat/web-library` · Base: `lightious` @ `4a3f75cc`

## Conclusion

Run this fork's normal Invidious web UI as a **library-only instance**: the signed-in
user's existing Lightious library (saved whole channels + explicitly saved videos) is the
only source of playable content. Home is a finite merged "recent releases" feed from those
channels, search is scoped to them, channel pages exist only for them, and every other
route that would expose unrestricted YouTube discovery or playback is hidden with 404.

No new library, no new account system, no second curation UI. `lightious.web_library` is a
new config flag on the existing fork; the library tables, profile, and `/lightious/*`
curation pages stay exactly as they are.

## Why

The phone client already works this way ("Focused"/"Library" modes over a curated
`lightious_channels` set). The web UI on the same instance is still ordinary Invidious:
trending, popular, unrestricted search, arbitrary channels, arbitrary `/watch` IDs. The
owner wants one curated library that governs both surfaces, with the familiar Invidious
templates instead of a phone-shaped UI.

## Current state (verified 2026-12-01)

| Piece | Where | State |
|---|---|---|
| Web UI | host `8282`, nginx → `invidious` container, upstream `quay.io/invidious/invidious` pinned by digest | ordinary Invidious + a versioned `handlers.js` (hide Shorts) and `quality=medium&local=true` forced on `/watch` |
| Lightious control plane | host `8283`, `localhost/lightious-invidious:892779c3`, `lightious.enabled: true`, `lockdown: true` | phone pairing + curation, no browser playback |
| Library storage | Postgres `invidious`, `lightious_*` tables | working; one profile per Invidious account |
| Reusable code | `src/invidious/lightious/channel_feed.cr`, `database/lightious.cr`, `routes/lightious_control.cr` | finite per-channel recent window, `channels_for_profile`, `playback_policy_for`, `item_for_video`, search-subset helpers |

Consequence: the standard templates and the watch/search/channel routes in this fork are
**unmodified from upstream** (the only template diff is the favicon/theme line), so the web
UI can be built from this branch without redesigning it.

## Config

```yaml
lightious:
  enabled: true
  lockdown: false          # required: the web UI must route normally
  web_library: true        # new flag, default false
  public_url: "https://invidious.chameleon-chimaera.ts.net"
```

Validation: `web_library: true` with `lightious.enabled: false` or `lockdown: true` is a
startup error (`exit 1`), not a silent no-op. The existing login-origin check applies
because `enabled` is on; the instance already accepts one Invidious account.

Library scope is the signed-in account's Lightious profile (`ensure_profile`), so the web
UI and the phone share one library by construction. Anonymous browser requests to gated
routes redirect to `/login?referer=…` (existing `redirect_to_login` behaviour).

## Behaviour matrix

Enabled, signed in:

| Route | Behaviour |
|---|---|
| `/` | **Library feed**: explicit saved videos, then merged newest-per-channel window from saved channels (`ChannelFeed.recent_window` with `profile.channel_feed_limit`, default 3, then `combine_recent`). Infinite Recent-style feed is gone; per-channel pages provide older items. |
| `/feed/subscriptions` | Renders the library feed (kept as a stable URL for bookmarks) or 302 → `/`. |
| `/feed/trending`, `/feed/popular`, `/hashtag/*` | 404 (no-store, plain "Not found.") |
| `/search` | Same search box and template; results **filtered** to library UCIDs: videos and channels kept only when `ucid ∈ library_channels`; playlists dropped. Empty-result state says results are limited to the library. |
| `/channel/:ucid`, `/c/:name` (+ videos, streams, playlists, community, about tabs) | Allowed only for library channels; otherwise 404. `c/:name` resolves to `ucid` first. |
| `/watch`, `/embed`, `/latest_version`, `/api/v1/videos/:id`, `/api/v1/comments/:id`, `/api/v1/captions/:id` | Allowed only when the video's canonical `ucid ∈ library_channels` **or** the video is explicitly saved in the library. Otherwise 404. |
| `/api/v1/channels/*` (non-library ucid) | 404 |
| `/api/v1/search`, `/api/v1/trending`, `/api/v1/popular`, `/api/v1/search/suggestions` | 404 (the web UI has its own scoped search path) |
| `/api/v1/auth/*`, `/feed/history`, `/feed/playlists`, `/playlist?list=` (Invidious playlists), `/subscription_manager`, preferences | Unchanged — these are the user's own data. |
| `/lightious/*` | Unchanged: the existing curation/editor pages (`/lightious/library`, `/lightious/channels/:ucid`, playlists, device pairing). Navbar gains a **Library** link. |
| `/vi/*`, `/ggpht/*`, `/sb/*`, `/videoplayback`, `/companion/*`, `/api/v1/stats` | Unchanged |

Video/channel authorization is decided from metadata the route already fetches — no extra
YouTube request is added to `/watch`. `/videoplayback` stays open because its URLs are
signed and only ever produced by allowed watch pages (stated limitation, not a claim).

Playback policy note: `listen_only` remains a phone-side policy. Web playback of a
`listen_only` channel currently plays video normally; enforcing audio-only in the browser is
out of scope unless the owner asks.

## Implementation shape

All new behaviour lives behind one module plus small hooks, preserving the fork's rule that
additions stay in `Invidious::Lightious::*` and `lightious_*` objects:

1. `src/invidious/lightious/web_library.cr` — `enabled?`, `profile_for(user)`,
   `channel_ids(profile)`, `allowed_video?(profile, ucid, video_id)`,
   `allowed_channel?(profile, ucid)`, `filter_search(profile, items)`.
2. `src/invidious/lightious/web_library_handler.cr` — Kemal handler, registered next to
   `LightiousLockdownHandler`: anonymous-login redirect, coarse 404s for the discovery
   routes above. Entity routes keep their checks at route level where identity is known.
3. `Routes::Feeds` — library feed branch for `/` and `/feed/subscriptions`;
   `views/feeds/library.ecr` derived from `subscriptions.ecr` (no RSS/manage links, adds a
   "Saved videos" section and an "Edit library" link).
4. `Routes::Search` — post-filter; `views/search.ecr` notice line.
5. `Routes::Channels`, `Routes::Watch`, `Routes::Embed`, `Routes::Videos`, playlist-video
   routes — allow only permitted entities.
6. `views/template.ecr` — navbar: show `Library`, hide Trending/Popular when the flag is on.
7. `config/config.example.yml` + README/LIGHTIOUS.md note.

Constraints: do not touch YouTube extraction, companion pairing/media code, the device API,
or the phone's lockdown behaviour. `lightious.enabled: true, lockdown: true` deployments
(the phone instance) must be byte-identical in behaviour.

## Acceptance

1. `crystal tool format --check`-clean, `crystal spec` green (new unit specs: allowed
   video/channel, explicit-video override, search filter, config validation matrix), and
   `crystal build -Dskip_videojs_download --error-on-warnings src/invidious.cr` succeeds.
2. Manual, on a rebuilt image:
   - signed-in `/` lists only recent uploads of the two saved channels + saved videos;
   - `/watch?v=<library video>` plays through companion; `?v=<other>` → 404;
   - `/channel/<library>` works, `/channel/<other>` → 404, `/feed/trending` → 404;
   - `/search?q=…` returns only library-channel results;
   - adding/removing a channel on `/lightious/library` changes `/` within one refresh;
   - phone (8283) pairs, syncs, and plays exactly as before against the same library.
3. Rollback is a compose image revert plus Down→Up; no schema change is introduced.

## Deployment (owner clicks)

Build the image on Isengard from this branch, tag `localhost/lightious-invidious:<sha>`,
switch the `invidious` service to it (keeping `invidious-frontend`, `invidious-db`,
`invidious-companion`), add the `lightious:` block above, set `modified_source_code_url` to
the fork commit, and regenerate the versioned `handlers.<hash>.js` from the built asset (the
nginx `sub_filter` rewrite otherwise serves the stale pinned file). Keep the previous
compose file as `compose.yaml.pre-web-library-<date>`.

## Risks

- Fork-surface creep: the handler is a second policy layer beside `LightiousLockdownHandler`;
  both must stay allowlist-shaped and covered by specs.
- Header/route drift: upstream adds routes; a new unrestricted route would be reachable
  because only a deny-list was updated. Mitigation: default-deny for `/api/v1/*` except an
  explicit allowlist (auth, own playlists, stats, allowed entities).
- The `handlers.js` version pin is a real deployment trap (stale Shorts hiding and asset
  mismatches) — regenerate, don't copy.
- Two processes now run `lightious.enabled: true` on one database; both must keep
  `check_tables` consistent with who owns schema/migrations (web instance keeps the jobs).

## Open for owner (defaults chosen, veto in one line)

| # | Question | Default taken |
|---|---|---|
| 1 | Curate in the existing `/lightious/library` pages or restyle the editor into standard Invidious templates? | Reuse `/lightious/library`; standard-skin editing is cosmetic, later. |
| 2 | Home feed window | Newest 3 per channel (profile `channel_feed_limit`), merged newest-first, no infinite scroll. |
| 3 | `listen_only` channels on web | Play normally; policy stays phone-only. |
| 4 | Keep Invidious subscriptions? | Untouched; discovery now comes from the Lightious library, not subscriptions. |
