# KodaCloud: one change at a time

[Board](https://github.com/users/hydraedits/projects/2) · [Issues](https://github.com/hydraedits/KodaCloud/issues) · [New issue](https://github.com/hydraedits/KodaCloud/issues/new/choose)

## Capture an idea

Create one issue per bug, feature, or polish change. A rough sentence and a screenshot are enough to start. Discord can stay your quick notepad; copy a note here when you want to keep it. There is no automatic Discord import.

The issue templates ask what happens now, what you want, and how you will know it works. Blank issues stay available. Use the existing `bug`, `enhancement`, `documentation`, or `accessibility` labels; a Feature and a UI polish request both use `enhancement`.

Repository issues and attachments are public. Remove account credentials and private information from screenshots and logs.

## Board stages

| Stage | Meaning |
| --- | --- |
| Backlog | Saved ideas; no deadline or commitment. New open issues join the project automatically. |
| Next | Ready to work on when you choose. Put the most important item first. |
| Working | The single issue currently being implemented. |
| Test on iPhone | Build ready, with steps for you to try. Leave the issue open. |
| Done | Acceptance checks confirmed; close the issue. Documentation-only tasks do not need a phone check. |

The project's default repository is KodaCloud. Automatic issue closure and the PR-merged completion workflow are disabled so they cannot skip your phone test. Closing an accepted issue can move it to Done. Link PRs using `Refs #N` while testing is pending; closing keywords in a PR can still close an issue independently of the project settings.

## Pick up work with Codex or Claude

Paste this, replacing the number:

> Work on https://github.com/hydraedits/KodaCloud/issues/NUMBER. Read AGENTS.md, CLAUDE.md, the full issue discussion, and linked PRs. Check for upstream iKoda changes, but keep upstream integration separate. Work only on this issue, preserve unrelated changes, run the relevant checks, and provide a CI IPA and short iPhone test steps if app code changes. Keep the issue open until I confirm the phone checks. Save progress and the next action in GitHub so another session can resume.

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
