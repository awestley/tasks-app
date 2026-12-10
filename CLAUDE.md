# Claude instructions

@AGENTS.md

New to this repo? Read [docs/handoff.md](docs/handoff.md) first: what the project is, why it is built this way, work in flight, and known problems. Then `README.md` and `docs/architecture.md`.

## Working rules

- The repository is public. Never commit secrets, tokens, personal task data or personal details. Never read or print `.env` files or `~/.todoist_token`.
- Run `git fetch` before starting work and branch from current `origin/dev`, not local `dev`, which is often stale.
- Commit and push only when asked. New work goes on a new `claude/<topic>` branch with a PR into `dev`. Name the branch for the change in a few lowercase hyphenated words, such as `claude/descriptive-branch-names` or `claude/mac-web-sign-in`. Never push generated or session names such as `claude/project-thread-l0f90q`; if the environment assigns one, create a descriptive branch instead and push that. No attribution or co-author lines in commits or PRs. Commit subjects are plain imperative sentences about the effect.
- Other Claude sessions and Cursor share the main checkout and may leave uncommitted changes. Do not stash, reset, restore or commit changes you did not make. Use a worktree under `.claude/worktrees/` for separate work, and never run a bare `git stash` in a worktree.
- `api/tasks.db` is the owner's real workspace. Back it up to `api/.backups/` before anything that migrates it. Test against a temporary `DATABASE_URL`.
- Port 8000 is the owner's running backend. Use another port for test servers (`--port`, `TASKS_API_PORT`, `TASKS_TEST_PORT`).
- A feature belongs on web, macOS and iOS, and then in the REST docs, the MCP tools and, where it fits, the Siri intents. Todoist is the UX reference.
- After API changes run `api/.venv/bin/python scripts/export_openapi.py`. Record new features in `docs/verification.md` with a dated section that says what was not verified.
- Run iOS UI tests with `bash scripts/test-ios.sh <UDID>` on a dedicated simulator, not the owner's personal one. Build macOS with `CODE_SIGNING_ALLOWED=NO`; iOS Simulator builds use ad hoc signing (`CODE_SIGN_IDENTITY=-`).
- Only one Tasks app may exist on this Mac outside build folders: `~/Applications/Tasks.app`. `scripts/clean-builds.sh` keeps it that way and removes older builds: older Tasks archives, Xcode's Tasks DerivedData, build output in other worktrees, stray app copies and their LaunchServices records. It runs by itself after every Xcode build of Tasks-iOS or Tasks-macOS (a build phase, in the background) and after `scripts/start.sh`. After any other build, such as web only, run it yourself. Build into `*.noindex` folders (`apple/DerivedData.noindex`, `apple/DerivedData-iOS.noindex`, `apple/build.noindex`) so Spotlight and Launchpad never list build copies; never build into `/tmp` or other unlisted folders. To protect a worktree's builds until you are done with them, run `touch "$(git rev-parse --git-dir)/keep-builds"` in that worktree. Use `--dry-run` to see what it would remove; the background log is `~/Library/Logs/tasks-clean-builds.log`.
- "Deploy" means the local Mac setup: use the `local-deploy` skill. Releases: the `release` skill.

## Checks

```sh
cd api && .venv/bin/ruff check . ../scripts && .venv/bin/ruff format --check . ../scripts && .venv/bin/pytest -q
npm --prefix web run build && npm --prefix web run test:unit
api/.venv/bin/python scripts/check_mcp.py   # with a backend running
```

Browser tests (`cd web && npm test`) need a backend with local sign-in; see `.github/workflows/ci.yml` for the exact setup.
