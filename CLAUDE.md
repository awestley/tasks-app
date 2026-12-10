# Claude instructions

@AGENTS.md

New to this repo? Read [docs/handoff.md](docs/handoff.md) first: what the project is, why it is built this way, work in flight, and known problems. Then `README.md` and `docs/architecture.md`.

## Working rules

### Git and pull requests

- Run `git fetch` before starting work and branch from current `origin/dev`, not local `dev`, which is often stale.
- A request to fix, change or build something is the go-ahead to commit, push and open a draft PR into `dev`. Do not leave finished work uncommitted while waiting on a question; ask the question in the PR or reply instead. A redesign once missed a release that way. Once the owner says to merge, release or set something up, do it without asking again. Deleting branches, worktrees or builds, and the hosted server changes below, still need their own yes.
- New work goes on a new `claude/<topic>` branch. Name the branch for the change in a few lowercase hyphenated words, such as `claude/descriptive-branch-names` or `claude/mac-web-sign-in`. Never push generated or session names such as `claude/project-thread-l0f90q`; if the environment assigns one, create a descriptive branch instead and push that.
- Before pushing more commits to an existing branch, check that its PR is still open (`gh pr view <branch>`, or in cloud sessions `gh api "repos/awestley/tasks-app/pulls?head=awestley:<branch>&state=all"`). Commits pushed after a merge were left out of `dev` three times. If it merged, start a new branch from `origin/dev`.
- No attribution, co-author, "Generated with" or "Requested by" lines in commits or PRs. Commit subjects are plain imperative sentences about the effect ("Keep work and personal tasks apart with spaces").
- Keep each PR to one change. No drive-by refactors, renames or formatting of code the change does not touch.
- Other Claude sessions and Cursor share the main checkout and may leave uncommitted changes. Do not stash, reset, restore or commit changes you did not make. Use a worktree under `.claude/worktrees/` for separate work, and never run a bare `git stash` in a worktree.
- Merging into `main` deploys the hosted server. Releases go through the `release` skill. Changes to the hosted server's settings, secrets or storage need the owner's explicit go-ahead for that change.

### Safety

- The repository is public. Never commit secrets, tokens, personal task data or personal details. Never read or print `.env` files or `~/.todoist_token`.
- `api/tasks.db` is the owner's real workspace. Back it up to `api/.backups/` before anything that migrates it. Test against a temporary `DATABASE_URL`.
- Existing Alembic migrations are immutable. Change the schema with a new migration.
- Port 8000 is the owner's running backend on one Mac and 8001 on the other, and other projects hold them too. Use another port for test servers (`--port`, `TASKS_API_PORT`, `TASKS_TEST_PORT`), and stop only processes you started.
- App targets and new config use `com.westley.tasks.*` bundle ids (`apple/project.yml`), never placeholders. The legacy `com.example.tasks` ids in `scripts/clean-builds.sh` and test fixtures are intentional.

### Building features

- A feature belongs on web, macOS and iOS, and then in the REST docs, the MCP tools and, where it fits, the Siri intents. Todoist is the UX reference. Plan for all of them from the start.
- Read the surrounding code first and follow its patterns. Prefer existing components, design tokens (`web/src/clean.css`, mapped to the shared names by `clean-bridge.css`, and `apple/Tasks/Clean.swift`) and helpers over new ones, and do not add a dependency without saying why.
- Fix root causes. Add or update tests for every behavior change, and never skip, disable or loosen a test to get green.
- Every new endpoint and MCP tool scopes its queries to the caller's user id (404 for other users' items), keeps a task's space consistent with its project, and follows the stale `version` (409) and replayed-create rules in `docs/contract.md`.
- After API changes run `api/.venv/bin/python scripts/export_openapi.py`. Record new features in `docs/verification.md` with a dated section that says what was not verified.
- File names in `web/src` must not differ only by case; the Macs' disks are case-insensitive and the build breaks there.
- Keep `README.md` and `docs/` true in the same PR: update what the change makes stale, and once a setup works (a deploy, a signing step, a new service), write it down so nobody has to rediscover it.

### Apple builds

- Run iOS UI tests with `bash scripts/test-ios.sh <UDID>` on a dedicated simulator, not the owner's personal one. Build macOS with `CODE_SIGNING_ALLOWED=NO`; iOS Simulator builds use ad hoc signing (`CODE_SIGN_IDENTITY=-`).
- Only one Tasks app may exist on this Mac outside build folders: `~/Applications/Tasks.app`. `scripts/clean-builds.sh` keeps it that way and removes older builds: older Tasks archives, Xcode's Tasks DerivedData, build output in other worktrees, stray app copies and their LaunchServices records. It runs by itself after every Xcode build of Tasks-iOS or Tasks-macOS (a build phase, in the background) and after `scripts/start.sh`. After any other build, such as web only, run it yourself. Build into `*.noindex` folders (`apple/DerivedData.noindex`, `apple/DerivedData-iOS.noindex`, `apple/build.noindex`) so Spotlight and Launchpad never list build copies; never build into `/tmp` or other unlisted folders. To protect a worktree's builds until you are done with them, run `touch "$(git rev-parse --git-dir)/keep-builds"` in that worktree. Use `--dry-run` to see what it would remove; the background log is `~/Library/Logs/tasks-clean-builds.log`.
- System menus on iOS and macOS ignore `foregroundStyle` and tint on menu icons. A colored menu icon must be a plain bitmap, as `PriorityMenuLabel` in `Clean.swift` does.
- "Deploy" means the local Mac setup unless the owner names the hosted server: use the `local-deploy` skill. Releases: the `release` skill.

### Reporting

- Lead with the result. Say what was verified, how, and what was not.
- For any UI change, check screenshots in light and dark mode (and at phone width for web) before calling it done, and attach them to the PR or reply.
- When the owner has to run something, give the exact commands to paste, with the folder to run them in.

## Checks

```sh
cd api && .venv/bin/ruff check . ../scripts && .venv/bin/ruff format --check . ../scripts && .venv/bin/pytest -q
npm --prefix web run build && npm --prefix web run test:unit
api/.venv/bin/python scripts/check_mcp.py   # with a backend running
```

Browser tests (`cd web && npm test`) need a backend with local sign-in; see `.github/workflows/ci.yml` for the exact setup.
