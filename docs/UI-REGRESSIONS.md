# Phone UI requirements and regression checks

These are owner requirements for issue #12 (including #19), not a claim that every visual detail is accepted. Update this record when the owner changes a requirement. Preserve unrelated behavior during a fix. Build/CI success alone does not verify these interactions.

## Library and Likes

- Liked Songs opens with a full-size large title, not the small centred title. The same applies to Artists, Albums, Playlists, Downloads and Genres. Check a fresh push from Library, return after scrolling, and opening Likes from Home or filtered SoundCloud settings.
- Home’s circular profile control must respond to a normal tap (Profile, then Settings gear) and a hold (profile-switch menu). Recheck both after changing the native large-title header’s width or layout; visible controls need matching hit regions.
- Root tab titles remain level, use the large top-row style, and scroll away without a duplicate centred title. Home keeps its Music/Video dropdown and circular profile control; both move upward together with the scroll content. Profile appears only on Home. Library retains Edit in the same scrolling header. No small replacement title appears on root or Library category pages.
- Library pushes and Back use the native navigation transition. No stale root icons, search glyphs or blur covering the title after return. Inspect intermediate push/pop frames as well as the settled state: outgoing and incoming titles must not paint over one another or pop in after the page.
- Likes search is tucked away initially and revealed by the normal navigation drawer gesture. All / YouTube / SoundCloud appears below it only during search. Cancel restores the initial source filter. No song-count or duration summary on this page.
- Empty Library categories have a clear empty state, no unnecessary search field or separator rows. Playlists remain one list with name/cover rows and New Playlist in the toolbar.
- SoundCloud Likes retains a visible native Back action. Preserve Likes data, provider identity, sorting, selection, swipe actions and sync queues.

Implementation trap: custom `.largeTitle` toolbar text at both ends made glyphs overlap/pop during push/pop (build 64). Pushed Library pages keep one `LibraryPageHeading` row in the scrolling List. Do not replace it with a compact title after scrolling: the owner explicitly rejected that build-71 regression. Selection alone keeps its compact count. Home, Radio and Library keep the entire `TabPageHeader` (including profile/Edit) in one interactive `.principal` toolbar item, translating the row with the page offset and hiding it once fully out; Search retains its measured scrolling header. The old `.largeTitle` toolbar host rendered these controls but stopped accepting taps/holds on the owner’s phone (Music, Profile and Library Edit). A visible avatar alone is not verification of Settings access. The title and controls must scroll together, with the same baseline on Home, Radio, Library and Search. Preserve native Back, the tucked search drawer and clean intermediate push/pop frames. Build 73 keeps the native bar visible across root/list navigation, avoiding the build-72 hide/show blur. The compact navigation title stays empty. Keep pushed headings in their List; putting custom large titles in both toolbar endpoints previously caused overlap. Compare Apple Music directly when adjusting these layouts; root and pushed-page headings have different vertical positions because the pushed page has a Back row.

Root toolbar rows must use a concrete width measured from the page, not a container-relative width inside the toolbar host. Initial navigation inset/layout changes must not count as user scrolling or hide the titles and controls. Check visibility at launch before testing taps. Do not clip the resting root toolbar row or the outer Search overlay: glass press/lift effects extend beyond their layout bounds. Root rows leave the view and accessibility tree only once scrolled fully out, while retaining their measured toolbar slot. UIKit retained hidden SwiftUI toolbar descendants in accessibility snapshots; opacity or accessibilityHidden alone did not remove them. Search uses zero extra top padding so its heading baseline matches the interactive root toolbar titles.

## Search

