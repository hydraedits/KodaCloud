# KodaCloud

An iKoda fork that keeps its native iPhone interface and adds SoundCloud alongside YouTube Music. Upstream: https://github.com/Ivorisnoob/iKoda. GPL-3.0.

## Connect

Open Settings → Music Sources to manage both YouTube Music and SoundCloud for the current profile. Both provider screens share a compact sync confirmation with the time and date; SoundCloud keeps account controls, Likes count and meaningful sync notices without explanatory paragraphs or a Playback section. The same controls are available from Edit Profile; Mac Settings has a Music Sources pane.

For YouTube Music, connect through Google's own sign-in page and choose the account/channel that owns your Likes and playlists. The Channel row opens the channel picker only when multiple available channels are returned. With one channel, it just shows the connected channel. To use a different Google account, sign out and connect again. A different channel opens its own Koda profile, retaining the previous channel's library and queued changes. The selected channel persists across relaunches. YouTube Playlists is available in the provider settings and Library, with refresh and accurate empty/error feedback. Sync Library Now shows progress immediately and a success message when the full library refresh completes. The success line includes the sync time and date, which survive relaunch; failures keep the previous time, and unconfirmed account changes stay visible. An empty Albums library does not block Likes, playlists or artists from refreshing; unreadable library responses keep the existing library intact.

For SoundCloud, choose Connect SoundCloud and sign in yourself on SoundCloud's website. The window closes after account validation and saving the session in this device's Keychain; Likes import continues in the background. A failed connection shows the reason and offers Try Again. Likes and unlikes stay with their provider and selected profile.

Alternatively enter a public SoundCloud profile URL and sync without signing in. This imports public Likes but cannot write account changes. Sync brings in a complete snapshot, keeps unsent changes from being undone, and displays any difference between SoundCloud's reported count and the tracks its API returns. Open Library → Liked Songs and choose All, YouTube Music or SoundCloud. Counts, search, Play and Shuffle follow the chosen source; changing the filter leaves saved Likes unchanged. SoundCloud settings opens this same page with SoundCloud selected. On iPhone, source and playback controls hide while selecting songs.

SoundCloud Likes refresh automatically at launch, when you return to the app, and when you open Library or Liked Songs. Automatic checks have a 30-second cooldown between attempts. Pull down in Library or Liked Songs for an immediate refresh, including during that cooldown. This checks on those actions rather than continuously polling or running while the app is in the background. Likes changed inside KodaCloud still send immediately.

An expired session gets one automatic recovery attempt through SoundCloud's saved website session. A replacement is accepted only after SoundCloud validates the same account, and concurrent expired requests share the renewal. If the website can no longer renew it, reconnect manually. Browser verification and HTTP errors remain distinct from session expiry; saved Likes and pending changes remain intact.

When a pending Like is already reflected in a complete SoundCloud read, sync clears that pending change without sending it again indefinitely. Failed writes retain their reason (including an HTTP status where available) alongside the pending count. The client supports the website's alternate Like route when the legacy route is unavailable; actual account compatibility still needs on-device verification. Edits and manual sync send account changes sequentially, and newer edits made during a read remain pending.

SoundCloud's Like timestamp can distinguish a new Like made there after an Unlike sent from KodaCloud. That later Like takes precedence over the older write's settling protection; an older or unknown timestamp does not silently undo the local action. Pending local changes still take priority until confirmed. Server timestamp availability/precision and device clock differences can affect this comparison and need on-device validation.

## Search and playback

Search opens with the field immediately visible, artist category cards below, and no top voice button. Tapping the field shows All, YouTube, SoundCloud and Library in a native glass segmented selector with an accent-colored selection, plus Recently Searched. Submitting replaces the source pills with scrollable result categories; tap the field again to change sources. All results show YouTube before SoundCloud, with a chevron for more SoundCloud results and no duplicate provider heading in a single source; SoundCloud supports song search, and Library searches locally as you type. Unsupported categories reset when switching sources, and online providers load independently with separate retry/empty states. SoundCloud results retain upload IDs, titles, artists, cover art and share links. Streaming prefers the highest-bitrate full supported rendition; Data Saver chooses a lighter rendition. Original artwork is requested first, then a 500-pixel fallback.

