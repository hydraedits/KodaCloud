# Original iKoda updates

- Original repository: https://github.com/Ivorisnoob/iKoda
- Default upstream branch: `main`
- Last fully incorporated upstream commit: `689bec698c3683200f6a120d6095d2ef61fa7e9f`
- Latest upstream main checked on 2026-12-05: the same commit, so no new main commits were waiting at setup.
- Latest published release checked at setup: [v0.4](https://github.com/Ivorisnoob/iKoda/releases/tag/v0.4). The incorporated main commit is the baseline; the release tag alone is not a precise record of incorporated changes.
- Initial KodaCloud implementation: `39e8017c61c9425118ba248f69d96a3f458af26f`, build 0.4.1 (5). CI passed 318 core tests, native iOS/Mac builds, and a read-only SoundCloud search/full-stream/original-artwork check. Installed with Sideloadly. SoundCloud sign-in/two-way account writes and CarPlay still require device validation.
- Additional upstream commits cherry-picked after that baseline: none.

## Check before a development session

Fetch original iKoda read-only using the connected GitHub tools, or use a local `upstream` remote:

```sh
git remote -v
# Add this only if upstream is absent; inspect an existing remote before changing it.
git remote add upstream https://github.com/Ivorisnoob/iKoda.git
git fetch upstream
git log --oneline 689bec698c3683200f6a120d6095d2ef61fa7e9f..upstream/main
git diff --stat 689bec698c3683200f6a120d6095d2ef61fa7e9f..upstream/main
```

Read new release notes and relevant diffs. Summarize new features, fixes, and possible conflicts with SoundCloud, playback, artwork, persistence, signing, and CI. If unable to fetch, say the check is unavailable rather than claiming the fork is current.

## Incorporate intentionally

1. Create an Upstream update issue with the old baseline, proposed exact new commit/tag, useful changes, conflicts, and acceptance checks.
2. Work on a separate `upstream-<tag-or-short-sha>` branch from current KodaCloud main. Integrate the upstream range when compatible; cherry-pick selected commits if needed and record why. Never overwrite fork files wholesale or use a destructive Sync fork/discard workflow.
3. Preserve KodaCloud's `sc:` identities, profile-specific Likes mirror/outbox, Keychain sessions, stream/fallback constraints, original artwork, YouTube integration, compatible bundle IDs, and native playback controls. Preserve this fork's contributor identity and workflow instructions when resolving upstream CLAUDE.md changes.
4. Run relevant tests and native CI builds. Put the result in Test on iPhone with an IPA and device checks. Keep it separate from unrelated features.
5. After the integration is accepted, update this baseline to the exact fully incorporated upstream commit, or list individual cherry-picks without advancing the full baseline. Record the integration PR and date.

Release notifications alert the owner; they do not merge, publish, or install a build. No scheduled monitoring or deployment bot is configured.