- Source choices are All / YouTube / SoundCloud / Library. Tap each and check the selected state and actual result source, including when no query is entered and when changing a submitted query.
- Submitting replaces the source row with supported result categories. Focusing the field restores source choices. SoundCloud supports songs; Library searches locally. All lists YouTube first, then SoundCloud.
- Preserve smooth glass transitions, comfortable text padding and spacing between result sections. No flickering or a selection that visually moves without updating its binding.
- The title and field stay still only during pull-down bounce at the very top. Normal scrolling moves the title away and docks the field. No opaque rectangle appears during scrolling or activation. Blur the outgoing title progressively rather than switching a black overlay on. Mask only the noninteractive title at its top boundary; clipping the entire header crops glass press effects.
- The outer Search X clears visible field text immediately, while outgoing results finish fading. Reopening during dismissal must keep the new query. Search Cancel matches the Home profile circle's size/position. Full SoundCloud results have a working return to All Results and a consistent heading chevron.
- Category photos fill their tile, preserve faces/headroom as far as the source allows, and fade in already positioned. No unsupported blank Podcast destination or redundant Moods hub. Shared portraits use public catalogue requests without account/channel routing. Pace first-load lookups, retain exact artist matching (including top artist cards), and check both initial loading and revisiting Search while signed in.

## Scrolling and motion

- The thumb shows while scrolling and fades after about two seconds. This supersedes the earlier request to keep it visible permanently.
- Holding the visible right edge engages fast scrolling after a deliberate hold, with a light haptic and an expanded thumb. The current build-60 baseline uses 0.3 seconds and 3-to-8 pt width, growing leftward without changing length. Quick swipes scroll normally.
- The edge gesture wins over card/context-menu actions on Home, Library, Search and pushed lists. Changing pages must rebind it to the current list without duplicate thumbs.
- Respect Reduce Motion. Keep playback paused during automated UI verification. Haptic feel requires the owner on the physical phone; a remote preview cannot confirm it.

## Mistakes to guard against

| Failure | Cause and required check |
| --- | --- |
| Music, Profile and Library Edit visible but untappable | Native large-title host did not receive touches. Use the interactive principal host and test the actual destinations, not just visibility. |
| Entire root title/control row disappeared in build 91 | Container-relative width and initial navigation inset changes were treated as a real scrolling layout. Measure a concrete page width, ignore resting inset adjustments, and verify initial visibility on every root tab. |
| Glass press/lift animations cropped in build 92 | Clipping the complete root row/Search overlay cut off effects outside resting bounds. Keep interactive controls unclipped; inspect hold-preview screenshots. |
| Search title remained over scrolled categories | Removing the outer clip also freed the title to draw above the header boundary. Mask the title separately and verify scrolling categories and returning to the top. |
| Search query lingered after the outer X | Query clearing was delayed until animation completion. Clear the field presentation immediately while retaining outgoing results through their fade; check cancellation and reopening. |
| Scroll edge abruptly changed to black | A binary scroll threshold switched the background on. Drive edge opacity and outgoing title blur continuously from scroll distance; inspect partial-scroll frames. |
| A successful build was presented as visual verification | Compilation and layout logs do not prove visibility, hit testing or animation. Run app UI checks and inspect screenshots before another phone install. Keep owner acceptance separate. |

## Before handing off a changed build

1. Record the source commit/tree, installed build and CI run; confirm which build is actually on the phone.
2. Run `KodaUIRegression` through `bash Packaging/check-phone-ui.sh <isolated-simulator-UDID>` before installing changes to these shared headers/Search/navigation. It must exercise Music, Profile hold and Profile → Settings, Library Edit, aligned initial headings, scroll-away/return, and Search cancellation/reopening. The Debug simulator-only `KODA_UI_SMOKE=1` fixture uses guest playlists/categories; Release ignores it. Never run this fixture against the owner's phone or signed-in simulator.
3. Inspect the result bundle and screenshot attachments, including hold effects and scrolling. The CI Build workflow runs the suite before IPA packaging and retains its evidence. A passing automated test does not substitute for reviewing the images or for physical-device animation/haptic acceptance.
4. Repeat the affected entry and Back paths after scrolling/searching. Compare the root header as well as its destination whenever either changes. If automated checks or screenshot review cannot run, report the blocker before installing another candidate.
5. Record observed results separately from implemented-but-unverified behavior. Save results and the next action in issue #12/current PR and the local handoff. Keep the issue open until the owner confirms acceptance. Do not merge or publish a release automatically.
