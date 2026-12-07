---
name: release-notes
description: Write plain-language release notes for the next Hermes release, bump VERSION, and create a draft GitHub release for the maintainer to publish. Use when the maintainer asks for release notes, asks to cut or prepare a release, or mentions the next version.
---

# Release notes

A Hermes release is a GitHub release with a `vX.Y.Z` tag. Publishing it creates the tag, and `.github/workflows/release.yml` builds, signs, and notarizes the app, then attaches the zip. The release notes are the changelog. This skill drafts notes for Hermes users, bumps `VERSION`, and creates a draft release for the maintainer to publish. The Release section of [plans/build-system.md](../../../plans/build-system.md#release) describes the whole flow.

## 1. Gather

```sh
git fetch --tags origin main
git describe --tags --abbrev=0 origin/main          # <last-tag>
git rev-parse origin/main                           # <covered-sha>, the last commit that the notes cover. Step 5 uses it too.
git log --format='%h %s' <last-tag>..<covered-sha>  # a title ending in (#N) is a squash-merged PR
```

A commit title is often too short to tell what changed. For a squash-merged PR, read the PR body (`gh pr view <N> --json title,body`). For a direct push, read the full commit message (`git show -s --format=%B <sha>`).

Skip these PRs:

- Dependency updates from Renovate and Dependabot ("Update dependency …", "Bump … in /relay", "Lock file maintenance"). Mention one only when its PR or the dependency's changelog lists a change that users would notice, such as the terminal bug that a `libghostty-spm` update fixed.
- PRs that change only files under `relay/`. The relay deploys on every push to `main`, so relay changes are live before the release. Mention one only when it changes what users see, such as a new option in Settings → Relay.
- Changes to CI, the build, tests, or documentation, and refactors.

Then look for changes that need users to act before they upgrade:

```sh
git diff <last-tag>..<covered-sha> -- Package.swift Resources/Info.plist Hermes/Hermes.entitlements
```

Add an item under **Before you upgrade** for each of these changes:

- a higher minimum macOS version in `platforms`
- a new entitlement
- a new usage description, which makes macOS ask the user for permission

## 2. Pick the version

Hermes is still at version 0.x. If the notes have a **New** section, bump the minor version (0.6.0 → 0.7.0). Otherwise, bump the patch version (0.6.0 → 0.6.1). Propose the version with the draft.

## 3. Draft

Write for people who use Hermes to review pull requests, not for people who work on its code. Read a past release, such as `gh release view v0.6.0`, and match its tone.

- Use these sections, in this order, and leave out any that would be empty:
  - `## Before you upgrade`: steps users must take before they install, such as updating macOS to meet a higher minimum version or setting up a relay again. Say what to do and why.
  - `## New`: things users can do that they couldn't before. Start each item with a short bold name, such as `- **Find in the diff.** ⌘F opens …`.
  - `## Changes`: things that work or look different.
  - `## Fixes`: things that now work right. Say what went wrong before, such as "Before, Hermes retried once with the old token and failed."
- Name the menu item, shortcut, tab, or Settings pane, not the type or module. Write shortcuts as symbols: ⌘F, ⇧⌘G, ⌥⌘[.
- End each item with the numbers of the PRs it came from, such as `(#103)` or `(#96, #100)`, so readers can open the full change. Leave the numbers off an item that came from a direct push.
- The repository is public. Never name private repositories, organizations, or people in the notes.

Show the maintainer the draft and the version. Wait for their edits or approval before you change anything on GitHub.

## 4. Bump VERSION

If `VERSION` already contains the new version, skip this step.

`make dist` checks that the tag matches the `VERSION` file, so bump `VERSION` on `main` before you create the release. Open a PR from a new branch that changes only `VERSION`:

- Title: `Bump VERSION to X.Y.Z`
- Body: one line that gives the range of PRs since the last release, such as "Bumps the app version to 0.7.0 for #103 to #166."

Merge it only when the maintainer says to.

## 5. Draft the release

Once the bump PR is merged, create a draft release at its merge commit. GitHub creates the tag only when someone publishes the release, so the draft doesn't start a build.

Other PRs may have been merged while the bump PR was open. Read the commits between `<covered-sha>` and the bump PR's merge commit, and skip the ones that step 1 says to skip. If any remain, add items for them to the notes, and show the maintainer the new items before you create the draft.

```sh
git fetch origin main
sha=$(git log -1 --format=%H origin/main -- VERSION)   # the bump PR's merge commit
git log --format='%h %s' <covered-sha>..$sha          # merged after the notes were drafted
gh release create vX.Y.Z --draft --target "$sha" --title "Hermes X.Y.Z" --notes-file <file>
```

Check the draft with `gh release view vX.Y.Z`, then give the maintainer its URL. Publish it only if they ask you to.

After the maintainer publishes the release, run `gh run list --workflow release.yml --limit 1` to find the build. When the build passes, check that `gh release view vX.Y.Z --json assets --jq '.assets[].name'` lists `Hermes-X.Y.Z-macos-arm64.zip` and its `.sha256`.