SoundCloud audio stays on the existing AVQueuePlayer pipeline, including Lock Screen, Control Center and normal system Now Playing behavior. HLS never goes through the progressive download cache. If SoundCloud cannot provide a full stream, YouTube fallback requires a matching artist, title, version and duration; it does not silently choose a different recording. Fallback audio does not replace the SoundCloud upload's identity or artwork.

## Library

Library uses an Apple Music-style category list above Recently Added. Tap Edit to show, hide and reorder categories in place. Choices are saved per profile and included in backups. Playlists contains local, saved and connected YouTube playlists, plus New Playlist. Category pages keep their own sort order; View Options groups the available sorting and selection controls. Liked Songs retains its All / YouTube Music / SoundCloud filter.

On iPhone, swipe right on a song in a vertical list for Play Next or Add to Queue, and left for Like or Add to Playlist. Liked Songs, Downloads, local playlists and History offer the relevant removal action. Tap a revealed action to confirm; full swipes do not perform changes. Swipes pause during selection/reordering. Profile, Listening Stats and artist listening rows offer the same actions, including named accessibility actions. Filtering a local playlist keeps its Remove from Playlist action. Horizontal song shelves retain sideways browsing and their menus; Show All opens the swipe-enabled list. Song menus remain available without swiping.

Now Playing opens Lyrics and Queue with the same timing and coordinated upward movement and fading song details, heart and panel content. Repeated taps reverse the animation immediately; moving queue rows stay inactive until it settles. Tap the compact cover to return to the enlarged artwork. Queue edge shading appears only while scrolling, leaving the scroll indicator and boundary songs clear.

Recently Added combines saved albums and playlists with local playlists, newest addition/creation first. Older undated saves stay at the end. Changing a playlist's contents or name does not change its addition date. Genres groups saved songs using verified artist genres already in the app's catalogue cache; music without that metadata remains in Likes and Playlists. No genre is guessed from a title or uploader name.
Removing a saved playlist from KodaCloud's Library stays effective across sync and relaunch, including your own channel's video playlists. The choice is kept per profile and included in backups. It does not delete the original YouTube playlist or its contents. To restore it, open the playlist and explicitly add it to Library again; automatic account sync does not override this local choice.

The volume bar's speaker icons animate at silent and full volume, with fixed native symbol sizing. Reduce Motion keeps the endpoint icons still. Volume scaling eases in and out with a slower transition; scrubber timing and volume dragging behavior are retained.

Untimed lyrics open at the top without Follow or tap-to-seek. Invalid word timing falls back to line timing when usable. Provider language metadata takes precedence over automatic detection, and translation is hidden when the lyrics match your language. Translation and pronunciation remain available for plain and synced lyrics; language downloads are requested only after choosing Translation. Cancelling ends the attempt. Switching translation or pronunciation preserves the reading position, and unchanged translations are omitted.

## Settings

Settings uses concise labels and values across iPhone and Mac, without explanatory paragraphs. Setup steps, sync/error feedback, necessary data-sharing notes, destructive-action confirmations and credits remain concise.

## Limits and validation

Settings → About shows the installed version and build together (for example, `0.4.1 (8)`) on iPhone and Mac, so SideStore test builds can be distinguished even when their version stays the same.

