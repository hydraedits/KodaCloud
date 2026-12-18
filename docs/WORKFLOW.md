# KodaCloud: one change at a time

[Board](https://github.com/users/hydraedits/projects/2) · [Issues](https://github.com/hydraedits/KodaCloud/issues) · [New issue](https://github.com/hydraedits/KodaCloud/issues/new/choose)

## Capture an idea

Create one issue per bug, feature, or polish change. A rough sentence and a screenshot are enough to start. Discord can stay your quick notepad; copy a note here when you want to keep it. There is no automatic Discord import.

The issue templates ask what happens now, what you want, and how you will know it works. Blank issues stay available. Use the existing `bug`, `enhancement`, `documentation`, or `accessibility` labels; a Feature and a UI polish request both use `enhancement`.

Repository issues and attachments are public. Remove account credentials and private information from screenshots and logs.

## Board stages

| Stage | Meaning | Who moves it there |
| --- | --- | --- |
| Backlog | Saved ideas; no deadline or commitment. | New open issues join automatically. |
| Next | Ready to work on. The most important item is first. | The agent, when you say something should be done soon. |
| Working | The single issue currently being implemented. | The agent, when it starts (also automatic when a PR is linked). |
| Test on iPhone | Build on your phone, with steps for you to try. | The agent, when it installs the build. |
| Done | You confirmed it works; the PR is merged and the issue closed. | The agent, after merging. Moving to Done closes the issue. |

You only test and say whether it works. Codex and Claude move the cards, merge their own PRs once the checks pass and you've confirmed the phone test, and close the issue. They may ask "Merge #N?" first; your yes is enough, and they do the merge. They don't merge a device change before you've tried it. The rules are in [AGENTS.md](../AGENTS.md#board-merging-and-loops).

**Stuck work:** an agent stops after the same approach fails three times and writes on the issue what it tried and what it will do differently. The Watchdog workflow checks open PRs every three hours and comments, with a `stuck` label, when the last three builds failed or nothing has happened for a day.

The project's default repository is KodaCloud. Link PRs using `Refs #N` while testing is pending; closing keywords in a PR can close an issue before your phone test.

## Pick up work with Codex or Claude

Paste this, replacing the number:

> Work on https://github.com/hydraedits/KodaCloud/issues/NUMBER. Read AGENTS.md, CLAUDE.md, the full issue discussion, and linked PRs. Check for upstream iKoda changes, but keep upstream integration separate. Work only on this issue, preserve unrelated changes, run the relevant checks, and provide a CI IPA and short iPhone test steps if app code changes. Keep the board current, merge once the checks pass and I've confirmed the phone test, then close the issue. Save progress and the next action in GitHub so another session can resume.

To resume unfinished work:

> Resume KodaCloud issue #NUMBER from its latest GitHub handoff. Inspect the existing branch and PR before making changes; continue from the recorded next action.

## Each issue should retain

- Intended behavior and acceptance checks.
- Branch and PR links, latest source commit, and decisions that affect implementation.
- Checks actually run and their results; CI run and artifact/hash for an IPA.
- Phone test steps and the owner's reported result.
- Remaining problems or the exact next action when stopping.

One focused change per PR makes review and rollback easier. A green build means compiled/tested in CI; sign-in, real account writes, playback routes, and visual behavior still need device evidence.

## Testing from a MacBook

Use the iPhone Simulator for routine interface and sync checks; a simulator build cannot be installed on an iPhone. For phone testing, use the device IPA from the exact PR build and update the existing app with the same signing Apple Account and bundle identity. Keep the installed app and its saved data.

The current phone installer is Sideloadly. Pair the iPhone to the Mac by USB and enable Finder's Wi-Fi device visibility once; subsequent installs and automatic refresh can use the same Wi-Fi network. Keep the Mac's Sideloadly refresh daemon running and the phone reachable. A free Apple Account's seven-day signing limit still applies, even when renewal happens automatically. AltStore Classic also uses periodic renewal; switching stores does not itself remove that limit. A paid Apple Developer Program membership currently costs 99 USD/year, and Sideloadly supports signing for up to a year with a paid account. Direct wireless Xcode testing is another option after pairing and selecting the owner's signing team. No paid enrollment, certificate change, or installer migration is assumed.

References: [Sideloadly setup and signing FAQ](https://sideloadly.io/faq), [AltServer automatic refresh](https://faq.altstore.io/altstore-classic/altserver), [Apple Developer enrollment](https://developer.apple.com/help/account/membership/program-enrollment/), [Xcode wireless testing](https://help.apple.com/xcode/mac/current/en.lproj/dev3e2f4ee6d.html). TestFlight is a separate App Store Connect distribution setup with a 90-day limit per build; it is not configured for this fork.

## Original iKoda updates

Release-only watching is configured on [Ivorisnoob/iKoda](https://github.com/Ivorisnoob/iKoda). Delivery follows your existing GitHub notification preferences; change email/mobile delivery in your own GitHub settings if needed. This is notification of published releases, not every commit, and does not install anything.

At the beginning of development, the assistant also checks unreleased changes against [the recorded upstream baseline](UPSTREAM.md). Review the summary, choose whether to integrate, and track that work in its own issue/PR. There is no scheduled bot or automatic upstream merge.
