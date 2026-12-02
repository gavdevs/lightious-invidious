# Lightious server architecture

Lightious is a focused Light Phone III video and audio experience built on an
Invidious server fork. Invidious remains responsible for account signup,
signin, subscriptions, search, and YouTube extraction. The Lightious additions
are deliberately isolated so the fork can continue to merge upstream changes.

The browser is a control plane. It can search, curate, configure, and send
items to paired phones, but it never embeds or plays media. Playback happens
only in the Kotlin Lightious client.

The Lightious companion control plane and Invidious Companion are separate
components. The former pairs phones and curates their libraries; the latter is
the private YouTube-facing service that resolves playable streams and PO
tokens. Development Compose requires two independent secrets and fails closed
when either is missing:

- `INVIDIOUS_COMPANION_KEY` is the same dedicated, exactly 16-character
  alphanumeric key supplied to Invidious and Invidious Companion.
- `LIGHTIOUS_HMAC_KEY` is a strong random key used by Invidious for signed
  sessions, CSRF tokens, pairing state, and Lightious media capabilities.

Generate local-only values in the ignored `.env` file before starting Compose:

```sh
umask 077
printf 'INVIDIOUS_COMPANION_KEY=%s\nLIGHTIOUS_HMAC_KEY=%s\n' \
  "$(openssl rand -hex 8)" "$(openssl rand -hex 32)" > .env
```

Do not commit or reuse those values in another environment. Development
Compose defaults both Invidious and Companion to the `1.1.1.1` resolver because
both make YouTube requests and the current tailnet DNS policy blocks
`www.youtube.com`; set `INVIDIOUS_COMPANION_DNS` to override that
development-only choice.

The companion has two primary destinations. `/lightious` is Home and contains
phone-wide mode and pairing settings. `/lightious/library` is the canonical
library editor: it searches without playback and manages selected videos,
whole-channel access, playback policy, and links to Lightious playlists. The
legacy `/lightious/search` URL redirects to the library and preserves its query
string. Playlists contain videos, never channel permissions, and may hold a
video without putting it in the phone's main Videos list. Playlist and channel
detail pages provide scoped search and selection without exposing a web player.

## Product modes

New profiles start in **Focused** mode. The companion offers two curated
experiences; the former unrestricted Explore mode is migrated to Library.

- **Focused** shows a finite channel feed, newest release first, alongside
  explicitly saved videos and playlists. Each saved channel contributes its
  newest three eligible uploads/replays by default (configurable from one to
  five). Channel archives and channel search are unavailable on the phone.
- **Library** retains browsing and search within saved whole channels, alongside
  saved videos and playlists. Neither mode exposes unrestricted discovery.

The phone can hide videos manually marked watched from the Focused feed. The
server chooses the recent release window first, and the phone filters explicit
local completion afterwards, so older uploads never move in to replace watched
ones. Old account history is not treated as explicit completion. The companion
can disable hiding watched videos. These settings are revisioned with the
profile and included in device sync as `channelFeedLimit` and `hideWatched`.

The feed uses only the first uploads/streams source pages; it does not crawl the
archive to fill gaps. Release dates use upstream metadata, which can be
approximate; equal relative-date groups keep their source's newest-first order.
For age-gated channel fallbacks, playlist metadata cannot identify Shorts, so
each candidate from the bounded head is resolved against real video metadata
before it may occupy a release-window slot; confirmed Shorts are quarantined
and skipped rather than consuming a window slot. Missing metadata makes that
channel retryable instead of inventing dates. Live broadcasts, upcoming
premieres, Shorts, and known quarantined IDs never occupy a window slot or
fill one after selection. Channel metadata is cached for up to five minutes,
with a maximum of 256 channels and 60 entries per channel. At most two channels
are fetched concurrently for a feed request. A 60-second collection deadline
returns successful channels and identifies failed or unfinished channels in
`failedChannelIds`, so a partial failure is never presented as an empty library.

Lightious has a hard no-Shorts rule in both modes. Shorts are removed from
companion and phone search, channel views, feeds, playlists, libraries, and
playable device API results. Explicit `/shorts/` links are rejected, and a
video positively identified as a Short during metadata or playback resolution
is quarantined instead of returned. Sync may include its ID only in the
non-display `blockedVideoIds` purge list so a phone can delete stale local
history, cache, or downloads.

Every curated video has one of two playback policies:

- `listen_only`: the client may resolve and play audio, but must not construct
  a video playback source.
- `watch_and_listen`: the client may offer both actions.

An explicitly selected video grants access only to that video. An explicitly
selected channel contributes recent releases in Focused and permits paginated
browsing in Library, subject to its default playback policy; an exact-video policy overrides the channel
default. The client verifies each video's canonical channel ID before exposing
playback. Adding an individual video never creates channel access or makes its
author appear in the Channels list.

