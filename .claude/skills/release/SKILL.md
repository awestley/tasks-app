---
name: release
description: Cut a Tasks release (version bump, dev to main PR, tag, GitHub release) and clean up. Use when asked to "release", "build and deploy latest top to bottom", or "ship a version".
---

# Release

A request to release covers pushing, merging and tagging; do not ask again. Confirm with the owner before deleting anything.

1. **Collect everything.** `git fetch --prune`. Check the main checkout, every worktree (`git worktree list`) and local branches for commits or changes missing from `origin/dev` (`git cherry origin/dev <branch>`). Ask whether to bring any in first.
2. **Bump the version** on a `claude/release-X.Y.Z` branch off `origin/dev`. The version appears in `api/pyproject.toml`, `api/tasks/main.py`, `apple/project.yml`, `web/package.json` and `docs/openapi.json` (regenerate it with `api/.venv/bin/python scripts/export_openapi.py`). Run the checks in `CLAUDE.md`. PR into `dev`.
3. **Release PR** from `dev` into `main` once `dev` is green.
4. **Tag and publish** after it merges: an annotated `vX.Y.Z` tag on `main`, pushed, and a GitHub release "Tasks vX.Y.Z" with short factual notes grouped by area.
5. **Apple builds.** From a checkout of the tag, `scripts/apple-release.sh ios` uploads the iPhone app to TestFlight and `scripts/apple-release.sh mac` makes a Developer ID signed `Tasks.app` and zip in `apple/build.noindex/release` (notarized when an API key or `NOTARY_PROFILE` is set). Attach the zip to the GitHub release. Then `scripts/apple-release.sh adhoc` refreshes the Safari install page for registered devices; its address is in `~/.config/tasks/adhoc.env`; see `docs/apple-release.md`. Setup per Mac is in `docs/apple-release.md`. Before building, mark the worktree with `touch "$(git rev-parse --git-dir)/keep-builds"` so other sessions' cleanups leave the archives alone until the upload is done.
6. **Deploy locally** with the `local-deploy` skill.
7. **Clean up** only with the owner's yes: merged remote branches, merged local branches and their worktrees, old build folders. GitHub keeps `dev` and `main`. Once the upload is done, run `scripts/clean-builds.sh` so only the newest archives and builds remain.

Past releases: v0.1.0 (2026-11-07), v0.2.0 (2026-11-18), v0.3.0 (2026-12-07), v0.4.0 (2026-12-08), v0.5.0 (2026-12-08), v0.5.1 (2026-12-08), v0.6.0 (2026-12-08), v0.6.1 (2026-12-08), v0.7.0 (2026-12-10).
