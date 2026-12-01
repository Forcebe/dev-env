# CLAUDE.md

## What this repo is

A reproducible macOS dev environment with a layer system (personal/work). Two entry points: `run` (orchestrates tool installs via scripts in `runs/`) and `dev-env` (deploys config files from `home/` and `home-work/`).

## Commands

```bash
./run --dry              # Preview full run
./run --dry --work       # Preview with work layer
./run --dry cursor       # Preview single script + deps
./run --work             # Real run, sets sticky layer
./dev-env                # Re-deploy config files only
./dev-env --work         # Re-deploy with work overlay
```

## Directory Structure

- `run` — main orchestrator script
- `dev-env` — config deployment script (also a run script dependency)
- `runs/` — install/setup scripts (personal layer)
- `runs-work/` — work-only install scripts
- `runs/_lib.sh` — shared helpers sourced by all scripts
- `home/` — dotfiles/config deployed to `~` (personal layer)
- `home-work/` — work-layer config overlays (only files that differ)

## Architecture

### Layer system

`--work`/`--personal` flags write to `~/.dev-env-layer` (sticky). `CURRENT_LAYER` env var is exported for child scripts. Dry runs resolve the layer in-memory without touching the file.

When `layer=work`:
- `run` scans `runs-work/*` and namespaces them as `work/<name>` in the dependency graph
- `dev-env` applies personal config first, then overlays specific files from `home-work/` (does NOT replace directories — merges individual files)

### Dependency graph

Scripts declare deps via `# DEPS:` header. `run` does topological sort with cycle detection. The chain is:

`homebrew` (no deps) → `1password` (deps: homebrew) → `repos` (deps: 1password) → `dev-env` (deps: repos, 1password) → everything else (deps: dev-env, and homebrew if they need brew)

`1password` is a user-gated ordering barrier: it installs the app + CLI, then prompts the user to enable CLI integration and the SSH agent. Everything downstream can rely on `op` being available and authenticated, plus SSH-via-1Password for git clones. Users can skip the gate (`s`) or abort (`q`).

All scripts should depend on `dev-env`. Scripts that don't need brew (e.g. `claude`, `nvm`, `macos-defaults`) omit the `homebrew` dep.

### Script conventions

- Source `runs/_lib.sh` for helpers: `execute`, `log_section`, `log_step`, `log_skip`, `log_manual`, `brew_install`, `brew_cask_install`, `clone_or_pull`
- `execute` wraps commands to respect `--dry` mode — always use it for side-effecting commands
- Bare commands (not wrapped in `execute` or `DRY` checks) WILL run during dry runs — avoid this for anything with side effects (the `op vault list` → `op account list` fix was exactly this bug)
- For cask installs, check `/Applications/AppName.app` exists first to avoid errors when the app was installed outside of brew
- Use `cp -p` (preserve permissions) when copying executable scripts
- Work overlay in `dev-env` uses targeted `copy_file` calls, not `copy_dir`, to avoid wiping personal-only files in shared directories

### Config deployment (dev-env script)

`dev-env` has its own layer resolution (reads `CURRENT_LAYER` env var from `run`, or resolves independently when called standalone). It uses `copy_dir` for personal config (replaces subdirs) and `copy_file` for work overlays (merges on top).

The `home-work/` directory contains only files that differ from personal or exist only on the work layer — currently `.gitconfig`, `.claude/settings.json`, `.local/scripts/tmux-sessionizer`, `.local/scripts/tmrw-aliases.sh` and `.local/scripts/aws-ensure`.

`tmrw-aliases.sh` is the one table of work repo aliases (`tmrw-client` ↔ `ATLAS` and so on). Scripts source it rather than run it, so add an alias there, not in the scripts that use it.

The work `tmux-sessionizer` lists live sessions only, most recently active first, each with its Claude state icon from `claude-session-state` and its layer tag, then "+ New PERSONAL" and "+ New TMRW". Choosing a "+ New" entry opens a second fzf over that area's directories that have no session, aliased as before. `tmux-sessionizer --list` prints the first list and exits, without starting `wt-prune`.

On the work layer, `dev-env` also copies files from the top-level `tmrw/` directory. `tmrw/CLAUDE.md` becomes the umbrella `~/tmrw/CLAUDE.md`, which Claude loads in every session under `~/tmrw`, and the `.ready-tmux` layouts go to `~/tmrw` and the four repos listed in `dev-env`. Edit `tmrw/CLAUDE.md` in this repo, not `~/tmrw/CLAUDE.md`, which every work-layer run overwrites.

`dev-env` runs `op inject` on `~/.zshrc` for both layers (personal `home/.zshrc` contains `op://` templates for NPM_TOKEN, SENTRY_AUTH_TOKEN). The work account is hardcoded as `tmrw-health.1password.com`; the personal account is auto-detected as the first signed-in account in `op account list` that isn't work. Injection is skipped with a warning if `op` is missing or not authenticated — `.zshrc` is never corrupted partway.

### Adding a new run script

1. Create `runs/<name>` (executable, no extension)
2. Add `# DEPS: dev-env` header (add `homebrew` if it needs brew)
3. Source `runs/_lib.sh` at the top
4. Wrap all side-effecting commands in `execute`

### Article saving workflow

`save-article <url>` extracts article content via `readability-cli`, generates summary and tags via `claude -p`, and writes an Obsidian-compatible markdown note to `~/personal/docs/articles/saved/`. A Raycast Script Command wrapper lives in `home/.local/scripts/raycast/save-article.sh`. Raycast script commands directory (`~/.local/scripts/raycast`) must be added manually via Settings (Cmd+,) > Extensions > "+" in the top tab bar > "Add Script Directory".

### Raycast config