Published iPhone builds appear in the [KodaCloud SideStore source](https://raw.githubusercontent.com/hydraedits/KodaCloud/sidestore/source.json). See [SideStore updates](docs/sidestore.md) for setup and publication. Adding the source uses no App ID; update over the existing app with the same Apple Account and unchanged bundle identities. Signing refresh and installing a new published version are separate actions.

- Authentication uses SoundCloud's website session and undocumented web API. It can require reconnecting when SoundCloud changes or expires the session. No Artist Pro developer app is embedded; no token is sent to Cloudflare or this repository.
- Account changes use the signed-in browser session. If SoundCloud requires verification, complete it in the Verify SoundCloud window before syncing again; pending Likes remain saved.
- This does not unlock Go+ tracks or manufacture lossless audio. Available quality depends on the account and provider.
- SoundCloud downloads, offline caching and radio are not included; the existing YouTube versions remain available.
- Full CarPlay browsing is not implemented or verified.
- Native sign-in, account writes and playback on a real iPhone need a signed-in device test. Fixture tests do not establish live account compatibility.

YouTube Likes sync reads the complete `VLLM` Liked Music auto-playlist, including legacy and modern continuations. `FEmusic_liked_videos` is saved library songs, which can remain saved after an Unlike; it must not be used as the account's Likes snapshot.

YouTube Music profile settings show pending account changes and sync failures. Rejected or unconfirmed Like/Unlike writes remain queued until an account snapshot confirms them; a stale account read does not silently re-like a song when the old settling period expires. Likes come from playlist membership, not saved-library rows or default button hints.

Run `cd KodaCore && swift test`. The GitHub build also compiles the native iOS app and produces an unsigned IPA for Sideloadly, SideStore or AltStore.

Build 0.4.1 (7) includes mobile sign-in with automatic dismissal, browser-session account writes, and automatic foreground refresh. The owner confirmed the simulator behavior. Simulator checks verified Still Life Like/Unlike writes, website-to-app Unlike/re-Like, zero pending changes, foreground refresh, and pull to refresh during the automatic cooldown. The complete local core suite passed 338 tests in 54 suites. These results do not replace the signed-in physical iPhone checks in issue #2; the YouTube Music account/channel picker remains separate in #5.

The browser-session approach was checked against SoundCloud's web API behavior and the public SoundClear client's protocol documentation (https://github.com/gaboxdev/soundcloudapp); no SoundClear implementation is included. CI's optional `KODACLOUD_LIVE=1` test makes read-only requests for the approved public sample to validate search, full HLS duration and original artwork. It never signs in or changes an account.

Home’s Music/Video selector matches the other tab title sizes, with its dropdown chevron. Profile appears on Home only. Every tab's title sits at the same height in the top row and scrolls away with the page, as in Apple Music, never shrinking into the middle of the bar; going back to a tab slides instead of blurring its title. Library pages keep their search field tucked away until pulled down, even when short, and empty pages have none; an empty page shows its message centred, without stray lines. Library Playlists is one list of larger covers and names, with New Playlist as the + beside sorting. Recent searches work in Library scope. Search keeps its title and field still during a pull-down bounce at the very top; normal scrolling moves the title away and docks the field. Search's Playlists results are rows, its Albums grid is centred, and results open without disclosure arrows. Holding a Home card lifts it past its shelf without cropping, and the Because You Play card offers Suggest Less. Source/result selectors match the Liked Songs search scopes: a Liquid Glass bar with a sliding darker selection, and result sections have separate spacing. The right edge prioritizes scrollbar dragging over card presses. Its thumb appears while scrolling and fades after two seconds. Holding it for 0.3 seconds engages fast scrolling with haptic feedback; the thumb widens without growing longer; quick swipes scroll normally. Likes reveals its search drawer through the normal scroll gesture and uses native source scopes only while searching, with no song-count or duration summary. Full SoundCloud results offer an All Results return action, and SoundCloud Likes has a visible Back button. Category pictures always fill their tiles edge to edge, cropped around faces, and fade in once placed; redundant browse hubs and unsupported podcast links are omitted. Music categories can open nested categories or an explicit empty state.

Phone Library categories open with full-size native large titles. Likes keeps its search drawer hidden until revealed and source scopes appear only while searching; it omits the count/duration summary. The regression checklist is in [docs/UI-REGRESSIONS.md](docs/UI-REGRESSIONS.md).

Library headings move with each page during push/pop. Each list has one large heading in its scrolling content, with a compact native title only after it scrolls away. This also keeps Likes opened from Home large while preserving the Music/Video selector.
