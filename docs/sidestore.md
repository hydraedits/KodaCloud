# KodaCloud updates in SideStore

Add this source in SideStore's Sources screen using its + button:

https://raw.githubusercontent.com/hydraedits/KodaCloud/sidestore/source.json

The source lists explicitly published GitHub releases with a `Koda.ipa` asset, including published prereleases for phone testing. It does not distribute every commit, PR artifact, or upstream iKoda release. Read the notes before installing a test build. Adding this source does not create an Apple App ID.

Keep the current KodaCloud installation. Use the same Apple Account, connect LocalDevVPN on Wi-Fi, refresh the source, then install/update its KodaCloud listing. If SideStore does not associate a manually installed copy with the listing, install that listing over the existing app once. Do not delete the existing app. Keep both app extensions and register their App IDs to retain widgets and sharing. Existing IDs are reused when the app/extension bundle identities and signing account stay the same.

The source makes new builds available in SideStore. The daily **Refresh All Apps** shortcut renews signing; it is separate from publishing and installing a new version. Verify an update in SideStore and check the version under KodaCloud Settings → About. A successful refresh or install does not prove SoundCloud account syncing or other device features work.

## Publish an update

1. Bump `CURRENT_PROJECT_VERSION` consistently for the app and extensions. Keep `ivors.Koda`, `ivors.Koda.Widgets` and `ivors.Koda.Share` unchanged.
2. Run the repository's Build workflow for the intended commit. Verify the core tests, iOS build, signing/app-group checks and relevant device results. Never publish a local replacement IPA instead of that CI artifact.
3. Download the matching iOS artifact and verify `Koda.ipa` against its `SHA256.txt`. Record the source commit, built checkout, workflow URL and checksum in the release notes. If phone validation is pending, mark the release as a prerelease and say exactly what remains unverified. Publishing follows the owner's requested scope; a passing build alone is not permission to ship unrelated work.
4. Create a draft GitHub release with a unique tag such as `ios-0.4.1-6`, targeting the source commit for that CI build. Attach the exact `Koda.ipa` and `SHA256.txt` before publishing. Do not overwrite assets under an existing published version; use a higher build number.
5. Publish the release. The **SideStore Source** workflow tests the generator and publishes `source.json` to the `sidestore` branch. No Pages configuration, Cloudflare account, custom token or running PC is needed. If an asset was attached after publication, run this workflow manually to rebuild the source.
6. Verify the public source, asset download, version/build, checksum and the owner's SideStore update. Keep the phone-tested issue open until its acceptance checks pass.

The generator reads the main app's binary or XML Info.plist rather than guessing metadata from a tag. It checks the asset size and GitHub SHA-256 digest when available, bundle identity and iPhone device platform. Versions are sorted numerically so editing an older release cannot promote a downgrade. Failed generation leaves the existing feed untouched. Release API pages are all included.

`Packaging/altstore-source.json` retains GPL-3.0/upstream attribution. Its entitlement list must be updated if CI starts adding another entitlement to the app or an extension. The current ad-hoc signatures request only the existing app group. Privacy strings come from the newest IPA. The initial source build is 0.4.1 (6), already installed by the owner; this does not merge or validate newer SoundCloud work in PR #22.

## Signing and recovery

Free Apple signing lasts seven days. The owner's daily shortcut connects LocalDevVPN, waits 10 seconds, then invokes SideStore's Refresh All Apps. Check that both SideStore and KodaCloud renew, especially after a phone restart, iOS update or Apple session expiry. Keep Wi-Fi available for refresh. A computer may be needed to restore an expired pairing file or reinstall SideStore.

Unused App IDs cannot immediately free the free account's ten-ID weekly quota. Check their expiry under My Apps → View App IDs, and stop refreshing unused apps. This differs from the three-active-app limit. Do not change KodaCloud's identifiers or signing account just to reuse an unrelated ID.

References: [SideStore FAQ](https://docs.sidestore.io/docs/faq.html), [AltStore source format](https://faq.altstore.io/developers/make-a-source), [App IDs](https://faq.altstore.io/altstore-classic/app-ids).