`raycast/raycast.rayconfig` is an exported Raycast settings bundle (hotkeys, enabled extensions, command preferences). Import via Settings > Advanced > Import on a new machine. To back up changes, export from the same pane and overwrite `raycast/raycast.rayconfig`.

### Git worktrees

`wt-add` and `wt-rm` (in `home/.local/scripts/`) manage git worktrees as sibling directories with full environment bootstrapping.

**Creating**: `wt-add <branch>` from inside a repo creates `~/tmrw/<repo>--<branch>` with a tmux session using the repo's `.ready-tmux` layout, and a bootstrap command running in the run window. How the env is set up depends on the repo:

- **Repos with an `env:pull` npm script** (core-api, and other repos once they adopt it) run `npm install && npm run env:pull && npm run db:local:setup` (the last step only if that script exists). Nothing is copied. `.env` is generated from AWS Secrets Manager, and `db:local:setup` writes `DATABASE_DEV_URL` into `.env.local`. The local Postgres container is shared, so every worktree uses the same database. A failed pull or a stopped Docker halts the chain in that pane.
- **Other repos** get `.env.local` copied from the main checkout, a warning if its `PORT` clashes with a sibling's, and `npm install`.

Before setup, repos with an `env:pull` script run `aws-ensure <worktree name>` when it is on `PATH` (the work layer installs it; the personal layer does not). If it fails, `wt-add` exits non-zero before creating the tmux session, so nothing is typed into a run window, and the worktree stays on disk. It prints the command that finishes setup there, since re-running `wt-add` for the same branch fails on the existing directory.

`wt-add --headless <branch> [base-ref]` is for agents. It creates the worktree the same way, but creates no tmux session and runs no `tmux-init`. It runs the same setup in the foreground, prints its output, and exits with setup's status. A failed setup leaves the worktree on disk, and the printed command finishes setup there without a new branch. `--headless` implies `--no-attach`.

`wt-rm` deliberately leaves the shared database container alone.

**Removing**: `wt-rm [branch|path]` kills the tmux session and removes the worktree. `wt-rm --all` removes all worktrees for the current repo (with confirmation). `wt-rm --all --global` removes all worktrees across `~/tmrw`.

**Naming convention**: Worktrees use `--` as separator (`tmrw-client--feat-login`). The sessionizer and `tmux-init` detect this pattern to resolve aliases (`ATLAS/feat-login`) and `.ready-tmux` scripts from the parent repo.

**tmux-init resolution chain**: `$dir/.ready-tmux` → parent repo's `.ready-tmux` (stripped `--*` from basename) → `$HOME/.ready-tmux`.

### Claude state in tmux

`home/.local/scripts/claude-state` is a Claude Code hook registered in both layers' `settings.json`. It lives in `.local/scripts` because `dev-env` replaces each subdirectory of `home/.claude` wholesale, which would wipe any other hooks in `~/.claude/hooks`. When `TMUX_PANE` is set it records the session's state in the pane option `@claude_state`:

- `working` on `UserPromptSubmit`, `PreToolUse`, `PostToolBatch` and `PostToolUse`. `PostToolUse` never replaces `waiting`.
- `waiting` on `PreToolUse` for `AskUserQuestion` and `ExitPlanMode`, and on the `permission_prompt`, `elicitation_dialog` and `elicitation_url_dialog` notifications. Other notification types are ignored.
- `idle` on `Stop`. `SessionEnd` clears the option, or sets `idle` for `/clear`.

The hook always exits 0 and prints nothing.

Its gaps lean towards a false ◆ rather than a false ●. Claude Code fires no hook when a permission is answered, so after you approve one the state stays `waiting` while the tool runs, until `PostToolBatch` or the next `PreToolUse`. A permission prompt only notifies after about six seconds, and a sibling's `PreToolUse` can still overwrite `waiting`. No hook fires when you interrupt with Esc or deny a permission, so the state stays `working` or `waiting` until the next prompt. A Claude that is killed outright leaves its last state on the pane.

`claude-session-state [--icon] <session>` prints the most urgent state among a session's panes (waiting, then working, then idle), or nothing when no Claude has run there. `claude-session-state --alert <session>` prints `◆ N` when N other sessions have a Claude waiting on me, and nothing otherwise. The tmux status bar prepends that alert to the `monokai-pro` plugin's `status-right`, which is why that line sits after the tpm `run` in `tmux.conf`.

Tests for these live in `tests/phase-2.sh`, which re-runs `tests/phase-1.sh`.

### Work scripts (runs-work/)

These only run when `CURRENT_LAYER=work`. They can depend on personal scripts (e.g. `postgresql` depends on `homebrew`). Layer-aware personal scripts (like `repos`) check `CURRENT_LAYER` internally rather than being split into separate work scripts.

`aws` installs the AWS CLI, runs `aws configure sso` interactively (gated on a TTY), and exports `AWS_PROFILE`. The export is written to `~/.zshrc.local`, **not** `~/.zshrc` — `dev-env` regenerates `~/.zshrc` from `home/.zshrc` every run, so a direct append would be wiped. `home/.zshrc` sources `~/.zshrc.local` if present; that file is machine-local, never managed by dev-env, and is the place for non-secret per-machine env overrides.

`aws-ensure [context]` (in `home-work/.local/scripts`) makes sure the `tmrw` SSO profile has valid credentials. If they have expired, it runs `aws sso login` when stdin is a terminal. Otherwise it shows a macOS dialog naming `context`, and on "Log in" it starts the login in the background and polls until the credentials are valid. It exits 1 on Skip, a dismissed dialog, a login that exits without valid credentials, or when polling runs out. `AWS_ENSURE_POLL_TIMEOUT` (seconds, default 300) and `AWS_ENSURE_POLL_INTERVAL` (default 5) override the polling.