Lightious playlists are private companion collections of videos. Playlist-only
membership grants that exact video to the phone while keeping it out of the
main Videos list; adding the same video to the library later only changes its
visibility. Removing a visible library video preserves any playlist
memberships, and removing its last playlist membership cleans up the hidden
record. Videos, explicit channels, and playlists are three independent
organizations.

## Authentication boundary

The managed service uses the existing Invidious account system. Browser routes
under `/lightious` use the normal Invidious SID cookie and CSRF protection. The
fork does not create another password, recovery, or human account system.

When Lightious is enabled, every local Invidious login POST uses the Lightious
origin check and bounded in-process attempt limits, regardless of its return
page or the lockdown setting. After same-origin validation, IP and global
capacity is reserved before a POST does challenge or password work, so
successful registrations are bounded; the account-specific bucket records only
a human-verified credential failure.
Set `lightious.public_url` in every non-local deployment so browser login can
require its exact origin. Leaving that URL empty permits the compatibility path
only when the request Host is `localhost`, `127.0.0.1`, or `::1`.

Public deployments must configure Cloudflare Turnstile or leave Invidious's
built-in CAPTCHA enabled. `captcha_enabled: false` without Turnstile is a
localhost-only development mode, not a supported public configuration.

The phone never receives the Invidious SID, password, or API token. It receives
an independently revocable Lightious device credential that identifies one
device associated with the authenticated Invidious user.

Custom upstream Invidious instances are a separate provider adapter. They must
not be used as identity for the managed service, and callback-provided usernames
must not be trusted as authenticated identity.

## Pairing

Pairing follows the constrained-device shape of OAuth device authorization,
without making the Lightious credential an OAuth token:

1. The phone generates a 256-bit device credential and sends only its SHA-256
   hash when creating a pairing request.
2. The server returns a high-entropy polling secret and a short, unambiguous,
   12-character user code with a ten-minute expiry.
3. The phone displays the code and the `/lightious/pair` address.
4. The signed-in user enters the code in the companion page and approves the
   named device.
5. The phone polls with the pairing secret, displays the approved account, and
   confirms the association.
6. The server atomically creates the device using the previously supplied
   credential hash. The plaintext device credential never crosses the network.

Pairing codes are single-use, short-lived, and stored only as keyed hashes.
Device credentials are random opaque bearer tokens stored only as hashes and
can be revoked per device from the companion page. Production deployments must
also rate-limit pairing creation and code-preview requests at the trusted
reverse proxy. The application applies bounded in-process pairing limits as a
final line of defense; a forwarded client-address header is used only when the
operator explicitly configures one that a trusted proxy always overwrites.

## Current device API

The first vertical slice is revisioned and intentionally small:

- `POST /api/lightious/v1/pairings` accepts a phone-generated device-credential
  digest and returns a pairing ID, polling secret, user code, verification URL,
  and expiry.
- `GET /api/lightious/v1/pairings/:id` uses the polling secret to report
  `pending`, `claimed`, `consumed`, or `expired` without exposing account
  credentials.
- `POST /api/lightious/v1/pairings/:id/activate` atomically installs the
  pre-committed device digest after browser approval and is safe to retry after
  a lost response.
- `GET /api/lightious/v1/sync` accepts only the opaque Lightious device bearer
  and returns the mode, profile revision, masked account label, explicit video
  policies, whole-channel permissions, and Lightious playlist membership.
  Top-level `items` contains only the main Videos library; each playlist embeds
  all of its items, including playlist-only videos. `blockedVideoIds` is a
  non-display list of quarantined Shorts that clients must purge locally.
- `GET /api/lightious/v1/channel-feed` accepts the device bearer and returns
  `{videos, failedChannelIds}` for saved channels. Videos include `published`
  epoch seconds and `authorId`; there is no continuation. The fixed per-channel
  window is selected before any explicit watched filtering on the phone.
- `GET /api/lightious/v1/search`, `/popular`, `/feed`, and `/history` retain
  device authentication but return 403. Unrestricted phone discovery and the
  account-wide watched list are no longer offered.
- `GET /api/lightious/v1/channels/:ucid/videos` is device-gated and available
  only in Library mode for a saved whole channel. Each page combines up to 30
  entries from each uploads/streams source, removes Shorts and duplicates, and
  orders newest first. Signed continuations are bound to the device/channel.
- `GET /api/lightious/v1/channels/:ucid/search` is also Library-only for saved
  channels. It accepts a bounded query/page, searches the full catalog, and
  removes Shorts, blocked IDs, and wrong-channel results.
- `GET /api/lightious/v1/videos/:id` is device-gated and returns playback
  metadata only when a saved exact video or whole channel grants access in
  either mode. Exact-video policy overrides the channel default. Recommended
  videos are omitted in both modes.
- `POST /api/lightious/v1/history/:id` optionally syncs explicit watched state
  to the paired account after checking the video's current curated grant.
  The client tracks manual completion locally even when account sync is off.
