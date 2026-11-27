#!/usr/bin/env bash
# Phase 1 acceptance tests: lighter agent worktrees and env failures that
# can't be ignored. Later phases re-run this script.

source "$(dirname "${BASH_SOURCE[0]}")/sandbox.sh"

session_exists() { tmux has-session -t "=$1" 2>/dev/null; }
pane_text() { tmux capture-pane -J -p -t "$1"; }
npm_ran() { [[ "$(fake_calls npm | wc -l | tr -d ' ')" -ge "$1" ]]; }

echo "wt-add: env:pull repo with a multi-window layout"
api=$(make_repo sbx-api env-pull)
cp -p "$DEV_ENV_ROOT/tmrw/tmrw-core-api.ready-tmux" "$api/.ready-tmux"
echo "SECRET=from-main" >"$api/.env.local"
(cd "$api" && wt-add --no-attach nick/tmrw-101-ingest >/dev/null 2>&1)
check "exits zero" "0" "$?"
wt="$HOME/tmrw/sbx-api--nick-TMRW-101"
check "names the worktree <repo>--<prefix>-<ticket>" "true" "$([[ -d $wt ]] && echo true)"
check "checks out the branch there" "nick/tmrw-101-ingest" "$(git -C "$wt" branch --show-current)"
check "creates a session named after the worktree" "true" "$(session_exists sbx-api--nick-TMRW-101 && echo true)"
check "does not copy .env.local" "false" "$([[ -e $wt/.env.local ]] && echo true || echo false)"
run_window=$(tmux list-windows -t "=sbx-api--nick-TMRW-101" -F '#{window_name}' | tail -1)
check "the layout's run window is last" "core-run" "$run_window"
wait_for 5 npm_ran 3
check "runs install, env:pull, then db:local:setup" \
	"install|run env:pull|run db:local:setup" "$(fake_calls npm | paste -sd'|' -)"
check "types the setup command into the run window" "1" \
	"$(pane_text "=sbx-api--nick-TMRW-101:core-run" | grep -c '[$] npm install && npm run env:pull && npm run db:local:setup$')"
wait_for 5 test -s "$SANDBOX_LOGS/claude.log"
check "starts claude in the layout" "--permission-mode auto" "$(fake_calls claude)"

echo
echo "wt-add: npm repo with the default single-window layout"
rm -f "$SANDBOX_LOGS/npm.log" "$SANDBOX_LOGS/claude.log"
web=$(make_repo sbx-web npm)
printf 'PORT=3000\nSECRET=from-main\n' >"$web/.env.local"
(cd "$web" && wt-add --no-attach feat/login-page >/dev/null 2>&1)
check "exits zero" "0" "$?"
wt="$HOME/tmrw/sbx-web--login-page"
check "strips the conventional prefix from the name" "true" "$([[ -d $wt ]] && echo true)"
check "creates a session" "true" "$(session_exists sbx-web--login-page && echo true)"
check "copies .env.local from the main checkout" "$(cat "$web/.env.local")" "$(cat "$wt/.env.local" 2>/dev/null)"
wait_for 5 npm_ran 1
check "runs npm install only" "install" "$(fake_calls npm)"
check "types it into the spare shell pane" "1" \
	"$(pane_text "=sbx-web--login-page:0.1" | grep -c '[$] npm install$')"
check "keeps it out of the claude pane" "0" "$(pane_text "=sbx-web--login-page:0.2" | grep -c 'npm install')"

echo
echo "wt-add: repo without a package.json"
rm -f "$SANDBOX_LOGS/npm.log" "$SANDBOX_LOGS/claude.log"
docs=$(make_repo sbx-docs plain)
(cd "$docs" && wt-add --no-attach nick/notes >/dev/null 2>&1)
check "exits zero" "0" "$?"
check "keeps a non-conventional leading segment" "true" "$([[ -d $HOME/tmrw/sbx-docs--nick-notes ]] && echo true)"
check "creates a session" "true" "$(session_exists sbx-docs--nick-notes && echo true)"
sleep 0.5
check "runs no setup" "" "$(fake_calls npm)"

echo
echo "isolation"
check "aws, gh and osascript were never called" "" "$(fake_calls aws; fake_calls gh; fake_calls osascript)"
check_real_tmux_untouched

summary
