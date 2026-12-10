# KodaCloud

An iKoda fork that keeps its native iPhone interface and adds SoundCloud alongside YouTube Music. Upstream: https://github.com/Ivorisnoob/iKoda. GPL-3.0.

## Connect

Open Settings → Music Sources → SoundCloud → Connect SoundCloud. Sign in yourself on SoundCloud's website, then tap Done. The session is validated against `/me` and saved in this device's Keychain. Likes and unlikes on SoundCloud songs use the connected SoundCloud account; YouTube songs keep using the existing YouTube integration. Sessions and pending changes are separated by Koda profile.

Alternatively enter a public SoundCloud profile URL and sync without signing in. This imports public Likes but cannot write account changes. Sync brings in a complete snapshot, keeps unsent changes from being undone, and displays any difference between SoundCloud's reported count and the tracks its API returns. Open Library → SoundCloud Likes, or the normal mixed Liked Songs list.

## Search and playback

Search offers All, YouTube Music, SoundCloud and Your Library scopes. SoundCloud results retain upload IDs, titles, artists, cover art and share links. Streaming prefers the highest-bitrate full supported rendition; Data Saver chooses a lighter rendition. Original artwork is requested first, then a 500-pixel fallback.

SoundCloud audio stays on the existing AVQueuePlayer pipeline, including Lock Screen, Control Center and normal system Now Playing behavior. HLS never goes through the progressive download cache. If SoundCloud cannot provide a full stream, YouTube fallback requires a matching artist, title, version and duration; it does not silently choose a different recording. Fallback audio does not replace the SoundCloud upload's identity or artwork.

## Limits and validation

YouTube Likes sync reads the complete `VLLM` Liked Music auto-playlist, including legacy and modern continuations. `FEmusic_liked_videos` is saved library songs, which can remain saved after an Unlike; it must not be used as the account's Likes snapshot.

YouTube Music profile settings show pending account changes and sync failures. Rejected or unconfirmed Like/Unlike writes remain queued until an account snapshot confirms them; a stale account read does not silently re-like a song when the old settling period expires. Rows YouTube explicitly marks unliked are excluded from Likes, even while the row remains on its Likes page.

Published iPhone builds appear in the [KodaCloud SideStore source](https://raw.githubusercontent.com/hydraedits/KodaCloud/sidestore/source.json). See [SideStore updates](docs/sidestore.md) for setup and publication. Adding the source uses no App ID; update over the existing app with the same Apple Account and unchanged bundle identities. Signing refresh and installing a new published version are separate actions.

- Authentication uses SoundCloud's website session and undocumented web API. It can require reconnecting when SoundCloud changes or expires the session. No Artist Pro developer app is embedded; no token is sent to Cloudflare or this repository.
- This does not unlock Go+ tracks or manufacture lossless audio. Available quality depends on the account and provider.
- SoundCloud downloads, offline caching and radio are not included; the existing YouTube versions remain available.
- Full CarPlay browsing is not implemented or verified.
- Native sign-in, account writes and playback on a real iPhone need a signed-in device test. Fixture tests do not establish live account compatibility.

Run `cd KodaCore && swift test`. The GitHub build also compiles the native iOS app and produces an unsigned IPA for Sideloadly, SideStore or AltStore.

The browser-session approach was checked against SoundCloud's web API behavior and the public SoundClear client's protocol documentation (https://github.com/gaboxdev/soundcloudapp); no SoundClear implementation is included. CI's optional `KODACLOUD_LIVE=1` test makes read-only requests for the approved public sample to validate search, full HLS duration and original artwork. It never signs in or changes an account.
