---
name: charactertracker-release
description: Use when generating, preparing, publishing, or updating a Character Tracker GitHub release or version tag
---

# Character Tracker release

Use this workflow when asked to generate or update a release for this repository. Do not publish a release merely because this skill was installed.

1. Inspect `git status`, the current branch and remotes, `charactertracker.koplugin/_meta.lua`, local and remote tags, GitHub releases on `origin`, and changes since the relevant release. Preserve unrelated staged and unstaged work. If the intended release contents or target commit are unclear, ask the user.
2. Propose a version `X.Y.Z` from the last relevant release. Increment **X** and reset Y and Z only when the user says there is a breaking change; increment **Y** and reset Z for new features; increment **Z** for small fixes/patches. Ask if the classification is unclear. Validate a non-negative, three-component SemVer without leading zeroes. Do not reuse an existing tag for a new release.
3. Propose the version, exact changes and commit to release, tag, GitHub repository, and release notes; obtain explicit approval before committing, creating/pushing a tag, pushing a commit, or publishing/editing a GitHub release. Do not stage unrelated changes or force-push. If a necessary commit or push is not authorized, stop and explain what remains.
4. Update only the `version` value in `charactertracker.koplugin/_meta.lua` to the approved version, preserving other edits. Run the verification commands in the repository `AGENTS.md` or explain any checks that cannot run. Ensure the release commit contains the intended changes and the exact version; a Git tag cannot include uncommitted changes.
5. Create the tag as `X.Y.Z` without a `v` prefix on that verified commit, and push the necessary approved commit and tag to `origin`, not `upstream`. Verify the remote tag resolves to the same commit and that the version in the tagged file matches. Never replace or move an existing tag without separate explicit authorization.
6. Create the GitHub release on the repository resolved from `origin`, using the existing tag (for example `gh release create X.Y.Z --verify-tag --title "Character Tracker X.Y.Z" --notes-file <file>`). Write factual notes from the released changes and verified checks; distinguish simulated tests from physical-device validation. Verify the published release and report its URL, tag and commit.

For an existing release update, first ask whether the request means editing its GitHub title/notes/assets or creating a new version. Edit only the approved release fields when requested; do not silently change its tag or republish its contents. If a release or tag already exists, or an operation has an uncertain outcome, inspect its actual state before deciding what to do; never blindly retry or overwrite it.