- `GET /api/lightious/v1/media` accepts only a short-lived signed media
  capability minted by the metadata endpoint. The capability is scoped to one
  device, video, canonical channel, stream type, source, and expiry. Each range
  request rechecks device revocation and current curated policy. This URL-based
  capability is required because detached LightAudio playback cannot attach an
  authorization header; the long-lived device bearer is never placed in a URL.

All device responses use `Cache-Control: no-store`. Browser mutations use the
normal Invidious SID plus a signed CSRF scope; the device API never accepts an
Invidious SID or API token as a Lightious credential. Lightious API and media
responses do not opt into wildcard CORS.

## Public-instance lockdown

When Lightious is enabled, `lightious.lockdown` defaults to `true`. The
application then fails closed before normal Invidious routing: generic browser,
watch, embed, search, manifest, `/videoplayback`, and `/api/v1/*` endpoints are
hidden, including authenticated Invidious token APIs. The narrow public
allowlist contains the exact companion and login routes, pairing bootstrap,
required static and thumbnail assets, and `/api/v1/stats` for health checks.
All other Lightious device routes require an active device bearer tied through
its profile to an existing Invidious user. The media route requires its signed
capability and rechecks that same association.

Keep equivalent reverse-proxy restrictions and rate limits as defense in
depth; they are no longer the only barrier preventing direct generic
Invidious-route use. Set `lightious.lockdown: false` only for an intentional
combined Lightious and ordinary Invidious deployment.

## Library-only web UI

`lightious.web_library: true` runs the ordinary Invidious browser UI over the
signed-in account's Lightious library instead of over YouTube discovery. It is
valid only with `lightious.enabled: true` and `lightious.lockdown: false`; any
other combination is a startup error.

Library scope is the account's Lightious profile, so the web UI and a paired
phone share one library by construction. Home is a fixed recent-release window
per saved channel plus the explicitly saved videos; search, channel pages, and
playback are limited to saved channels and saved videos, and every other
entity or discovery route is a 404. Anonymous browser requests to those routes
redirect to `/login`.

`/api/v1/*` fails closed: only the account's own data (`/api/v1/auth/*`, its
Invidious playlists), `/api/v1/stats`, and video/channel entity routes that
check the library grant are reachable. Video authorization reuses metadata the
route already fetched or the cached video row, so no route adds a YouTube
request to decide access. `/videoplayback` stays open because its URLs are
signed and only produced by allowed watch pages.

The lockdown handler and this mode are mutually exclusive by configuration, so
a `lockdown: true` deployment (the phone instance) is unaffected.

## Fork surface

Keep additions in these namespaces and tables:

- Browser Home and phone settings: `/lightious`
- Canonical focused-library editor: `/lightious/library`
- Private video-playlist index and editors: `/lightious/playlists` and
  `/lightious/playlists/:id`
- Companion-only channel browser: `/lightious/channels/:ucid`
- Compatibility search redirect: `/lightious/search`
- Device API: `/api/lightious/v1/*`
- Crystal modules: `Invidious::Lightious::*`
- Database objects: `lightious_*`

Do not modify Invidious's YouTube extraction or playback-selection internals
for companion behavior. A single early lockdown handler owns the public-route
boundary; the Lightious API delegates extraction only after device and mode
authorization. The production reverse proxy should mirror this allowlist.

## Provider model

The first provider is the managed Invidious instance in this fork. A later
custom provider may point at another HTTPS Invidious instance, but it requires
strict outbound-address validation, DNS rebinding defenses, timeouts, response
limits, and an explicit policy for private-network instances in self-hosted
deployments.

Media metadata never returns a generic local proxy URL or the long-lived device
bearer. Progressive audio, video-only, and muxed sources are wrapped in signed
Lightious capability URLs and proxied by the managed instance. HLS, DASH,
livestream, captions, and storyboard proxy playback are intentionally omitted
from this secured first slice; the client must treat an empty compatible-format
list as unsupported and may refetch metadata after a source expires.

## Initial delivery slices

1. Pairing tables, device credential authentication, companion pairing page,
   and device pairing API. **Implemented in the first vertical slice.**
2. Companion mode setting plus revisioned device sync. **Implemented.**
3. Explicit-video library with `listen_only` and `watch_and_listen` policy.
   **Implemented and enforced in both server and Kotlin client.**
4. Companion-only video/channel search, bulk playback policy, independent
   playlist destinations, playlist search, and channel browsing across uploads,
   livestreams, and channel-local search. Shorts are explicitly excluded.
   **Implemented; the companion never links to a player.**
5. Focused finite channel feed and Library browsing, with saved Videos and
   Playlists in both modes. Manual watched completion, quiet playback endings,
   and position-preserving Watch/Listen handoff are implemented in the client.
   The server provides configurable recent windows and curated access in both modes.
6. Optional custom-instance provider.

The Kotlin client remains a clean Light SDK application. This server-side fork
does not change that client into an Invidious, Clipious, or Materialious wrapper.
